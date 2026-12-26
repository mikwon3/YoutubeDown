"""YT Down core (no GUI): yt-dlp download queue, Whisper subtitles, optional Korean translation."""
import json
import os
import re
import shutil
import subprocess
import sys
import threading
from dataclasses import dataclass, replace
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import subdoc
import whisper_win

APP = Path(os.environ.get("APPDATA", Path.home())) / "YTDown"
BUNDLED = (Path(sys.executable).parent if getattr(sys, "frozen", False) else Path(__file__).parent) / "tools"
NOWIN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
SETTINGS = APP / "settings.json"
DEFAULTS = dict(outDir=str(Path.home() / "Videos" / "YTDown"), format="mp4", resolution="best", concurrent=3,
                subtitles=True, model="turbo", language="", translate="", audioKbps=0, srt=True, vtt=False,
                playlistFull=False, docx=False, hwpx=False)
LANGS = {"자동 감지": "", "한국어": "ko", "English": "en", "日本語": "ja", "中文": "zh",
         "Español": "es", "Français": "fr", "Deutsch": "de"}
TRANSLATE = {"없음": "", "영어": "en", "한국어": "ko"}
RES = {"최고": "best", "1080p": "1080", "720p": "720", "480p": "480"}
KBPS = {"최고": 0, **{f"{k} kbps": k for k in (320, 256, 192, 128, 64)}}


def tool(name: str) -> str:
    return str(BUNDLED / name)


def ytdlp() -> str:
    """Updatable copy in %APPDATA% when present, otherwise the bundled one (or one on PATH)."""
    # Running from source: the pip-installed yt-dlp (Scripts\yt-dlp.exe) is a thin launcher around python.exe. Some
    # machines block network access for standalone PyInstaller executables (WinError 10013) but not for python.exe.
    venv_exe = Path(sys.executable).parent / "yt-dlp.exe"
    if not getattr(sys, "frozen", False) and venv_exe.exists():
        return str(venv_exe)
    for p in (APP / "yt-dlp.exe", BUNDLED / "yt-dlp.exe"):
        if p.exists():
            return str(p)
    return shutil.which("yt-dlp") or "yt-dlp"


def env():
    e = dict(os.environ)
    e["PATH"] = str(BUNDLED) + os.pathsep + e.get("PATH", "")
    e["PYTHONIOENCODING"] = "utf-8"
    e["PYTHONUTF8"] = "1"
    return e


def lines_of(p):
    """Yield output lines split on \\n and \\r (yt-dlp redraws progress with \\r)."""
    buf = b""
    while chunk := p.stdout.read1(4096):
        buf += chunk
        while (m := re.search(rb"[\r\n]", buf)):
            line, buf = buf[:m.start()], buf[m.end():]
            if line:
                yield line.decode("utf-8", "replace")
    if buf:
        yield buf.decode("utf-8", "replace")


def capture(args):
    try:
        r = subprocess.run(args, capture_output=True, env=env(), creationflags=NOWIN)
    except OSError as e:
        return -1, f"ERROR 실행 실패: {e}"
    return r.returncode, (r.stdout + r.stderr).decode("utf-8", "replace")


@dataclass
class Options:
    outDir: str
    format: str
    resolution: str
    subtitles: bool
    model: str
    language: str
    translate: str
    srt: bool
    vtt: bool
    playlistFull: bool = False
    prefix: str = ""
    audioKbps: int = 0
    tag: str = ""
    docx: bool = False   # subtitle text only (no time codes) as Word
    hwpx: bool = False   # ... and as Hangul


class Item:
    def __init__(self, source, local_only, opts, title=None):
        self.source, self.local_only, self.opts = source, local_only, opts
        self.title = title or (Path(source).name if local_only else source)
        self.status, self.progress, self.detail = "대기", 0.0, ""
        self.file = source if local_only else None
        self.proc = None
        self.cancelled = False
        self.iid = None


