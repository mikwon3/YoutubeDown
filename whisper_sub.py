#!/usr/bin/env python3
"""MacX YouTube Downloader companion: generate subtitles (.srt/.vtt) with Whisper.

Usage:
  whisper_sub.py VIDEO [VIDEO...]        transcribe given files / folders
  whisper_sub.py --watch                 auto-transcribe new downloads in the
                                         MacX download folder (default ~/Movies/Mac Video Library)
"""
import argparse
import subprocess
import sys
import tempfile
import time
from pathlib import Path

VIDEO_EXT = {".mp4", ".mkv", ".mov", ".webm", ".flv", ".avi", ".m4v", ".mp3", ".m4a", ".wav"}


def default_dir() -> Path:
    """MacX saves to the 'output' path in its prefs (dlsetting); fall back to ~/Movies/Mac Video Library."""
    try:
        import plistlib
        raw = subprocess.run(["defaults", "export", "com.digiarty.youtubedownloader5", "-"],
                             capture_output=True, check=True).stdout
        blob = plistlib.loads(raw)["dlsetting"]
        objs = plistlib.loads(blob)["$objects"]
        out = Path(objs[2]).expanduser()
        # prefs may hold another account's home; remap to this user's home
        if not out.exists() and len(out.parts) > 3 and out.parts[1] == "Users":
            out = Path.home().joinpath(*out.parts[3:])
        return out
    except Exception:
        return Path.home() / "Movies" / "Mac Video Library"


DEFAULT_DIR = default_dir()
COHERE_MODEL = Path.home() / "Library/Application Support/SharedAI/Models/cohere-transcribe-2.0"
MODELS = {
    "tiny": "mlx-community/whisper-tiny-mlx",
    "base": "mlx-community/whisper-base-mlx",
    "small": "mlx-community/whisper-small-mlx",
    "medium": "mlx-community/whisper-medium-mlx",
    "large": "mlx-community/whisper-large-v3-mlx",
    "turbo": "mlx-community/whisper-large-v3-turbo",
}


def ts(sec: float, sep: str) -> str:
    ms = int(round(sec * 1000))
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02}:{m:02}:{s:02}{sep}{ms:03}"


def write_subs(segments, base: Path, formats):
    if "srt" in formats:
        lines = []
        for i, seg in enumerate(segments, 1):
            lines += [str(i), f"{ts(seg['start'], ',')} --> {ts(seg['end'], ',')}", seg["text"].strip(), ""]
        base.with_suffix(".srt").write_text("\n".join(lines), encoding="utf-8")
    if "vtt" in formats:
        lines = ["WEBVTT", ""]
        for seg in segments:
            lines += [f"{ts(seg['start'], '.')} --> {ts(seg['end'], '.')}", seg["text"].strip(), ""]
        base.with_suffix(".vtt").write_text("\n".join(lines), encoding="utf-8")


def transcribe(video: Path, model: str, language, task: str, formats, overwrite: bool):
    import mlx_whisper  # lazy: heavy import

    if not overwrite and all(video.with_suffix(f".{f}").exists() for f in formats):
        print(f"skip (subtitle exists): {video.name}")
        return
    with tempfile.TemporaryDirectory() as td:
        wav = Path(td) / "audio.wav"
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-i", str(video), "-vn", "-ac", "1", "-ar", "16000", str(wav)],
            check=True,
        )
        print(f"transcribing: {video.name}")
        result = mlx_whisper.transcribe(
            str(wav), path_or_hf_repo=MODELS.get(model, model), language=language, task=task, verbose=False
        )
    # drop silence hallucinations (e.g. "you") on non-speech stretches
    segs = [g for g in result["segments"] if g.get("no_speech_prob", 0) < 0.6 and g["text"].strip()]
    if not segs:
        print(f"no speech detected (silent audio?): {video.name}", file=sys.stderr)
    write_subs(segs, video, formats)
    print(f"done ({result.get('language')}): {video.with_suffix('.srt').name}")


def collect(paths):
    for p in paths:
        p = Path(p).expanduser()
        if p.is_dir():
            yield from sorted(f for f in p.rglob("*") if f.suffix.lower() in VIDEO_EXT)
        elif p.is_file():
            yield p


def watch(folder: Path, **kw):
    print(f"watching {folder} (Ctrl+C to stop)")
    sizes = {}
    while True:
        for f in collect([folder]):
            size = f.stat().st_size
            # process once the file size is stable (download finished) and no sub exists yet
            if sizes.get(f) == size and not f.with_suffix(".srt").exists():
                try:
                    transcribe(f, **kw)
                except subprocess.CalledProcessError as e:
                    print(f"failed: {f.name}: {e}", file=sys.stderr)
                    f.with_suffix(".srt").write_text("", encoding="utf-8")  # avoid retry loop
            sizes[f] = size
        time.sleep(10)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="*", help="video files or folders")
    ap.add_argument("--watch", nargs="?", const=str(DEFAULT_DIR), metavar="DIR", help="watch a download folder")
    ap.add_argument("-m", "--model", default="turbo", help=f"{'/'.join(MODELS)} or HF repo (default: turbo)")
    ap.add_argument("-l", "--language", default=None, help="language code, e.g. ko, en (default: auto-detect)")
    ap.add_argument("--translate", action="store_true", help="translate to English instead of transcribing")
    ap.add_argument("-f", "--formats", default="srt", help="comma list: srt,vtt (default: srt)")
    ap.add_argument("--overwrite", action="store_true")
    ap.add_argument("--engine", choices=["whisper", "cohere"], default="whisper",
                    help="cohere = Cohere Transcribe 2.0 (ko/en, more accurate; needs torch+transformers, see cohere_sub.py)")
    ap.add_argument("--cohere-model", default=str(COHERE_MODEL), help="folder with the cohere-transcribe-2.0 files")
    a = ap.parse_args()

    formats = [x.strip() for x in a.formats.split(",")]
    kw = dict(model=a.model, language=a.language, task="translate" if a.translate else "transcribe",
              formats=formats, overwrite=a.overwrite)
    if a.engine == "cohere":
        if a.translate or a.watch:
            ap.error("--translate and --watch are only available with --engine whisper")
        if a.language not in (None, "ko", "en"):
            ap.error("Cohere supports only ko and en (-l ko / -l en / auto)")
        if not a.paths:
            ap.error("give video paths")
        import cohere_sub  # lazy: needs torch/transformers, not bundled in the frozen whisper_sub
        cohere_sub.transcribe_files(list(collect(a.paths)), a.cohere_model, a.language, formats, overwrite=a.overwrite)
        return
    if a.watch:
        watch(Path(a.watch).expanduser(), **kw)
    elif a.paths:
        for f in collect(a.paths):
            transcribe(f, **kw)
    else:
        ap.error("give video paths or --watch")


if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()  # needed when frozen (PyInstaller) or helper processes re-run the CLI
    main()
