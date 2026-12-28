# Brief: logo and wordmark concepts for omarkable (round 2)

You are a senior brand and type designer. Design logo concepts for an open-source project. Write real SVG files into the current directory; this is a design task, not a code task. Take your time and draw carefully: this is the round that gets judged.

## What came before

A first quick pass gave four raster sketches, attached as images 1 to 4 (from your image tool), and six rough SVGs. The sketches had the strongest ideas: (1) an [oM] monogram in square brackets over an "oMarkable" wordmark; (2) a stacked "om / ar" monogram in brackets over "omarKable" with a block cursor; (3) a cK ligature in brackets over "omar cKable"; (4) a bracket face with a dot eye, a ">" prompt eye winking, a small smile and a folded paper corner on the right bracket, over "omarkable" with "omar" bold and "kable" light. The rough SVGs were too crude (uneven letters, odd "e" and "k" shapes, strokes ending in sharp or blobby ends). Build on the best ideas from the sketches, add your own, and draw them properly.

## The product

omarkable is an Omarchy-style, keyboard-first, TUI-first Linux desktop for the reMarkable Paper Pro (an 11.8 in color e-ink tablet, Gallery 3 panel, 229 ppi; the screen is mostly black on white, and color on that panel is slow and muted). Users type on the Type Folio keyboard, live in terminals and tiling workspaces, and want the calm, paper-like look of the tablet with the hacker feel of Omarchy (the Arch Linux + Hyprland setup by DHH).

The name is a blend: omar(chy) + (re)markable = omarkable. The project is MIT licensed, not affiliated with either, and will be public.

## The ask (from the project owner, summarized)

- A nice, cute logo with a pretty font for the name.
- Write the name so that more of "omar(chy)" shows than just the O. Examples he gave: "oMarkable" (echoes reMarkable's capital M), "omarKable", or a design where c and K merge (a cK ligature, nodding to the "ch" of omarchy meeting the "k" of markable), or similar ideas of your own.
- An Omarchy-style square [ ] logo idea is welcome (square brackets, terminal, monospace, keyboard, minimal).
- If in doubt it should look more like Omarchy than like reMarkable; ideally half and half.

## Where it is used

1. Middle of the top bar: a horizontal wordmark, the way reMarkable shows its title in the middle of its status bar. The bar is about 40 px tall, so the wordmark is drawn about 24 to 32 px tall.
2. Left end of the top bar: a small square mark (24 to 32 px), right before the workspace numbers 1 2 3 4 5. It also serves as the app icon.
3. Lock screen, login and first-run screens: large mark plus wordmark, centered on white.

## Constraints (hard)

1. Legal. Do not copy Omarchy's logo or wordmark, or reMarkable's logo or wordmark typeface. For reference so you can avoid them: Omarchy's logo is a pixel-art square frame with nested bracket-like corners inside it, and its wordmark is blocky pixel-cell capitals (O M A R C H Y) derived from a FIGlet font; reMarkable's wordmark is "reMarkable" in a custom humanist serif with a capital M. Evoke Omarchy (terminal, square brackets, monospace, minimal, keyboard) without reproducing its marks; no pixel-block lettering, no nested square frame. If a concept is based on a typeface, it must be OFL or similarly free (for example JetBrains Mono, Space Grotesk, Inter, IBM Plex Mono, Space Mono, Fira Code) and you must name it. All letters in the SVG must be drawn as paths or shapes: no <text>, no font references, no embedded fonts or images.
2. E-ink. Must read in pure black on white at 24 to 40 px tall. No gradients, no filters, no opacity tricks, no fine texture, no hairlines: at bar size nothing thinner than about 2 px, which means in a 100-unit-tall wordmark every stroke and every gap is at least 8 units. Black #000000 on a transparent background. An optional single accent color is allowed (one flat color, used sparingly, for example on the cursor or the K), but every concept must work fully in black only.
3. Two lockups per concept: a square mark that works alone (bar left, app icon) and a horizontal wordmark (bar center, lock screen). The mark can be a crop or monogram of the wordmark.

## What to deliver

Give 6 distinct concepts (different ideas, not six weights of one idea). For each concept N (1 to 6):

- Write `cN-mark.svg`: viewBox="0 0 100 100", the square mark, black only.
- Write `cN-wordmark.svg`: viewBox height 100, width as needed (around 300 to 520), the horizontal wordmark, black only, letters as paths.
- Optionally `cN-wordmark-accent.svg` if the concept has an accent variant (one flat color plus black).
- Every file: a standalone SVG 1.1 document with xmlns, a viewBox, width and height attributes equal to the viewBox size, only <svg>, <g>, <path>, <rect>, <circle>, <polygon> elements, fill or stroke in #000000 (strokes are fine if stroke-width is at least 8 units at 100 units tall; prefer filled shapes). No <text>, no <style>, no CSS classes, no transforms you cannot avoid.
- Draw the letters carefully: consistent stroke weight, even spacing, round bowls truly round, letters sitting on one baseline. Legibility at 28 px tall matters more than detail.

Check every file: render it with `/opt/homebrew/bin/rsvg-convert -h 28 FILE -o /tmp/NAME-28.png` and `-h 200` (wordmarks) or `-w 32` and `-w 200` (marks), look at the renders with your image viewer, and fix anything uneven, cramped, unreadable at 28 px, or off the baseline before you answer.

Then reply with a short markdown list, one entry per concept:

`N. Concept name: one-line rationale (which part says Omarchy, which says reMarkable, the typeface it is modeled on if any, and its OFL license)`

and finally one line saying which concept you would pick and why.
