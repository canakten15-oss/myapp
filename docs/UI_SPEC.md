# UI spec v0.10 (decided 2026-12-01 with Can)

Look: dark, three blues (Settings), the diagonal slash as the identity.
Numbers everywhere: **odometer** (each digit rolls vertically): thin condensed digits, soft blur while rolling, no bounce.
Haptics only; sound only at the end of a batch / big delete.

## Working screen
1. Top: "VIDEO 4 OF 6" + Stop → confirm ("Finished videos are kept, the current one is thrown away." Stop / Keep going).
2. Card: poster still with slow zoom (few % over the video). Part the slash has passed: sharp, full colour;
   still to come: dimmed. Slash line with a fine light edge. Live size badge "160.9 MB → ~45 MB".
3. Steps under the card: **Test · Slash · Check · Save**. Current fills, done get a check; the big % is the current step.
4. Total line: "4 of 6 · 548 MB slashed" (odometer) + time.
5. Time: smoothed over 30 s, "Estimating…" before; never jumps up (holds if the estimate rises);
   "~4 min" rolling, under a minute seconds in 5 s steps; small "done around 17:42".
6. Queue strip: thumbnails of the batch; done ones "−XX %", current highlighted, rest dimmed.
7. Ad 300×250 at the bottom. One small line "Keep Slash open…" (only here).
8. Video done (~2 s): slash cuts through + white flash on the line → size rolls down with suspense
   (fast then slow, haptic ticks) → lands with firm haptic, "−73 %" pops → card moves into the queue strip,
   next comes in. Last video: leads into the result screen.

## Main screen
- Hero: "Slash could free" big number (odometer) + iPhone storage bar (videos · slashable · rest, total capacity)
  + "✓ 4.49 GB freed so far". Shows the cached last scan instantly; refresh quietly, new tiles fade in.
- Resume: slim banner "1 video left · Continue ›".
- Tabs: segmented (To do / Shrunk / Can't shrink).
- Grid: pinch to switch 2 / 3 / 4 columns (default 2). Biggest first + small sort menu.
- Tile: only GB + ⓘ button (info: expected savings for the level, date, length, resolution, HDR).
- Select: a diagonal slash cuts across the tile corner as the check mark, light haptic, numbers roll.
- Bottom panel collapsed to a slim "Tap videos to select" bar; springs open at the first selection
  (shrink bar, level cards, button).
- While scanning: skeleton tiles, no "To do · 0".

## Result screen + Compare
- Full screen, opening out of the working card. Big number (odometer), cut before→after bar, list with Compare.
- Delete fixed at the bottom (never scrolls away) + Share. "Done" buttons readable.
- Compare: **slash split** by default (diagonal divider you drag, copy one side, original other, playing in sync,
  pinch zooms both) + **hold anywhere** for the full original.
- Share card: big number + cut bar + row of the slashed thumbnails.
- Delete: ≥ ~1 GB freed = celebration (number counts up, storage bar shrinks live, firm haptic + sound,
  then review/share prompt); below: quiet check.

## Onboarding
- 3 pages, each a live mini animation: a video being slashed with the size rolling down / nothing leaves the
  iPhone / the compare split.
- After photo access: full-screen "Slash could free 72 GB" counting up, then the main screen.

## Settings
- Custom dark, grouped: Look (3 blues) · Videos · **Lab** (Photos, Encoder test) · Report · About.

## Shrunk tab
- Tap → detail card: before→after, level, quality score, date; buttons Compare / Delete original.
