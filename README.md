# Slash

*Slash the size. Keep the shot.*

**Shrink the biggest videos in your iPhone library without losing your memories, and without a subscription.**

Slash re-encodes large videos to HEVC on your iPhone's own hardware encoder. It saves the smaller copy with the original's date, location, favorite flag and albums, and only deletes an original after iOS asks you to confirm.

- 100% on-device: no uploads, no account, no server
- Keeps HDR (Dolby Vision is converted to HLG HDR), orientation, GPS, date, camera info and stereo audio
- Never touches edited/trimmed, slo-mo, time-lapse or shared videos
- Free and open source. Ads appear only while videos are compressing: a small banner under the progress bar, plus an optional "play something while you wait" button. Never forced full screen, never before or after a job

> Status: **v0.10.2 prototype.** Not yet on the App Store.

## How it works
1. Lists videos above a size limit (default 100 MB), biggest first. **Nothing is selected and nothing runs until you pick videos and tap Compress**
2. You choose the level: **Max savings** or **Best quality**
3. Loads the original (downloads it from iCloud if needed)
4. Tests 3-second pieces to find the lowest bitrate that still looks the same, then re-encodes the whole video to HEVC on the hardware encoder (never below a minimum bitrate for its size)
5. Keeps the result only if it is ≥ 20% smaller, has the same length, has every frame and passes the quality check. Otherwise the original stays
6. Saves it as a new library item with the original's metadata
7. After the batch you can compare copy and original, then delete the originals. iOS shows its own confirmation, and deleted items stay in *Recently Deleted* for 30 days

Details: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)

## Build
Requirements: a Mac with **Xcode 26+** (macOS 15 or newer), an iPhone with iOS 17+ (the simulator has no hardware HEVC encoder worth testing on).

No such Mac? Every push to `main` is built by GitHub Actions; the unsigned `.ipa` lands on the `ci-output` branch and can be installed with Sideloadly.

```bash
brew install xcodegen
xcodegen generate
open MyApp.xcodeproj
```
Then set your Team under *Signing & Capabilities* and run on your iPhone.

The code still uses the placeholder name `MyApp` (folders, targets, bundle ID `com.example.myapp`); only the visible name is Slash. `./scripts/rename.sh "Slash" com.yourdomain.slash` renames everything. Run it once the bundle ID is final (it can never change after the App Store launch).

## Mac script
`mac/` contains an older command-line version for macOS (ffmpeg + osxphotos) that works on a whole iCloud Photos library from a Mac. It is separate from the app and not updated with it. See [mac/README.md](mac/README.md).

## Docs
- [Architecture](docs/ARCHITECTURE.md): how it works inside
- [UI spec](docs/UI_SPEC.md): how each screen looks and behaves
- [Roadmap](docs/ROADMAP.md): what's next
- [Monetization (AdMob setup)](docs/MONETIZATION.md)
- [App Store submission checklist](docs/APP_STORE.md)
- [Privacy policy](PRIVACY.md)
- [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

## Status
Done: background pause + resume, compare screen, German + Turkish, experimental photo conversion (Settings → Lab).
Next: see [docs/ROADMAP.md](docs/ROADMAP.md).

## License
MIT. See [LICENSE](LICENSE).