class Manager:
    def __init__(self, ui_error):
        self.items, self.info = [], ""
        self.lock = threading.Lock()
        self.running = 0
        self.max_concurrent = 3
        self.ui_error = ui_error

    # --- queue ---
    def add(self, urls, opts):
        for u in urls:
            if self.is_playlist(u, opts.playlistFull):
                threading.Thread(target=self.expand_playlist, args=(u, opts), daemon=True).start()
            else:
                self.items.append(Item(u, False, opts))
        self.pump()

    @staticmethod
    def is_playlist(u, full=False):
        q = parse_qs(urlparse(u).query)
        return "list" in q and (full or urlparse(u).path.endswith("/playlist") or "v" not in q)

    def expand_playlist(self, url, opts):
        self.info = "재생목록 확인 중…"
        sep = "\x1f"
        _, out = capture([ytdlp(), "--flat-playlist", "--yes-playlist", "--print",
                          f"%(playlist_title)s{sep}%(playlist_index)s{sep}%(url)s{sep}%(title)s", url])
        rows = [l.split(sep) for l in out.splitlines() if l.count(sep) == 3]
        if not rows:
            self.info = "재생목록에서 영상을 찾지 못했습니다"
            return
        name = re.sub(r'[<>:"/\\|?*]', "_", rows[0][0]).strip() or "Playlist"
        folder = Path(opts.outDir) / name
        folder.mkdir(parents=True, exist_ok=True)
        for _, idx, link, title in rows:
            self.items.append(Item(link, False, replace(opts, outDir=str(folder), prefix=f"{idx} - "), f"[{idx}] {title}"))
        self.info = f"재생목록 '{name}' {len(rows)}개 추가"
        self.pump()

    def add_local(self, files, opts):
        for f in files:
            self.items.append(Item(f, True, opts))
        self.pump()

    def cancel(self, item):
        item.cancelled = True
        if item.proc and item.proc.poll() is None:
            item.proc.terminate()
        if item.status == "대기":
            item.status, item.detail = "실패", "취소됨"

    def remove(self, item):
        self.cancel(item)
        if item in self.items:
            self.items.remove(item)

    def clear_finished(self):
        self.items[:] = [i for i in self.items if i.status not in ("완료", "실패")]

    def pump(self):
        with self.lock:
            while self.running < self.max_concurrent:
                nxt = next((i for i in self.items if i.status == "대기" and not i.cancelled), None)
                if not nxt:
                    return
                self.running += 1
                nxt.status = "자막 생성 중" if nxt.local_only else "다운로드 중"
                threading.Thread(target=self._worker, args=(nxt,), daemon=True).start()

    def _worker(self, item):
        try:
            if not item.local_only and not self.download(item):
                return
            if item.opts.subtitles or item.local_only:
                self.transcribe(item)
            else:
                item.status, item.progress = "완료", 1
        except Exception as e:
            item.status, item.detail = "실패", str(e)
        finally:
            with self.lock:
                self.running -= 1
            self.pump()

    # --- yt-dlp ---
    def download(self, item):
        o = item.opts
        args = [ytdlp(), "--newline", "--no-playlist", "--no-quiet", "--no-simulate", "--windows-filenames",
                "--ffmpeg-location", str(BUNDLED),
                "--progress-template", "download:PROG %(progress._percent_str)s",
                "--print", "before_dl:TITLE %(title)s", "--print", "after_move:FILE %(filepath)s",
                "-P", o.outDir, "-o", f"{o.prefix}%(title).150B{o.tag}.%(ext)s"]
        if o.format == "mp3":
            args += ["-x", "--audio-format", "mp3", "--audio-quality", f"{o.audioKbps}K" if o.audioKbps else "0"]
        else:
            h = "" if o.resolution == "best" else f"[height<={o.resolution}]"
            a = f"[abr<={o.audioKbps}]" if o.audioKbps else ""
            args += ["-f", f"bv*{h}+ba{a}/bv*{h}+ba/b{h}", "--merge-output-format", "mp4"]
        args.append(item.source)
        err = ""
        try:
            item.proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                         env=env(), creationflags=NOWIN)
        except OSError as e:
            item.status, item.detail = "실패", f"실행 실패: {e}"
            return False
        for line in lines_of(item.proc):
            if line.startswith("PROG "):
                try:
                    item.progress = float(line[5:].strip().rstrip("%")) / 100
                except ValueError:
                    pass
            elif line.startswith("TITLE "):
                item.title = line[6:]
            elif line.startswith("FILE "):
                item.file = line[5:].strip()
            elif line.startswith("ERROR"):
                err = line
        code = item.proc.wait()
        if code != 0 or not item.file:
            item.status = "실패"
            item.detail = "취소됨" if item.cancelled else (err or f"yt-dlp 종료 코드 {code}")
            return False
        item.progress = 1
        return True

    # --- whisper (+ NLLB translation) ---
    def transcribe(self, item):
        o, f = item.opts, Path(item.file)
        item.status, item.progress = "자막 생성 중", 0
        formats = [x for x, on in (("srt", o.srt), ("vtt", o.vtt)) if on]
        if not formats or (o.translate == "ko" and "srt" not in formats) or ((o.docx or o.hwpx) and "srt" not in formats):
            formats.insert(0, "srt")

        def prog(v, text):
            item.progress, item.detail = v, text

        try:
            lang, n = whisper_win.transcribe(f, o.model, o.language, "translate" if o.translate == "en" else "transcribe",
                                             formats, prog, lambda: item.cancelled)
        except Exception as e:
            item.status = "실패"
            item.detail = "취소됨" if item.cancelled else f"자막 생성 실패: {e}"
            return
        if n == 0:
            item.status, item.progress, item.detail = "완료", 1, "음성이 감지되지 않았습니다"
            return
        item.detail = f"자막 저장: {f.with_suffix('.srt').name} ({lang})"
        stem = f.stem
        if o.translate == "ko" and lang != "ko":
            item.progress, item.detail = 0, "한국어로 번역 중… (처음이면 모델 다운로드/변환에 시간이 걸립니다)"
            try:
                cues = self.translate_ko(f, lang, o.vtt)
                item.detail = f"한국어 자막 저장: {f.stem}.ko.srt"
                stem += ".ko"
            except Exception as e:
                item.status, item.detail = "실패", f"번역 실패: {e}"
                return
        else:
            import translate_srt as t
            cues = t.parse_srt(f.with_suffix(".srt").read_text(encoding="utf-8-sig"))
        if o.docx or o.hwpx:
            try:
                lines = subdoc.sentence_lines(c[2] for c in cues)
                for kind, on in (("docx", o.docx), ("hwpx", o.hwpx)):
                    if on:
                        subdoc.save(kind, lines, f.with_name(f"{stem}.{kind}"))
                item.detail += " · " + ", ".join(f"{stem}.{k}" for k, on in (("docx", o.docx), ("hwpx", o.hwpx)) if on)
            except Exception as e:
                item.status, item.detail = "실패", f"문서 저장 실패: {e}"
                return
        if not o.srt:   # the .srt was only an intermediate for the documents / translation
            f.with_suffix(".srt").unlink(missing_ok=True)
        item.status, item.progress = "완료", 1

    _translator = None
    _tr_lock = threading.Lock()

    def translate_ko(self, f: Path, lang: str, vtt: bool):
        import translate_srt as t
        with self._tr_lock:
            if Manager._translator is None:
                Manager._translator = t.Translator("600M", APP / "models")
            cues = t.parse_srt(f.with_suffix(".srt").read_text(encoding="utf-8-sig"))
            for c, x in zip(cues, Manager._translator.translate([c[2] for c in cues], t.flores(lang), t.flores("ko"))):
                c[2] = x
        f.with_suffix(".ko.srt").write_text(t.render_srt(cues), encoding="utf-8")
        if vtt:
            body = "\n".join(f"{c[1].replace(',', '.')}\n{c[2]}\n" for c in cues)
            f.with_suffix(".ko.vtt").write_text("WEBVTT\n\n" + body, encoding="utf-8")
        return cues


