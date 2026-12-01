# Architecture (v0.10)

How Slash works inside. Kept short on purpose: what each part does, why, and its limits.
For the look of each screen see [UI_SPEC.md](UI_SPEC.md); for what changed when see [CHANGELOG.md](../CHANGELOG.md).

## The flow of one video
```
scan library (read only) ─▶ user selects videos + level ─▶ taps Compress ─▶ for each video:
    wait if the iPhone is hot / battery low (SafetyMonitor)
    ─▶ load original (download from iCloud if needed, free-space check first)
    ─▶ Test:  encode 3-second pieces, search the lowest bitrate that still passes the quality check
    ─▶ Slash: encode the whole video at that bitrate (HEVC, hardware encoder)
    ─▶ Check: quality check + frame count + ≥ 20 % smaller + same length
              fail → one step higher → still fails → original kept, video goes to "Can't shrink"
    ─▶ Save:  new library item with the original's metadata and albums, plus album "Slash – compressed"
    ─▶ original waits under "Shrunk" until the user deletes it
batch ends ─▶ result screen ─▶ Compare ─▶ "Delete N originals" ─▶ iOS confirmation ─▶ Recently Deleted (30 days)
```
Ads exist only on the working screen while a batch runs (see [MONETIZATION.md](MONETIZATION.md)).

## Code map
| Part | What it does |
|---|---|
| `MyAppApp.swift` | App entry point |
| **Models** | |
| `VideoItem` | One video, its status, the two levels (*Max savings* / *Best quality*) and all their numbers, errors |
| **Services (the engine)** | |
| `VideoCompressor` | Re-encodes to HEVC on the hardware encoder: bitrate search, safety nets, HDR, audio, metadata |
| `QualityCheck` | Compares copy and original on 10 frames (SSIM, full resolution, frame-matched) |
| `FrameCheck` | Counts frames and gaps from timestamps; a copy missing frames is thrown away |
| `PhotoLibraryService` | Everything with Photos: scan, load, save, delete, thumbnails |
| `SafetyMonitor` | Pauses between videos while the iPhone is too hot or the battery is low and unplugged |
| `BackgroundRunner` | iOS 26 background progress (Lock Screen), "done" notification, finish sound/haptic |
| `AdService` | Ad rules and slots. Inactive until the Google SDK is added in `project.yml` |
| `PhotoScan`, `PhotoCompressor` | Experimental photo part: count by type, convert PNG/JPEG → HEIC |
| **ViewModels (state)** | |
| `LibraryViewModel` | Selection, batch runner, resume, persistence (UserDefaults), test report |
| `PhotoViewModel` | Same for photos, kept separate so switching photos off can't break videos |
| **Views (screens)** | |
| `ContentView` | Main screen: hero number, storage bar, tabs To do / Shrunk / Can't shrink, tile grid, bottom panel |
| `WorkingView` | Screen during a batch: slash card, steps Test · Slash · Check · Save, time, queue, ad slot |
| `ResultView` | Result after a batch, delete celebration, Shrunk detail card |
| `CompareView` | Slash split: drag the diagonal, both play in sync, hold for the original |
| `OnboardingView` | Three intro pages with live demos, before the photo-access question |
| `SettingsView` | Look (3 blues), Videos, Lab (experiments), Test report, About |
| `PhotoViews` | Experimental photo screens |
| `ShareCard`, `Odometer`, `Theme`, `Components`, `VideoPreview` | Share image, rolling numbers, colours, shared pieces, muted tile preview |

## Key decisions
- **The user decides everything.** Nothing is pre-selected, nothing runs automatically, originals are deleted only through the iOS dialog.
- **Original, not edited version.** Edited/trimmed, slo-mo, time-lapse and shared videos are skipped: re-importing would lose the edit.
- **Rate control: bitrate search (v0.9.2).** 3-second pieces are encoded and checked; the search homes in on the lowest bitrate (share of the source bitrate) that passes. Start / floor / ceiling: Max savings 25 % / 12 % / 60 %, Best quality 32 % / 18 % / 80 %. The full video is then encoded once; if it fails, one try at +30 %. Videos ≤ 9 s use a fixed ladder instead.
- **Already efficient sources are skipped** (< 0.05 bits per pixel per frame, e.g. messenger videos).
- **Safety nets (v0.10).** Found with an iPhone 7 video that went −96 % with visible blocks while SSIM still said 0.97:
  - *Bitrate floor:* never below ≈ 7.5 Mbit/s for 4K30, ≈ 11 Mbit/s for 4K60 (scaled by pixels per second).
  - *Flat-curve brake:* if a piece at ≤ 65 % of the bitrate scores almost the same (< 0.004 lower), the score is blind; don't go lower.
  - A "worst spots + colour" check was tested and dropped: it scored a good copy worse than a bad one.
