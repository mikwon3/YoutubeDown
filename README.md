# YoutubeDown (YT Down)

macOS app (SwiftUI) for downloading YouTube videos with Whisper-generated subtitles and translation.

- `App/` – Swift package and build scripts (`build.sh` builds `YTDown.app`, `.zip`, `.dmg`; `embed.sh` prepares the bundled tools)
- `whisper_sub.py` – command-line Whisper subtitle generator (.srt/.vtt)

Download the prebuilt app from the Releases page. The app is ad-hoc signed: on first launch, right-click → Open.

## Cohere Transcribe 2.0 engine (optional)

Besides Whisper, subtitles can be generated with [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)
(Apache-2.0, Korean and English only, clearly better on terminology; ~6 s per 10 min of audio on Apple GPU). Apple Silicon only.

- App: choose engine **Cohere** in the subtitle box. The first time the app asks for confirmation and then downloads a standalone
  Python + PyTorch (~600 MB) and the model (~4.3 GB). Nothing is downloaded without asking.
- Shared install: runtime and model live in `~/Library/Application Support/SharedAI/{Runtimes/cohere,Models/cohere-transcribe-2.0}`
  and are shared with other apps (e.g. ScreenCut); anything already installed there is reused and never deleted by this app.
- CLI: `python whisper_sub.py VIDEO --engine cohere [-l ko|en] [--cohere-model DIR]` (needs torch, torchaudio, transformers>=5.27, numpy),
  or call `cohere_sub.py` directly. `--translate` and `--watch` are Whisper-only. Output is the same `.srt/.vtt`.
- The Windows port (`windows/`) does not have the Cohere engine yet.
