# YT Down for Windows

Windows port of the macOS app (PyQt6 GUI `ytdown_qt.py`, plus the original tkinter GUI `ytdown_win.py`; shared logic in `ytdown_core.py`): yt-dlp download (MP4/MP3, resolution/bitrate picker,
playlists, queue), Whisper subtitles (SRT/VTT, and DOCX/HWPX with the text only) via faster-whisper (NVIDIA CUDA if available, else CPU),
English translation (Whisper) and Korean translation (NLLB-200 via `translate_srt.py`, replaces Apple's on-device Translation).

## Files
- `ytdown_qt.py` / `ytdown_win.py` – PyQt6 / tkinter GUI. `ytdown_core.py` – download queue, subtitles, translation (no GUI).
- `whisper_win.py` – faster-whisper transcription (audio decoded with ffmpeg; CUDA if usable, else CPU).
- `translate_srt.py` – Korean translation with NLLB-200.
- `subdoc.py` – saves subtitle text, one paragraph per sentence and **without time codes**, as `.docx` or `.hwpx`
  (tick DOCX / HWPX next to SRT / VTT; with Korean translation the files are named `<name>.ko.docx` / `<name>.ko.hwpx`).
  `hwpx_template.py` is its embedded Hangul package (generated from ScreenCut's template; do not edit).
- `icon.ico`, `icon.png` – app icon.

## Run from source
```
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
.venv\Scripts\python ytdown_qt.py      (or ytdown_win.py for tkinter)
```
Put `yt-dlp.exe`, `ffmpeg.exe`, `deno.exe` in `windows\tools\` (or on PATH). From source the pip-installed yt-dlp (`.venv\Scripts\yt-dlp.exe`) is used first.

## Build
`powershell -ExecutionPolicy Bypass -File build.ps1` → `dist\YTDown\YTDown.exe` and `dist\YTDown-windows.zip`.

Notes: untested on Windows so far. Korean translation downloads and converts an NLLB model on first use (needs `torch`,
a few GB) and is not bundled by default; skip it by leaving 번역 on 없음/영어. Settings and the updatable `yt-dlp.exe`
live in `%APPDATA%\YTDown`.
