# Themes

omarkable comes with eight themes made for the e-ink panel: its own (the default) and seven of Omarchy's, adapted. Each comes in two variants, and the tablet picks the variant for you:

- **Paper**, while color is off: black on white, the crispest look in every refresh mode.
- **Color**, while color is on (Settings > Color, or the palette's panel in the bar): the same black text on white, plus the theme's accent color, colored terminal text and a colored wallpaper, wherever the Color ticks put color.

The themes: omarkable, Catppuccin Latte, Kanagawa, Gruvbox, Nord, Rose Pine Dawn, Everforest and Tokyo Night. Each has its own accent color, and Omarchy's themes keep Omarchy's own backgrounds (the Great Wave for Kanagawa, the old paintings of Gruvbox, and so on), made into a color and a paper version for this screen.

## Change the theme

1. Tap the omarkable mark at the left of the bar (or press Super+Alt+Space).
2. Choose **Appearance**, then **Theme**.
3. Tap a theme. The screen refreshes once (it flashes) and the new theme is on: the wallpaper, the terminal colors, the menus, the app grid and the lock screen all change together. The current theme has a check mark.

From a terminal: `omarkable-theme set kanagawa` (or `omarkable-theme list` for the names).

## Backgrounds

Each of Omarchy's themes shows the backgrounds Omarchy ships for it, in Omarchy's order, the theme's own picture first, then the omarkable mark in the theme's color (named "omarkable"). Catppuccin also shows the pictures of Omarchy's dark Catppuccin (Mocha), the creature in the circle among them. The omarkable theme has its own wallpapers, "omarkable 1" to "omarkable 6". Upstream's pictures go by their file name ("Liftoff", "Totoro").

1. Press Super+Ctrl+W (or Omarchy menu > Style > Background). Expected: one refresh, the next background.
2. From a terminal: `omarkable-theme background list` shows them with their state, `omarkable-theme background set NAME` picks one, `omarkable-theme backgrounds credits` says where each comes from.

The tablet makes them itself from the Omarchy package it has installed: the color version with stronger colors and contrast for the color screen, the paper version in four grays with a fine print grain. It makes all of them ahead of time, in the background on idle processor time only, after the install, after every update and after Omarchy's picture package changes, so a theme switch shows its picture within seconds. On a Paper Pro all of the seven themes' pictures took about five minutes and about 75 MB of storage, and a switch then shows its picture in about 5 seconds. Until a picture is made, a switch to its theme shows the theme's plain paper and the picture the moment it is ready. Full mode downloads the pictures once (Wi-Fi), since its system leaves the package's picture files out to save space; light mode reads them from the package. Your own pictures in `~/.config/omarchy/backgrounds/<theme folder>/` come first, as in Omarchy, but are shown as they are.

## What the color variant shows

With color on, the theme's accent marks:

- the shown workspace in the bar (a colored line under its number instead of the dot);
- the current row of the Omarchy menu (a colored line under it);
- the logo on the lock screen (the folded corner, the winking eye and the pen stroke);
- the chosen buttons in the app grid's Settings.

How much of the screen shows color depends on the Color ticks (Settings > Display & power): **Status bar** colors the bar (and the Omarchy menu while it is open), **Wallpaper** the wallpaper wherever no window covers it, **Apps** the color apps' windows. The theme's color variant is on while the Status bar or the Wallpaper is ticked (or All apps is chosen), its paper variant otherwise. The lock screen shows its accent while the Status bar or the Wallpaper is ticked.

## Good to know

- The paper variants look alike on purpose: on e-ink, a tinted page or gray text turns into dots while the screen updates, so every theme keeps a white page and black text. The themes differ in their wallpaper and, with color on, in their colors.
- There are no dark themes: dark pages show much more ghosting on e-ink.
- Each theme takes 3 to 500 KB on the tablet.
- Omarchy's own themes stay installed; `omarchy theme set NAME` can still pick one, but they are made for backlit screens and are not in the menu.
- In progress: themes were checked on the panel in full mode; light mode uses the same files, but its panel check is not recorded yet.
