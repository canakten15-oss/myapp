# Roadmap

## Done: quality safety nets (v0.10, 2026-12-01)

Found on a real test: an iPhone 7 H.264 video (4K30, 49 Mbit/s, red flare smoke) went 124 MB → 6.1 MB (−96 %)
in constant-quality mode (~2 Mbit/s). SSIM still said 0.973, but at 1:1 the smoke showed blocks and the grain was gone.

1. **Bitrate floor**: done. ≈ 7.5 Mbit/s for 4K30, ≈ 11 Mbit/s for 4K60, scaled by pixels per second, both modes.
2. **Flat-curve brake**: done. A much smaller piece that scores about the same stops the search.
3. **Stricter check** (worst blocks + colour): tested on real pairs and **dropped**. It scored a good copy worse than the bad one.

Keep the originals of the three −94/−96 % copies from 2026-12-01 until v0.10 has been re-tested on them.

## Then
- Re-test the −94/−96 % videos on v0.10.
- Constant quality as default once an A/B on the same videos shows it wins.
- Encoder settings (quality over speed, adaptive quantisation), then both together.
- Photos: PNG → HEIC and JPEG → HEIC are in v0.9.5 behind the Photos switch. Next: test on the real library
  (3,960 PNG / 8.2 GB and 53,792 JPEG / 23 GB on the test phone; JPEG realistic ~25–35 %).
- Developer account → TestFlight from CI, background GPU permission.
