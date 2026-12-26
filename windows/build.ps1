# Build YT Down for Windows: dist\YTDown\YTDown.exe (+ tools\ with yt-dlp, ffmpeg, deno). Run in PowerShell from windows\.
# Prereq: Python 3.10+ (python.org), then:  python -m venv .venv; .\.venv\Scripts\pip install -r requirements.txt
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$py = ".\.venv\Scripts\python.exe"
& $py -m PyInstaller -y --noconfirm --windowed --name YTDown `
  --collect-all faster_whisper --collect-all ctranslate2 --collect-all av `
  --exclude-module matplotlib --exclude-module IPython --exclude-module tkinter `
  --icon icon.ico --add-data "icon.ico;." `
  --hidden-import subdoc --hidden-import hwpx_template --hidden-import translate_srt --hidden-import whisper_win `
  ytdown_qt.py
$tools = "dist\YTDown\tools"; New-Item -ItemType Directory -Force $tools | Out-Null
Invoke-WebRequest https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe -OutFile "$tools\yt-dlp.exe"
Invoke-WebRequest https://github.com/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip -OutFile "$env:TEMP\deno.zip"
Expand-Archive "$env:TEMP\deno.zip" $tools -Force
Invoke-WebRequest https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip -OutFile "$env:TEMP\ffmpeg.zip"
Expand-Archive "$env:TEMP\ffmpeg.zip" "$env:TEMP\ffmpeg" -Force
Copy-Item (Get-ChildItem "$env:TEMP\ffmpeg" -Recurse -Filter ffmpeg.exe | Select-Object -First 1).FullName $tools
Compress-Archive dist\YTDown dist\YTDown-windows.zip -Force
Write-Host "built dist\YTDown\YTDown.exe, dist\YTDown-windows.zip"
