#!/bin/bash
# Build self-contained yt-dlp and whisper_sub executables (PyInstaller) + static ffmpeg into App/embed/dist.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/App/embed"
PYI="$ROOT/.venv/bin/pyinstaller"
OUT=dist; rm -rf build "$OUT"; mkdir -p "$OUT"
EXCL=(--exclude-module torch --exclude-module sympy --exclude-module tkinter --exclude-module matplotlib --exclude-module IPython)
# Official self-updating yt-dlp binary (supports `yt-dlp -U`), not a frozen copy.
curl -fsSL -o "$OUT/yt-dlp_macos" https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos
chmod +x "$OUT/yt-dlp_macos"
"$PYI" -y --noconfirm --onedir --name whisper_sub --distpath "$OUT" --workpath build/whisper --specpath build \
  --collect-all mlx --collect-all mlx_whisper --collect-all tiktoken --collect-all numba --collect-all llvmlite \
  "${EXCL[@]}" "$ROOT/whisper_sub.py"
# deno: JS runtime yt-dlp needs for YouTube extraction (found via PATH, which the app prepends with tools/)
curl -fsSL -o build/deno.zip https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip
unzip -o -q build/deno.zip -d "$OUT" && chmod +x "$OUT/deno"
FF=$("$ROOT/.venv/bin/python" -c "import imageio_ffmpeg as i;print(i.get_ffmpeg_exe())")
cp "$FF" "$OUT/ffmpeg"; chmod +x "$OUT/ffmpeg"
cp "$ROOT/cohere_sub.py" "$OUT/cohere_sub.py"
du -sh "$OUT"/*
