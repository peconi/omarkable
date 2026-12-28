# Brief: logo and wordmark concepts for omarkable (round 3: building on the real Omarchy marks)

Each Astra job gets this brief with one line on top naming its two concepts (job A: concepts 1 and 2, job B: 3 and 4, job C: 5 and 6); the three jobs ran in parallel, each with the official Omarchy files and the round-2 SVGs in its folder.

You are a senior brand and type designer. Design logo concepts for an open-source project. Write real SVG files into the current directory; this is a design task, not a code task. You have about 5 minutes: write your two concepts first, render-check them once, fix, then reply.

## The product

omarkable is an Omarchy-style, keyboard-first, TUI-first Linux desktop for the reMarkable Paper Pro (an 11.8 in color e-ink tablet, Gallery 3 panel, 229 ppi; the screen is mostly black on white, and color on that panel is slow and muted). Users type on the Type Folio keyboard, live in terminals and tiling workspaces, and want the calm paper-and-pen feel of the tablet with the hacker feel of Omarchy (the Arch Linux + Hyprland setup by DHH). The name is a blend: omar(chy) + (re)markable = omarkable. Community project, MIT licensed, not affiliated with either.

## The ask

- A nice, cute logo with a pretty font for the name, written so more of "omar(chy)" shows than just the O ("oMarkable", "omarKable", a cK ligature, or similar).
- NEW in this round: the project owner allows using Omarchy's real logo, OMA logo, wordmark and look and feel (until the Omarchy people ask otherwise). The official files are in this folder: `omarchy-logo.svg` (a square frame with nested bracket corners, drawn on a 15 x 15 grid of 80-unit cells, viewBox 1200), `omarchy-wordmark.svg` (blocky capitals O M A R C H Y built from 51 x 50 unit cells, 19 rows tall, 3-cell strokes, half-block corners), `oma-logo.svg` (a circle, a notched square and a diamond in banded greens). Build on them directly: reuse their paths, cells and proportions. Omarchy-leaning is very welcome; ideally the result still reads as half Omarchy, half "markable" (paper, page, pen, ink, handwriting, a folded corner, a stylus).
- Limits that stay: never present it as Omarchy itself (the name is always omarkable), and do NOT use reMarkable's own logo or its wordmark typeface (a custom humanist serif "reMarkable" with a capital M); evoke the paper and pen side another way. Any typeface you model letters on must be OFL or similar (JetBrains Mono, Space Grotesk, Inter, IBM Plex Mono, Space Mono, Fira Code); name it.
- The round-2 concepts are in `round2/` for reference (1: bracket face with a winking ">" eye and a folded paper corner, "omar" bold + "kable" light; 2: [oM] monogram; 3: stacked om/ar with a block cursor; 4: italic cK ligature; 5: return-arrow g). You may combine ideas.

## Where it is used

1. Middle of the top bar: a horizontal wordmark, drawn about 24 to 32 px tall (bar about 40 px).
2. Left end of the top bar: a small square mark (24 to 32 px), right before the workspace numbers 1 2 3 4 5; also the app icon.
3. Lock, login and first-run screens: large mark plus wordmark, centered on white.

## Hard constraints

1. E-ink: must read in pure black on white at 24 to 40 px tall. No gradients, filters, opacity tricks or fine texture; nothing thinner than about 2 px at bar size (in a 100-unit-tall drawing every stroke and gap is at least 8 units; the Omarchy logo's 80-unit cells in a 1200 viewBox are fine). Black #000000 on transparent. An optional accent variant may use one flat color (Omarchy green #9ece6a is a natural pick) plus black; every concept must work in black only.
2. Two lockups per concept: a square mark that works alone and a horizontal wordmark.
3. Files: standalone SVG 1.1 with xmlns, a viewBox, width and height equal to the viewBox size; only <svg>, <g>, <path>, <rect>, <circle>, <polygon>; letters as paths or shapes (no <text>, no fonts, no <style>, no CSS classes, no gradients).

## What to deliver

For each of your two concepts N:

- `r3-cN-mark.svg`: viewBox="0 0 100 100" (or a square viewBox reusing the Omarchy grid, such as 0 0 1200 1200), black only.
- `r3-cN-wordmark.svg`: viewBox height 100 (or the Omarchy wordmark's own cell grid), width as needed, black only.
- Optional `r3-cN-wordmark-accent.svg` and `r3-cN-mark-accent.svg` (one flat accent color plus black).

Render each file once with `/opt/homebrew/bin/rsvg-convert -h 28 FILE -o /tmp/NAME-28.png` and at 200 px, look at the renders, fix what is broken or unreadable at 28 px.

Reply with one entry per concept: `N. Concept name: one-line rationale (which part says Omarchy, which says markable, any typeface it is modeled on and its license)`.
