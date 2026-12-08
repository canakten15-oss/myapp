# Changelog

## 0.11.0 - 2026-12-08
Special kinds of video, plus ProRAW and Live Photos in the Photos lab.
- **Slo-mo** (was always skipped): now offered. Encoded at its full frame rate (120/240 fps); a copy with fewer frames per second is thrown away. After saving, Photos must show the copy as slo-mo, else the original is kept and never offered for deletion. Edited slo-mo (changed slow part) is still skipped
- **Cinematic** (was compressed and silently lost its depth): the depth track and focus decisions are copied untouched, linked to the picture; the copy must pass Apple's own Cinematic check (Cinematic framework) before it is saved, and Photos must show it as Cinematic afterwards
- **Spatial video** (was compressed to flat 2D): both eyes are read and encoded as MV-HEVC, with camera baseline, disparity adjustment, field of view and hero eye carried over. A copy without the second eye is thrown away. iOS 18+; on iOS 17 spatial videos are skipped
- **ProRes**: the target bitrate is now measured from what HEVC needs (0.2 bits/pixel/frame, ≈ 50 Mbit/s 4K30), not from ProRes' own 700 Mbit/s. Before, "25 % of the source" still meant ~175 Mbit/s. Apple Log and ProRes RAW are skipped (kept as they are): tagging Log as normal video would change every colour
- **HDR / Dolby Vision**: unchanged (10-bit, HLG/PQ, DV level in the report)
- Extra tracks: timed metadata (camera data, Live Photo still time) is now copied with every video; if the writer refuses it, the video is redone without it, as with spatial audio
- Picture track: picked by size, not "first video track" (Cinematic files have a second one for depth). Quality and frame checks use the same track
- Settings → Videos: switches for Slo-mo, Cinematic, Spatial (all on). Tiles show a SLO-MO / CINEMATIC / 3D badge; the detail card shows the kind
- **Photos lab: ProRAW → HEIC.** The RAW is developed with Core Image's RAW pipeline and checked at full size against that. One at a time (48 MP in memory). Standard range only (no HDR highlights) and no RAW editing afterwards, said before starting
- **Photos lab: Live Photos.** Only the ~3 s video part is shrunk (Best quality check); the still stays byte-for-byte the same. Saved as a new Live Photo; if Photos doesn't show it as Live, the original is kept
- Tests: ProRes reference bitrate, ordinary video is no special kind, timed metadata track survives compression

## 0.10.3 - 2026-12-05
- Heat: photos run 3 at a time only while the iPhone is cool, 1 at a time once it gets warm, with a short break between items, so the hard "too warm" pause is reached less often
- Test report: every pause is logged with its length and reason ("Paused 2 min 40 s (too warm)")

## 0.10.2 - 2026-12-02
- Photos: 3 at a time (downloads from iCloud and saving overlap with converting). Batches can be continued after an interruption ("N photos left · Continue"), pause when hot or the battery is low. Safety net: a photo that already has a copy is never converted again
- JPEG photos: "Only photos over 1 MB" (on by default): most of the space, a fraction of the time
- Lab: A/B test: every video in both encoder modes, the smaller passing copy is kept, both in the report
- Lab: keep spatial audio (on): the iPhone's spatial audio track is copied unchanged; if the writer refuses it, the video is redone without it and the report says so
- Fix: the app crashed when opening Compare (v0.10.1 started both videos with a host-clock call that can throw). Both now start with plain play in the same moment, the drift correction keeps them together
- docs/APP_STORE_PLAN.md: the plan from developer account to launch

## 0.10.1 - 2026-12-02
- Compare (video): holding for the original no longer starts when you touch the slash handle; the handle drag always wins. Both videos start on the same clock tick; small drift is corrected by nudging the original's speed instead of seeking (no more jumps); scrubbing pauses both and restarts them together
- Compare (video + photo): a zoomed picture no longer covers the buttons below, so you can switch Copy/Original while zoomed at the same spot. Photos: hold anywhere for the original too
- Working screen more compact (card 190 pt, smaller queue thumbs) so the ad space at the bottom stays free
- The Slash button is ready right away: a batch can start from the instantly shown list while the library scan is still running; the scan then doesn't touch the running batch

