# omarkable branding

omarkable is a community project, not affiliated with Omarchy, its authors or the Omacom Foundation, nor with reMarkable AS. Omarchy is a trademark of its owners; used with attribution, community project, not affiliated. reMarkable is a trademark of reMarkable AS. The name is always "omarkable", never "Omarchy" on its own, and nothing here claims to be official.

Owner of this area: branding (`branding/**`, this file). The top bar and lock screen contract is in `docs/SPEC.md`, section "Top bar and branding".

## The chosen design: "Paper Wink"

![final preview](../branding/concepts/final-preview.png)

- **Mark**: the official Omarchy logo (its 15 x 15 grid of 80-unit cells, kept as published except at the folded corner: outer frame, inner frame, the three one-cell bridges and the gap in the bottom edge) turned into a sheet of paper. Its top-right corner is folded over as a solid dog-ear (4 x 4 cells), the inner frame opens towards the fold, and a winking terminal face lives in the inner square: a dot eye, a `>` prompt eye and a smile.
- **Wordmark** (v2, see below): `omarkable` in round, monoline geometric lowercase, drawn as pen strokes with round ends, every letter in one weight (stroke 11 units on a 50-unit x-height), underlined by a hand-drawn pen stroke under the whole word: a filled swoosh that lands blunt under the "o", swells, rises slightly and thins to a point just past the "e".

Why this one: it was the best overall in a three-round concept search with Astra 6.3 (OpenAI gpt-6.3-astra through the Codex CLI), and both Astra's judgment of the comparison sheet and our own review ranked it first. It leans Omarchy (the real Omarchy mark, terminal prompt, keyboard-first wink) while the folded page and the pen-stroke letters carry the paper side, so it lands close to half and half; it is cute, and it stays legible at 32 px on e-ink.

Concept source: round 3, concept 5 (`branding/concepts/round3/r3-c5-*`, Astra's "Paper Wink"), refined by hand in `branding/tools/build.py`: frame snapped to the Omarchy grid (every edge a multiple of 80 units, so at 30 px each cell is exactly 2 px), a clean dog-ear without slivers, the face re-centred with at least 2 px between the prompt eye and the smile at bar size, and the wordmark redrawn from scratch with true circles for every bowl and optical spacing (first with one stroke weight per half, since v2 in one weight with the pen underline).

## Wordmark v2: one weight and a pen underline

The owner was not in love with the first wordmark: its bold "omar" put the weight on "Omar", a name that is not his and that he does not like. In his words, just that font saying omarkable would be fine. Of the concepts he liked round 3's r3-c3 wordmark almost the best (Omarchy's block capitals with a pen stroke under MARK), and he named the best combination: the current logo, the current font in the same weight throughout, and an underline drawn with a pen under the whole word, like the stroke under "never" on another product page's download page (a filled, tapered swoosh, thick on the left, thinning to a point on the right, rising slightly).

What changed (all in `branding/tools/build.py`, the mark untouched):

