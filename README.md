# YoutubeDown (YT Down)

macOS app (SwiftUI) for downloading YouTube videos with Whisper-generated subtitles and translation.

- `App/` – Swift package and build scripts (`build.sh` builds `YTDown.app`, `.zip`, `.dmg`; `embed.sh` prepares the bundled tools)
- `whisper_sub.py` – command-line Whisper subtitle generator (.srt/.vtt)

Download the prebuilt app from the Releases page. The app is ad-hoc signed: on first launch, right-click → Open.
