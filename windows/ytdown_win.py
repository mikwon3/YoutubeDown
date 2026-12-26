"""YT Down for Windows: tkinter GUI (see ytdown_qt.py for the PyQt6 version)."""
import json
import os
import shutil
import subprocess
import threading
import tkinter as tk
from dataclasses import replace
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

import whisper_win
from ytdown_core import (APP, BUNDLED, DEFAULTS, KBPS, LANGS, RES, SETTINGS, TRANSLATE, Item, Manager, Options,
                         capture, ytdlp)

class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("YT Down")
        self.minsize(820, 620)
        APP.mkdir(parents=True, exist_ok=True)
        try:
            self.cfg = {**DEFAULTS, **json.loads(SETTINGS.read_text(encoding="utf-8"))}
        except Exception:
            self.cfg = dict(DEFAULTS)
        self.mgr = Manager(lambda m: messagebox.showerror("YT Down", m))
        self.vars = {}
        self.analysis = None
        self._build()
        self.protocol("WM_DELETE_WINDOW", self._close)
        threading.Thread(target=self._version, daemon=True).start()
        self.after(300, self._tick)

    def _var(self, key):
        v = {bool: tk.BooleanVar, int: tk.IntVar}.get(type(DEFAULTS[key]), tk.StringVar)(value=self.cfg[key])
        self.vars[key] = v
        return v

    def _combo(self, parent, label, key, mapping, width=10):
        """Combobox showing the mapping's labels but storing its values in the setting."""
        ttk.Label(parent, text=label).pack(side="left", padx=(8, 2))
        inv = {v: k for k, v in mapping.items()}
        var = tk.StringVar(value=inv.get(self.cfg[key], next(iter(mapping))))
        cb = ttk.Combobox(parent, textvariable=var, values=list(mapping), width=width, state="readonly")
        cb.pack(side="left")
        self.vars[key] = var
        var.mapping = mapping
        return cb

    def _get(self, key):
        v = self.vars[key]
        return v.mapping[v.get()] if hasattr(v, "mapping") else v.get()

    def _build(self):
        pad = dict(padx=10, pady=4)
        top = ttk.Frame(self); top.pack(fill="x", **pad)
        ttk.Label(top, text="YT Down", font=("Segoe UI", 16, "bold")).pack(side="left")
        ttk.Label(top, text="  영상 다운로드 · 자막 생성", foreground="gray").pack(side="left")
        missing = [n for n in ("ffmpeg.exe", "deno.exe") if not (BUNDLED / n).exists() and not shutil.which(n)]
        if missing:
            ttk.Label(self, foreground="red", text=f"도구를 찾을 수 없습니다: {', '.join(missing)} (build.ps1 참고)").pack(**pad)

        row = ttk.Frame(self); row.pack(fill="x", **pad)
        self.url = tk.Text(row, height=2, wrap="word"); self.url.pack(side="left", fill="x", expand=True)
        self.url.bind("<Control-Return>", lambda e: (self.add_urls(), "break")[1])
        bt = ttk.Frame(row); bt.pack(side="left", padx=6)
        self.btn_an = ttk.Button(bt, text="분석하기", command=self.analyze); self.btn_an.pack(fill="x")
        ttk.Button(bt, text="바로 다운로드", command=self.add_urls).pack(fill="x", pady=(2, 0))
        self.err = ttk.Label(self, foreground="red"); self.err.pack(anchor="w", padx=10)
        self.box = ttk.Frame(self); self.box.pack(fill="x", padx=10)

        g1 = ttk.LabelFrame(self, text="다운로드"); g1.pack(fill="x", **pad)
        r = ttk.Frame(g1); r.pack(fill="x", pady=4)
        self._combo(r, "형식", "format", {"MP4": "mp4", "MP3": "mp3"}, 6)
        self._combo(r, "해상도", "resolution", RES, 8)
        self._combo(r, "음원 정밀도", "audioKbps", KBPS, 10)
        ttk.Label(r, text="동시").pack(side="left", padx=(8, 2))
        ttk.Spinbox(r, from_=1, to=5, width=3, textvariable=self._var("concurrent")).pack(side="left")
        r2 = ttk.Frame(g1); r2.pack(fill="x", pady=4)
        ttk.Checkbutton(r2, text="재생목록 안의 영상 링크도 전체 받기", variable=self._var("playlistFull")).pack(side="left", padx=8)
        ttk.Button(r2, text="폴더…", command=self.choose_folder).pack(side="right", padx=8)
        ttk.Label(r2, textvariable=self._var("outDir"), foreground="gray").pack(side="right")

        g2 = ttk.LabelFrame(self, text="자막 생성 (Whisper)"); g2.pack(fill="x", **pad)
        r = ttk.Frame(g2); r.pack(fill="x", pady=4)
        ttk.Checkbutton(r, text="다운로드 후 자동 생성", variable=self._var("subtitles")).pack(side="left", padx=8)
        ttk.Button(r, text="기존 파일로 자막 생성…", command=self.choose_videos).pack(side="right", padx=8)
        r = ttk.Frame(g2); r.pack(fill="x", pady=4)
        self._combo(r, "모델", "model", {k: k for k in whisper_win.MODELS}, 8)
        self._combo(r, "언어", "language", LANGS, 10)
        self._combo(r, "번역", "translate", TRANSLATE, 8)
        r = ttk.Frame(g2); r.pack(fill="x", pady=4)
        ttk.Label(r, text="저장 형식").pack(side="left", padx=(8, 4))
        ttk.Checkbutton(r, text="SRT", variable=self._var("srt")).pack(side="left", padx=(4, 0))
        ttk.Checkbutton(r, text="VTT", variable=self._var("vtt")).pack(side="left")
        ttk.Checkbutton(r, text="DOCX", variable=self._var("docx")).pack(side="left")
        ttk.Checkbutton(r, text="HWPX", variable=self._var("hwpx")).pack(side="left")

        r = ttk.Frame(self); r.pack(fill="x", **pad)
        self.ver = ttk.Label(r, foreground="gray"); self.ver.pack(side="left")
        self.btn_up = ttk.Button(r, text="yt-dlp 업데이트", command=self.update_ytdlp); self.btn_up.pack(side="left", padx=6)
        self.msg = ttk.Label(r, foreground="gray"); self.msg.pack(side="left")
        self.info = ttk.Label(r, foreground="blue"); self.info.pack(side="left", padx=8)

        cols = ("title", "status", "progress", "detail")
        self.tree = ttk.Treeview(self, columns=cols, show="headings", selectmode="extended")
        for c, t, w in zip(cols, ("제목", "상태", "진행", "상세"), (320, 90, 60, 300)):
            self.tree.heading(c, text=t); self.tree.column(c, width=w, anchor="w")
        self.tree.pack(fill="both", expand=True, **pad)
        self.menu = tk.Menu(self, tearoff=0)
        self.menu.add_command(label="폴더에서 보기", command=self.reveal)
        self.menu.add_command(label="취소", command=lambda: [self.mgr.cancel(i) for i in self._selected()])
        self.menu.add_command(label="삭제", command=lambda: [self.mgr.remove(i) for i in self._selected()])
        self.tree.bind("<Button-3>", lambda e: (self.tree.identify_row(e.y) and self.tree.selection_set(self.tree.identify_row(e.y)), self.menu.tk_popup(e.x_root, e.y_root)))
        self.tree.bind("<Delete>", lambda e: [self.mgr.remove(i) for i in self._selected()])
        ttk.Button(self, text="완료 항목 지우기", command=self.mgr.clear_finished).pack(anchor="e", **pad)

    # --- actions ---
    def opts(self):
        g = self._get
        self.mgr.max_concurrent = max(1, int(g("concurrent")))
        return Options(outDir=g("outDir"), format=g("format"), resolution=g("resolution"), subtitles=g("subtitles"),
                       model=g("model"), language=g("language"), translate=g("translate"), srt=g("srt"),
                       vtt=g("vtt"), playlistFull=g("playlistFull"), audioKbps=g("audioKbps"),
                       docx=g("docx"), hwpx=g("hwpx"))

    def add_urls(self):
        urls = self.url.get("1.0", "end").split()
        if not urls:
            return
        o = self.opts()
        Path(o.outDir).mkdir(parents=True, exist_ok=True)
        self.mgr.add(urls, o)
        self.url.delete("1.0", "end")

    def choose_folder(self):
        d = filedialog.askdirectory(initialdir=self._get("outDir"))
        if d:
            self.vars["outDir"].set(os.path.normpath(d))

    def choose_videos(self):
        fs = filedialog.askopenfilenames(filetypes=[("미디어", "*.mp4 *.mkv *.mov *.webm *.avi *.m4v *.mp3 *.m4a *.wav *.flv"), ("모든 파일", "*.*")])
        if fs:
            self.mgr.add_local(list(fs), self.opts())

    def _selected(self):
        sel = set(self.tree.selection())
        return [i for i in self.mgr.items if i.iid in sel]

    def reveal(self):
        for i in self._selected():
            if i.file and Path(i.file).exists():
                subprocess.run(["explorer", "/select,", os.path.normpath(i.file)])

    def _version(self):
        v = capture([ytdlp(), "--version"])[1].strip()
        self.after(0, lambda: self.ver.config(text="yt-dlp " + v))

    def update_ytdlp(self):
        self.btn_up.state(["disabled"]); self.msg.config(text="업데이트 확인 중…")

        def work():
            exe = APP / "yt-dlp.exe"   # self-update a copy in %APPDATA%, never the install dir
            if not exe.exists() and (BUNDLED / "yt-dlp.exe").exists():
                shutil.copy(BUNDLED / "yt-dlp.exe", exe)
            code, out = capture([str(exe), "-U"])
            last = (out.strip().splitlines() or [""])[-1]
            self.after(0, lambda: (self.msg.config(text=last if code == 0 else f"업데이트 실패: {last}"),
                                   self.btn_up.state(["!disabled"])))
            self._version()
        threading.Thread(target=work, daemon=True).start()

    # --- analyze ---
    def analyze(self):
        urls = self.url.get("1.0", "end").split()
        if len(urls) != 1:
            return
        self.btn_an.state(["disabled"]); self.err.config(text=""); self._clear_box()

        def work():
            code, out = capture([ytdlp(), "-J", "--no-playlist", "--no-warnings", urls[0]])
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
                if not sizes and not abrs:
                    self.after(0, lambda: self.err.config(text="다운로드 가능한 형식이 없습니다"))
                else:
                    self.after(0, lambda: self._show_analysis(urls[0], data.get("title", urls[0]), data.get("duration") or 0, sizes, sorted(abrs, reverse=True)))
            except Exception:
                e = next((l for l in reversed(out.splitlines()) if l.startswith("ERROR")), "정보를 가져오지 못했습니다")
                self.after(0, lambda: self.err.config(text="분석 실패: " + e))
            self.after(0, lambda: self.btn_an.state(["!disabled"]))
        threading.Thread(target=work, daemon=True).start()

    def _clear_box(self):
        for w in self.box.winfo_children():
            w.destroy()

    def _show_analysis(self, url, title, dur, sizes, abrs):
        self._clear_box()
        f = ttk.LabelFrame(self.box, text="분석 결과"); f.pack(fill="x", pady=4)
        ttk.Label(f, text=title + (f"  ·  {dur // 60}:{dur % 60:02}" if dur else ""), font=("Segoe UI", 10, "bold"), wraplength=760).pack(anchor="w", padx=6)
        picks = {}
        if self._get("format") == "mp4":
            g = ttk.Frame(f); g.pack(anchor="w", padx=6)
            for n, h in enumerate(sorted(sizes, reverse=True)):
                s = sizes[h]
                label = f"{h}p" + (f"  ({s / 1048576:.1f} MB)" if s else "")
                picks[h] = tk.BooleanVar()
                ttk.Checkbutton(g, text=label, variable=picks[h]).grid(row=n // 4, column=n % 4, sticky="w", padx=6)
        else:
            ttk.Label(f, text="MP3 형식은 음원만 저장됩니다", foreground="gray").pack(anchor="w", padx=6)
        r = ttk.Frame(f); r.pack(fill="x", padx=6, pady=4)
        kb = {"최고": 0, **{f"{k} kbps": k for k in abrs}}
        sel = tk.StringVar(value="최고")
        ttk.Label(r, text="음원 정밀도").pack(side="left")
        ttk.Combobox(r, textvariable=sel, values=list(kb), width=10, state="readonly").pack(side="left", padx=4)

        def go():
            heights = [h for h, v in picks.items() if v.get()]
            o = replace(self.opts(), audioKbps=kb[sel.get()])
            Path(o.outDir).mkdir(parents=True, exist_ok=True)
            if o.format == "mp3":
                self.mgr.items.append(Item(url, False, o, title))
            elif not heights:
                return
            else:
                for h in sorted(heights, reverse=True):
                    self.mgr.items.append(Item(url, False, replace(o, resolution=str(h), tag=f" [{h}p]" if len(heights) > 1 else ""), f"{title} ({h}p)"))
            self.mgr.pump(); self._clear_box(); self.url.delete("1.0", "end")
        ttk.Button(r, text="선택 항목 다운로드", command=go).pack(side="right")

    # --- refresh ---
    def _tick(self):
        items = self.mgr.items
        keep = set()
        for i in items:
            vals = (i.title, i.status, f"{int(i.progress * 100)}%" if i.status in ("다운로드 중", "자막 생성 중") else "", i.detail)
            if not i.iid or not self.tree.exists(i.iid):
                i.iid = self.tree.insert("", "end", values=vals)
            else:
                self.tree.item(i.iid, values=vals)
            keep.add(i.iid)
        for iid in self.tree.get_children():
            if iid not in keep:
                self.tree.delete(iid)
        self.info.config(text=self.mgr.info)
        self.after(300, self._tick)

    def _close(self):
        for i in self.mgr.items:
            if i.proc and i.proc.poll() is None:
                i.proc.terminate()
        try:
            self.cfg.update({k: self._get(k) for k in DEFAULTS})
            SETTINGS.write_text(json.dumps(self.cfg, ensure_ascii=False, indent=1), encoding="utf-8")
        except Exception:
            pass
        self.destroy()


if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()
    App().mainloop()