- Every letter is now stroke 11 (between the old 14 and 9), so no part of the name is emphasised; the m's arch was widened a little for the lighter stem and the extra space at the old weight change (r to k) is gone.
- A pen stroke runs under the whole word: a quadratic centre line that rises 15 units and levels off towards the right, a round cap where the pen lands (62% of the full width), full width (12.5 units) at 28% of its length, then a taper to a point 5% past the "e". It is placed 10 units below the round letters' overshoot, which keeps 2 clear pixel rows between letters and stroke at bar size, and the curve was tuned for the long, low word (the earlier swoosh rises much more steeply over a short word).
- Bar PNGs now hold 30 px of ink (letters plus pen stroke) in the 32 px canvas, the same as the mark's 30 px of artwork; the letters are about 22 px tall, the letter strokes about 3 px and the pen stroke about 2.3 px at its cap and 3.6 px at its thickest. The letters, not the ink box, are centred, so the pen tip overhangs to the right.
- The accent variant colours only the pen stroke (and, as before, the mark's dog-ear and `>` eye); the letters stay black.

The alternate he asked for, for comparison: r3-c3's block capitals with the same pen stroke under the whole word, placed below the R's descending leg. Its first build (`branding/concepts/wordmark-v2/`, kept as a record and no longer built) blurred at 32 px because its 51-unit grid did not land on whole pixels; it is now style 2, below.

![wordmark v2 comparison](../branding/concepts/wordmark-v2-compare.png)

`branding/concepts/wordmark-v2-compare.png` shows both, large, at the 32 px bar height (1:1 and enlarged 4x), next to the mark as in the bar, and in a mock bar at 40 and 80 px.

## Style 2: Omarchy lettering

Operator decision 2026-12-24: the main brand stays as merged, and the r3-c3 alternate becomes a second style that users can pick in settings. Style 2 is the same mark with round 3's r3-c3 block capitals (Omarchy's own wordmark lettering, read from `branding/concepts/round3/r3-c3-wordmark.svg` at build time) and the same pen stroke under the whole word. Both styles are also used as the desktop background and the boot screen. Files: `branding/dist/style2/`, with every file name of the main set.

![both styles](../branding/concepts/styles-compare.png)

- **Crisp at bar size.** The capitals sit on Omarchy's wordmark grid of 51 x 50 unit cells. `build.py` reads every outline as whole cells and draws each cell as a 50 x 50 unit square (2% narrower than the original, not visible), and every raster uses a whole number of pixels per cell on a whole-pixel origin: 1 px in the 32 px bar, 2 px at @2x, 6, 8 and 10 px on the screens. The build renders the letters alone at each of these sizes and fails if any pixel is partly covered, so a blurred letter edge cannot ship.
- **In the bar**: `wordmark-bar.png` is 122 x 32 (`@2x` 244 x 64). Capitals 16 px tall (the M's raised centre 17, the R's legs 18), letter strokes 3 px wide and 2 px high, 2 clear rows, then the pen stroke (3 px at its thickest). 26 px of ink, centred top to bottom with 3 px clear above and below; letters centred left to right, the pen tip overhangs to the right.
- **Pen stroke**: the main style's curve, 3 cells at its widest, 2 cells below the letters, rising 3.4 cells, ending 5% past the E.
- **Accent** variants colour only the pen stroke (and the mark's dog-ear and `>` eye), as in the main style.

`branding/concepts/styles-compare.png` shows both styles: the 40 px mock bar (1:1 and 3x), then wallpaper, boot splash and both lock screens, downscaled.

## Screens

For both styles. Landscape screens are 2160 x 1620 (the session runs rotated to landscape with the Type Folio). White, pure black ink, no grey fills (the only grey pixels are edge anti-aliasing; the build fails on any colour in a non-accent screen). The letters are centred under the mark; mark sizes are multiples of 15 px placed on whole pixels, so the mark's grid is pixel-exact.

| Screen | File | Lockup |
|---|---|---|
| Wallpaper | `wallpaper-2160x1620.png` | mark 300 px over a 600 px wordmark (style 2: 6 px per cell, 649 px), 30 px above centre. About a third of the height, the rest white, so it sits quietly behind windows |
| Boot splash | `boot-2160x1620.png` | mark 600 px over a 900 px wordmark (style 2: 8 px per cell, 864 px), ink ending 96 px above the bridge's text band |
| Lock, landscape | `lockscreen-2160x1620.png`, `lockscreen-accent-2160x1620.png` | mark 540 px over a 1080 px wordmark (style 2: 10 px per cell, 1081 px), 40 px above centre |
| Lock, portrait | `lockscreen.png`, `lockscreen-accent.png` (1620 x 2160) | main: as merged, mark 560 px over a 1080 px wordmark. Style 2: mark 570 px, 10 px per cell |

**Boot text band** (for the panel bridge): x 480, y 1270, 1200 x 80 px in the landscape PNG, the same for both styles, and in `styles.json` as `boot_text_area`. The build fails unless the band and 8 px around it are pure white. The bridge draws one centred status line in it ("starting...", cap height up to about 40 px) while the session starts; the PNG is landscape, so the bridge rotates it (and the band) to the panel's portrait framebuffer.

## Brand wallpapers (the omarkable theme's backgrounds)

The omarkable e-ink theme starts on the branding style's own wallpaper (`paper-wink`, its `default_background` and first in its list: the style's Wallpaper above, the mark over the lettering) and cycles on through five brand wallpapers (`omarkable-theme background next`, docs/rootfs.md "Backgrounds"). The grid design (`blueprint`, the mark on its ruled 15 x 15 grid) was the default until 2026-12-26 and was dropped at the operator's word ("the grid does not look good"). `branding/tools/wallpapers.py` draws them from the shapes in `build.py` (the mark on its 80-unit grid, the wordmarks with the pen underline), each in four files: `bg-<design>-paper.png`, `bg-<design>-color.png` and the same with `-portrait` (2160 x 1620 and 1620 x 2160, the session's landscape and portrait outputs). The top 100 px carry nothing that matters: the bar sits there.

