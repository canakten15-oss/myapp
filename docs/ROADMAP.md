# Roadmap

## Next: quality safety nets (decided 2026-12-01)

Found on a real test: an iPhone 7 H.264 video (4K30, 49 Mbit/s, red flare smoke) went 124 MB → 6.1 MB (−96 %)
in constant-quality mode at CQ 0.23 (~2 Mbit/s). SSIM still said 0.973, but at 1:1 the smoke shows visible
blocks and the grain is gone. Luma SSIM (mean) is blind to blocking in dark, smooth, mostly red areas.
Realistic for that video: −70 to −80 % (H.264 → HEVC plus less noise), not −96 %.

1. **Bitrate floor**: never below a minimum for the resolution and frame rate
   (about 8–10 Mbit/s for 4K30, scaled by pixels per second), in both modes.
2. **Flat-curve brake**: if the probe score barely changes while the bitrate/quality value halves,
   the metric is saturated: stop going lower.
3. **Stricter check**: pool the worst blocks of each frame instead of the mean (blocking is local),
   add chroma (Cb/Cr), more frames.

Keep the originals of the three −94/−96 % copies from 2026-12-01 until this is in.

## Then
- Constant quality as default once 1–3 are in and an A/B on the same videos shows it wins.
- Encoder settings (quality over speed, adaptive quantisation), then both together.
- Photos part 1: PNG screenshots → HEIC behind the Photos switch (3,960 / 8.2 GB on the test phone).
  Photos part 2: JPEG → HEIC, carefully (53,792 / 23 GB, mostly already compressed, ~25–35 %).
- Developer account → TestFlight from CI, background GPU permission.