- **Quality check.** SSIM on brightness at full resolution, 10 frames from 5–95 % of the clip. Each frame is matched against its neighbours too (iPhone videos have a hidden lead-in). Score = 75 % average + 25 % worst frame. Thresholds: Best 0.97, Max 0.95 (benchmark: 0.975 ≈ VMAF 92, 0.946 ≈ VMAF 84).
- **Encoder.** HEVC, keyframe every 4 s, B-frames, 10-bit also for SDR, told the *peak* frame rate (auto-FPS videos).
- **Constant quality (experimental, off).** Settings → Lab. Searches the encoder's quality value instead of a bitrate; falls back to bitrate where unsupported.
- **HDR.** HLG/PQ kept as 10-bit BT.2020. Dolby Vision metadata is not carried over, so DV becomes plain HLG HDR.
- **Audio.** AAC/ALAC/PCM passed through untouched. Spatial audio (APAC) is dropped; the app says so on the result and Shrunk tiles.
- **Metadata.** Date, GPS, camera info copied into the file; date, location, favourite and albums copied to the library item.
- **Storage.** Free space is checked before each video (incl. iCloud download); smallest first when space is tight; temp files cleaned at launch.
- **No re-processing.** Output IDs and rejected IDs are stored, so they never show up as candidates again (rejected ones can be retried by swipe).
- **Background.** iOS stops the hardware encoder when the app leaves the foreground. The current video pauses and is redone when the user comes back; the queue survives closing the app (resume banner). Real background encoding needs Apple's background GPU permission (needs the developer account).

## Experimental (Settings → Lab, off by default)
- **Encoder test:** constant quality, see above.
- **Photos:** counts photos by type and what HEIC could free; can convert PNG screenshots and JPEG photos to HEIC. Each copy is checked at full size (average and worst spots, brightness and colour; stricter for screenshots). Edited, Portrait and Live Photos are skipped. Turning the switch off removes everything about photos.

## Build & test
- **CI** (`.github/workflows/build.yml`, every push to `main`): builds with Xcode 26 on macOS 15, runs unit + UI tests in the simulator, publishes an unsigned `.ipa` and screenshots to the `ci-output` branch (for Sideloadly).
- **Benchmark** (`bench.yml`, start by hand): real Xiph.org clips → the app's compressor → VMAF/SSIM/PSNR + 100 % crops on the `bench-output` branch. Run it after any change to rate control or thresholds.
- **Tests** (`MyAppTests/`): encoder, HDR, orientation, quality check, library end-to-end, photos, benchmark. `MyAppUITests/` taps through the whole app incl. the iOS dialogs.

## Known limits
- Faces/people, captions and Memories are not copied (no PhotoKit API).
- Videos in shared albums are skipped.
- File size comes from `PHAssetResource`'s undocumented `fileSize` key. If Apple removes it, sizes show as 0 and the scan finds nothing.
- Ads are written against Google Mobile Ads SDK 12 / UMP 3 but not compiled yet.

## Real-device checklist (before anything that touches saving or deleting)
- [ ] SDR 1080p clip → smaller, plays, date/place correct in Photos
- [ ] HDR 4K iPhone clip → still shows "HDR" in Photos
- [ ] Auto-FPS (30↔60) clip → plays without hitching
- [ ] Portrait video → orientation correct
- [ ] Video in 2 albums → copy is in both albums
- [ ] Favourite → copy is favourite
- [ ] iCloud-only video ("Optimize iPhone Storage") → downloads, then compresses
- [ ] Leave the app mid-batch → video pauses, redone on return; close the app → resume banner
- [ ] Stop mid-batch → no half-saved files
- [ ] Deny the delete dialog → nothing deleted, list kept