| Design | Paper | Color |
|---|---|---|
| `mark` | the mark alone, 900 px, a little above the centre | dog-ear and prompt eye in green |
| `wordmark` | the wordmark across 70 % of the width with its pen stroke, the mark small above it; built for both styles (main lettering in `dist/`, Omarchy's in `dist/style2/`, whole pixels per letter cell) | the pen stroke in green |
| `dotgrid` | a dot-grid page (a dot every 54 px, about 6 mm, like a notebook template) with the mark in the lower right corner on a clear patch | green-gray dots, green accents |
| `tiles` | small marks in staggered rows, light gray: a quiet pattern | pale sage marks with a few in the brand green |
| `field` | a soft gray gradient field with the mark in black | a full brand-green gradient field (light to deep) with the mark knocked out in white, its dog-ear in deep green |

Paper files are pure grayscale (8-bit gray PNG; the build fails on any color in them); color files must hold enough color for the panel bridge to draw them in color (the build fails below 1,000 pixels whose channels differ by more than 24). All 24 files together are about 690 KB. Rebuild with `python3 branding/tools/wallpapers.py`; two runs give byte-identical files.

## Picking a style: `styles.json`

`branding/dist/styles.json` lists both styles for the session's settings code:

```
{"version": 1, "default": "main", "boot_text_area": {"x", "y", "width", "height"},
 "styles": [{"id": "main" | "omarchy", "name": "...", "files": {"<role>": "<path>"}}]}
```

Paths are relative to the folder holding `styles.json` (main: `wordmark.svg`, omarchy: `style2/wordmark.svg`). Both styles have the same roles: `mark`, `mark_accent`, `mark_bar`, `mark_bar_2x`, `mark_bar_accent`, `mark_bar_accent_2x`, `wordmark`, `wordmark_accent`, `wordmark_bar`, `wordmark_bar_2x`, `wordmark_bar_accent`, `wordmark_bar_accent_2x`, `lockscreen_portrait`, `lockscreen_portrait_accent`, `lockscreen_landscape`, `lockscreen_landscape_accent`, `wallpaper`, `wallpaper_accent`, `boot`, and a `<role>_svg` source for each screen. The names shown in settings are "Paper Wink" (main, the default) and "Omarchy lettering". `style2/` holds every file name of the main set (its mark files are identical), so swapping the folder works as well.

## Font and license

No font is used or needed at runtime. Every letter in `wordmark.svg` is a stroked path and the pen underline a filled path, both drawn for this project in `branding/tools/build.py` (geometric construction, no typeface outlines copied), released under the repository's MIT license. Style 2's capitals follow Omarchy's own wordmark lettering (`branding/upstream/omarchy-wordmark.svg`, via r3-c3) and carry the same attribution as the mark: Omarchy is a trademark of its owners; used with attribution, community project, not affiliated. The mark reuses the published Omarchy logo geometry (`branding/upstream/omarchy-logo.svg`, see `branding/upstream/README.md` for source, date and attribution). reMarkable's logo and wordmark typeface are not used anywhere.

## Colors

| Role | Hex | Where |
|---|---|---|
| Ink | `#000000` | everything, always; the only color in the top bar |
| Paper | `#FFFFFF` | background (bar PNGs are transparent, lock screen is white) |
| Accent (optional) | `#678549` | lock and first-run screens on the color panel only (the `*-accent*` files): the dog-ear, the `>` eye and the pen underline (the letters stay black). A mid green from the official Omarchy OMA logo palette; 4.2:1 against white, where Omarchy's bright `#9ece6a` is only 1.8:1 and washes out on the Gallery 3 panel. The omarkable e-ink theme's color variant also uses it under the shown workspace and the menu's current row; the other e-ink themes use their own accent in the same places |

## Files (`branding/dist/`)

| File | Size | Use |
|---|---|---|
| `mark.svg` | viewBox 1200 | the square mark, black; app icon source |
| `wordmark.svg` | viewBox 508.63 x 107.91 | the horizontal wordmark with its pen underline, black |
| `mark-accent.svg`, `wordmark-accent.svg` | same | accent variants (lock screen only) |
| `mark-white.svg`, `wordmark-white.svg` | same | white variants for dark pages: the README shows them on GitHub's dark theme (a `<picture>` source for `prefers-color-scheme: dark`, the black files as the fallback); only the ink colour differs from the black files |
| `mark-bar.png`, `mark-bar@2x.png` | 32 x 32, 64 x 64 | top bar, left, before workspaces 1 to 5. 30 px of artwork plus 1 px padding (2 px at 2x), so the grid lands on whole pixels |
| `wordmark-bar.png`, `wordmark-bar@2x.png` | 161 x 32, 322 x 64 | top bar, center. 30 px of ink (letters and pen stroke; 60 px at 2x) with 1 px clear above and below, letters centred left to right |
| `mark-bar-accent*.png`, `wordmark-bar-accent*.png` | same | accent bar variants; not used by the default bar, which stays black |
| `lockscreen.png`, `lockscreen.svg` | 1620 x 2160 | lock, login and first-run screens: mark 560 px above a 1080 px wordmark (pen stroke included), letters centred under the mark, white |
| `lockscreen-accent.png`, `lockscreen-accent.svg` | 1620 x 2160 | the same with the accent green |
| `lockscreen-2160x1620.png`, `.svg`; `lockscreen-accent-2160x1620.*` | 2160 x 1620 | the lock screen for the landscape session, black and accent |
| `wallpaper-2160x1620.png`, `.svg` | 2160 x 1620 | desktop background (see Screens) |
| `wallpaper-accent-2160x1620.png`, `.svg` | 2160 x 1620 | the same with the accent green; the e-ink themes' color variants repaint its green in the theme's accent (`rootfs/bin/omarkable-theme`, docs/rootfs.md "Themes") |
| `boot-2160x1620.png`, `.svg` | 2160 x 1620 | boot splash the panel bridge shows while the session starts, its text band left white |
| `styles.json` | | both styles and their files, for the settings code (see above) |
| `bg-<design>-<paper\|color>[-portrait].png` | 2160 x 1620, 1620 x 2160 | the omarkable theme's brand wallpapers (see "Brand wallpapers"); `style2/bg-wordmark-*` for style 2 |
| `style2/*` | as the main files | style 2, every file name above except `styles.json`; its bar wordmark is 122 x 32 and 244 x 64 |
| `../concepts/wordmark-v2/r3c3-pen*` | | the first, blurred r3-c3 build, kept as a record (no longer built) |

The 1x files are for a bar about 40 px tall at the panel's 229 ppi; the @2x files are for an output scaled by 2 (an 80 px bar). Show them at their pixel size (in waybar's image module, `size` 32 or 64) so nothing is resampled.