## 0.10.0 - 2026-12-01
Design pass (spec: docs/UI_SPEC.md) plus quality safety nets.
- Safety nets: minimum bitrate for the picture size (≈ 7.5 Mbit/s 4K30, 11 Mbit/s 4K60) and a flat-curve brake (a much smaller piece that scores the same means the score is blind: don't go lower). Found with an iPhone 7 video that went to 2 Mbit/s with visible blocks while SSIM still said 0.97. A "worst spots + colour" check was measured on real pairs and dropped: it scored a good copy worse than the bad one
- Odometer numbers everywhere (digits roll), smooth counting
- Working screen: card sharp where the slash has passed, dimmed ahead, slow zoom, glowing slash line; live size badge; steps Test · Slash · Check · Save; total line with time ("~4 min", never jumps up, "done around 17:42"); queue strip with −XX %; size reveal with haptic ticks when a video is done; Stop asks first
- Main screen: instant start from the last scan; hero number + iPhone storage bar; slim resume banner; segmented tabs; pinch for 2/3/4 columns; sort menu; tiles with size + ⓘ; slash corner as the check mark; bottom panel collapsed until something is selected; skeleton tiles while scanning
- Result: full screen, number rolls up, cut bar, Delete fixed at the bottom; share card with the bar and thumbnails; celebration with live storage bar when ≥ 1 GB is freed
- Compare: slash split (drag the diagonal, both play in sync, pinch zooms both), hold for the original, Split / Copy / Original
- Onboarding: three live demos; after access a full-screen "Slash could free …" moment
- Settings: dark and grouped (Look, Videos, Lab, Test report, About); Shrunk tab opens a detail card

## 0.9.5 - 2026-12-01
- Experimental, behind Settings → Photos: convert screenshots (PNG) and JPEG photos to HEIC. Choose 50 / 200 / 1000 / all (biggest first). Each copy is checked at full size: average and worst spots of brightness plus colour; screenshots need more (text must stay sharp). Tries quality 0.70/0.80/0.90 for screenshots, 0.60/0.70/0.80 for photos and keeps the first that passes and is clearly smaller. Date, place, camera data, orientation, favourite, albums and the HDR gain map are kept. Edited, Portrait and Live Photos are skipped. Compare at full size with zoom, then delete originals (iOS asks). One line per batch in the test report

## 0.9.4 - 2026-11-30
- Experimental, off by default: Settings → Photos. Counts photos by type (HEIC, JPEG, PNG/screenshots, RAW/ProRAW), shows GB per type and what a conversion to HEIC could free. Only counts, changes nothing; the count also goes into the test report. Turning it off removes everything about photos

## 0.9.3 - 2026-11-30
- Experimental: constant-quality encoding (Settings → Encoder test). The encoder spends bits where the picture needs them instead of a fixed average; a binary search on 3-second pieces finds the lowest quality value that still passes. Falls back to average bitrate on devices that don't support it. Report shows "CQ 0.62 ≈ 21 Mbit/s"

## 0.9.2 - 2026-11-30
- Aims at the target: tests 3-second pieces and homes in on the lowest bitrate that still passes the quality check (goes lower on easy videos, higher only where needed). Best quality starts at 32 % instead of 42 %
- Frame rate: the encoder is told the highest frame rate, not the average. Auto-FPS videos (30↔60) got a Dolby Vision level for 48 fps, which can make playback hitch
- Copies start at the same first frame as the original (a frame from the hidden lead-in no longer slips in)
- Frame check: counts frames and gaps in original, encoder input and copy; a copy missing frames is thrown away. Report shows frames and the Dolby Vision level
- Spatial audio: result screen and Shrunk tiles say when a copy has stereo instead of spatial audio
- Level cards: shorter text (German was cut off); "All slashed" instead of "0 MB"

## 0.9.1 - 2026-11-24
- New look: dark, with the slash as the identity (logo, app icon, condensed type, diagonal cut in bars and on the video)
- Three blues to choose from in Settings: Electric, Estoril, Royal. No more green
- Library: big "could free" number, tabs instead of stacked grey cards, large video tiles with a playing preview (the first fully visible one, or hold a tile)
- Bottom panel: the shrink bar shows the cut live, two level cards, bigger button
- Working screen: the slash moves across the current video; "saved" shows the estimate until the first video is done
- Background: leaving the app no longer fails a video. It pauses and redoes that video when you come back (iOS stops the encoder in the background; real background work needs Apple's background GPU permission)

## 0.9.0 - 2026-11-24
- Probe search: tests a lower step first on the 3-second piece, so easy videos come out smaller
- Encoder: keyframe every 4 s, B-frames, 10-bit also for SDR
- Compare screen: watch the copy and switch to the original at the same moment, before deleting anything
- Result screen: compare → share → delete; share card "I freed X GB with Slash"
- Library overview: all videos, total size, what Slash could free
- Smart selection: biggest 5/10, over 1 GB, by year
- Phone vs iCloud: shows which savings free space on this iPhone and which only in iCloud
- Pauses when the iPhone is hot or the battery is low and unplugged; continues by itself
- iOS 26: keeps working in the background with system progress on the Lock Screen; notification when done
- Resume an interrupted batch
- Onboarding (3 pages) before the photo-access question
- German and Turkish
- Finish sound + haptic; App Store rating asked once, right after space was freed

## 0.8.1 - 2026-11-22
- App name: Slash (home screen, title, texts, report). Copies now go to the album "Slash – compressed"

## 0.8.0 - 2026-11-22
From the first real iPhone test (iPhone 16 Pro, 8 videos):
- Quality check matches frames instead of timestamps: copies of videos with a hidden lead-in were compared against neighbouring frames and wrongly rejected (0.92–0.95 instead of ~0.98)
- 3-second probe from the middle of the video picks the right step before the full encode; hopeless videos are skipped in seconds
- No more "optimize for network use" rewrite: peak free space needed roughly halved (fixes "Disk Full" on a 4.8 GB video)
- Honest free-space check before each video (incl. iCloud download); smallest videos first when space is tight; temp files cleaned on launch
- List in three sections: To do / Shrunk / Can't shrink (remembered, swipe to try again)
- Level, live savings estimate and Compress button together in the bottom bar
- Timer: speed from the last 30 s, smooth countdown, no jump on a second pass; stage labels (Quick test, Compressing, Second try, Finishing, Checking, Saving)
- Result screen after a batch with "Delete N originals"
- Every copy also goes into the album "MyApp – compressed"
- Test report is its own page; logs source fps/bitrate and every attempt
- Version number shown correctly; sleeker look with one accent colour

## 0.7.0 - 2026-11-21
- Bitrate ladder replaces quality mode: smallest rung first, one retry higher, otherwise keep the original
- Quality check at full resolution (was 360 px), 10 frames, worst frame weighted in
- Best quality always spends more bits than Max savings
- Real-footage benchmark with VMAF (bench.yml)

## 0.6.0 - 2026-11-17
- Test report in Settings: size, savings, mode, quality score and time per video; shareable
- UI test that taps through the whole app incl. the iOS permission and delete dialogs
- CI builds an unsigned .ipa for sideloading

## 0.5.0 - 2026-11-16
- Quality-target encoding: file size adapts to each video's content; automatic fallback to fixed bitrate on unsupported devices
- Automatic quality check (SSIM on 6 sample frames); a copy that is visibly worse is discarded and the original kept
- "Checking quality..." status; debug log of mode, similarity and size for calibration

## 0.4.0 - 2026-11-16
- Opt-in "Play something while you wait" button on the working screen: full-screen ad only on tap, video off, compression continues behind it
- Ads are loaded only while a batch runs and dropped as soon as it ends

## 0.3.0 - 2026-11-15
- New working screen during a batch: overall progress, current video, space saved, time left
- Ads: one 300x250 banner (image or muted video) ONLY on the working screen while compressing
- Removed the full-screen ad completely; no ads before or after a job

## 0.2.0 - 2026-11-15
- Nothing is pre-selected; users choose every video themselves
- Two compression levels on the main screen: Max savings / Best quality, with live savings estimate
- Quality option removed from Settings

## 0.1.0 - 2026-11-15
- First prototype: scan, HEVC compression (SDR + HDR), metadata/album copy, confirmed batch delete
- Optional AdMob interstitial after batch (off by default)
- Mac command-line script (ffmpeg + osxphotos)