def analyze_url(url: str):
    """Lists the downloadable heights (with sizes) and audio bitrates of one video.
    Returns (title, duration_s, {height: bytes}, [kbps desc]); raises ValueError("message") on failure."""
    code, out = capture([ytdlp(), "-J", "--no-playlist", "--no-warnings", url])
    try:
        if code != 0:
            raise ValueError
        data = json.loads(out[out.index("{"):])
        sizes, abrs = {}, set()
        for f in data["formats"]:
            if f.get("vcodec", "none") != "none" and f.get("height"):
                s = f.get("filesize") or f.get("filesize_approx") or 0
                sizes[f["height"]] = max(sizes.get(f["height"], 0), s)
            elif f.get("vcodec", "none") == "none" and f.get("acodec", "none") != "none" and (f.get("abr") or 0) > 0:
                a = round(f["abr"])
                abrs.add(next((k for k in (48, 64, 96, 128, 160, 192, 256, 320) if k >= a), a))
    except Exception:
        err = next((l for l in reversed(out.splitlines()) if l.startswith("ERROR")), "정보를 가져오지 못했습니다")
        raise ValueError("분석 실패: " + err)
    if not sizes and not abrs:
        raise ValueError("다운로드 가능한 형식이 없습니다")
    return data.get("title", url), data.get("duration") or 0, sizes, sorted(abrs, reverse=True)