## Usage rules

- **Minimum size**: mark 24 px, best at multiples of 15 px (30, 45, 60, 90...) where the grid is pixel-exact; wordmark 24 px of ink height, letters plus pen stroke (keeps the letter strokes at 2.5 px and the pen stroke at 2.8 px at its thickest). Below that use the mark alone, or the text `[omarkable]`.
- **Clear space**: around the mark, at least 1 grid cell (one fifteenth of its width) in the bar and 2 cells elsewhere; around the wordmark, at least its x-height on every side (in the bar at least 4 px left and right).
- **Lockup**: mark above the wordmark, centred, the gap about a quarter of the mark's height, as in `lockscreen.svg`. Side by side is fine where height is short (mark height = wordmark ink height, letters plus pen stroke, as in the bar).
- **Color**: black on white, or white on black for dark surfaces. The accent green only on the lock and first-run screens of the color panel, never in the bar (SPEC: color only where it carries meaning).
- **Style 2 letters** only ever at a whole number of pixels per cell on a whole-pixel origin (every export does this); show `style2/wordmark-bar*.png` at its pixel size and never resample it.
- **Do not**: stretch or skew, re-space or retype the letters, outline, shadow or blur, set any letters in another weight or colour, drop, move or redraw the pen underline, add the reMarkable logo, or write "Omarchy" alone as our name.
- **Re-build** after any change: `python3 branding/tools/build.py` (needs `rsvg-convert`; set `RSVG=/path/to/rsvg-convert` if it is not on PATH), then `python3 branding/tools/wallpapers.py` (the brand wallpapers, which take the mark and wordmarks from `build.py`) and `python3 branding/tools/styles_compare.py` to refresh `branding/concepts/styles-compare.png` (and `compare.py`, `preview.py`, `compare_v2.py` for `compare.png`, `final-preview.png`, `wordmark-v2-compare.png`; `compare_v2.py` reads the frozen `concepts/wordmark-v2/` record). `build.py` also writes `styles.json` and fails on a blurred style-2 letter, ink in the boot text band, or colour in a black and white screen. Two runs give byte-identical files.

