# Slash — context for Claude

Read this first, then check what changed since it was last updated. Keep it current: update it in the
same commit as every version bump.

## Before answering anything about Slash
1. `git log --oneline -10` on `main` **and** open PRs/branches (work may not be merged yet).
2. `grep MARKETING_VERSION project.yml` = current version. Top of `CHANGELOG.md` = what's in it.
3. If this file's "Last updated" version is older than `project.yml`, read the CHANGELOG entries in between
   and update this file.
4. Never recommend a feature or fix without checking the code: many things already exist (see Feature state).

Last updated: **0.11.0 (build 20), 2026-12-08** — PR #2 (`v0.11-variants`), CI green, not merged yet.

## What it is
Free, ad-funded iOS app (repo `canakten15-oss/myapp`, placeholder target name `MyApp`, display name **Slash**)
that makes smaller copies of big videos in the photo library on-device, checks each copy, and deletes
originals only after the iOS confirmation. Languages: en, de, tr (`Resources/Localizable.xcstrings`).

## Owner's fixed decisions (don't re-litigate)
- Ads only on the working screen while a batch runs (300×250 + opt-in playable). Never before/after a job,
  never full-screen automatic. Strategy = volume. No paid user acquisition. Details: `docs/MONETIZATION.md`.
- User picks videos himself (nothing pre-selected), two levels: Max savings / Best quality.
- Never mention HEVCut or imitate it.
- Colour: blue (Electric / Estoril / Royal picker), not green, not Galatasaray-themed.
- Presentations about Slash are technical only — business model stays out.
- Apple Developer account: later. Install = unsigned .ipa via Sideloadly.
- Separate future app planned for audio + PDF (plan doc: claude.ai artifact "Audio + PDF Shrinker — Plan").

## Map
| Path | What |
|---|---|
| `Services/VideoCompressor.swift` | AVAssetReader/Writer HEVC pipeline: probe search on 3 s pieces, bitrate ladder, constant-quality (lab), safety floor + flat-curve brake, extra-track passthrough, MV-HEVC for spatial |
| `Services/VideoVariants.swift` | slo-mo / Cinematic / spatial / ProRes / HDR detection, ProRes reference bitrate, per-kind copy checks, post-save "lost in library" check |
| `Services/QualityCheck.swift` | full-res luma SSIM, frame-matched, 75 % mean + 25 % worst |
| `Services/FrameCheck.swift` | frame count / gaps original vs copy |
| `Services/PhotoLibraryService.swift` | PhotoKit scan, load, save (video, HEIC photo, Live Photo), delete, "Slash – compressed" album |
| `Services/PhotoCompressor.swift` | PNG/JPEG → HEIC and ProRAW → HEIC with block-SSIM + colour check |
| `Services/LivePhotoShrinker.swift` | Live Photo: still untouched, video part re-encoded, saved as .photo + .pairedVideo |
| `Services/PhotoScan.swift` | `PhotoKind` (heic, jpeg, png, raw, other, live) + photo counting |
| `Services/SafetyMonitor.swift` | heat / battery pauses, photo parallelism |
| `Services/BackgroundRunner.swift` | iOS 26 continued processing, finish sound, notification |
| `Services/AdService.swift` | AdMob, compiled only when the SDK package is enabled |
| `ViewModels/LibraryViewModel.swift` | video batch, records (`ShrunkRecord`, `RejectedRecord`), test report, delete |
| `ViewModels/PhotoViewModel.swift` | photo batches (Photos lab) |
| `Views/` | ContentView (library), WorkingView, ResultView, CompareView, SettingsView (Videos + Lab), PhotoViews, Theme |
| `mac/` | Python script to shrink the iCloud library from a Mac |
| `docs/` | ARCHITECTURE, ROADMAP, UI_SPEC, MONETIZATION, APP_STORE(_PLAN) |

## Feature state (0.11.0)
- Videos: HEVC 10-bit, HDR (HLG/PQ, Dolby Vision level reported), metadata + albums + favourite kept,
  spatial audio passthrough (lab, on), probe search, A/B test + constant quality (lab, off).
- Kinds: slo-mo (offered), Cinematic (depth copied, checked with `CNAssetInfo.isCinematic`), spatial
  (MV-HEVC, iOS 18+), ProRes (aimed from 0.2 bpp). Skipped: edited, time-lapse, shared, Apple Log, ProRes RAW.
  Copies Photos doesn't recognise as the same kind → `lostFeature`, original never offered for deletion.
- Photos lab (Settings → Lab, off by default): counting, PNG → HEIC, JPEG → HEIC, ProRAW → HEIC (SDR only),
  Live Photo video part.
- Not on a real iPhone yet: everything new in 0.11 (only CI/simulator tested).

## CI / tooling gotchas
- `.github/workflows/build.yml` (macos-15, Xcode 26): build-for-testing (simulator) → archive unsigned
  .ipa → tests. Results + .ipa are force-pushed to branch `ci-output` (`myapp_v<version>_unsigned.ipa`).
  From a Claude session, artifact zip downloads are blocked by the proxy; fetch the .ipa from `ci-output` with git.
- Runs on push to `main` and on PRs. Full run ≈ 25 min (tests are slow: real encodes in the simulator).
- `Cinematic` framework is not in the simulator SDK → always behind `#if canImport(Cinematic)`.
- `gh` GraphQL is blocked in Claude sessions: use `gh api repos/...` REST (e.g. create PRs via `/pulls`).
- Swift 5 mode; deployment target iOS 17.0. New iOS 18 API → `#available` / `@available`.
- Deliverable file names carry the version number.
- New user-facing strings are auto-extracted; add de/tr translations in `Localizable.xcstrings`.