## How it was chosen

All briefs and raw answers are kept in `branding/concepts/`:

- `round1-svg/`, `round1-images/`: a quick first pass (six SVGs, four raster sketches from Codex's image tool).
- `round2/`: six concepts drawn at high reasoning effort from the strongest sketches (the run stopped at five on a time limit).
- `round3/`: six concepts after the owner allowed the real Omarchy marks: three parallel Astra jobs, two concepts each.
- `judging/`: the judging brief, the sheet Astra judged (`compare-as-judged.png`, plus `zoom.png` with the 32 px renders enlarged) and its answer.
- `compare.png`: every concept (and the final, top row) side by side, large and at 32 px, black on white.
- `wordmark-v2/`, `wordmark-v2-compare.png`: the owner's wordmark feedback (see "Wordmark v2" above), the r3-c3 alternate's first build and the comparison sheet.
- `styles-compare.png`: both styles as shipped (bar, wallpaper, boot splash, lock screens), see "Style 2" above.

## Runner-ups

1. **r3-c2 "Inkframe"**: the Omarchy logo with a fountain-pen nib inside, over "omarKable" (bold "omar", capital K). The cleanest and most legible at 32 px; less playful.
2. **r3-c4 "Grid & Ink"**: Omarchy's own block capitals for "OMAR" followed by a handwritten "kable", and the Omarchy logo with a handwritten k as the mark. The most literal half and half and the most Omarchy; the jump from pixel capitals to script reads abrupt and the script gets thin at bar size.
3. **r2-c1 "Prompt Wink"**: the same face between open square brackets with a folded corner, no Omarchy artwork. The most readable mark at 32 px, and the fallback if the Omarchy project ever asks us to stop using its logo: the face, the dog-ear and the wordmark carry over unchanged.
