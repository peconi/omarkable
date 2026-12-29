# fastfetch: About this tablet

Owner: the fastfetch app (`apps/fastfetch/**`, this file). Operator ask: a neofetch-style screen with the omarkable logo and the tablet's full hardware, for screenshots.

![About this tablet](img/fastfetch/about.png)

`fastfetch` in any terminal of the session prints omarkable's About screen, and the launcher has an entry **About this tablet** that opens it in a floating window (any key closes it). Upstream Omarchy uses fastfetch for its own About screen (`omarchy-launch-about`, `/etc/fastfetch/config.jsonc`); omarkable keeps its layout (boxes titled Hardware, Software and Age / Uptime, rows on a tree of box-drawing keys, Nerd Font icons, Omarchy's icon wherever the row is the same) with text labels and the tablet's real hardware.

**Colors.** Like Omarchy's, each box and its keys are in one terminal color (Hardware green, Software blue, Age / Uptime magenta) with the title in bold, the values in ink, the omarkable version in bold, the brand mark black with its green dog-ear and wink, and a row of the terminal's colors 1 to 6 as blocks at the end. The config names only colors of the terminal palette, never a fixed color, so the theme decides them: `omarkable-theme` writes each theme's terminal colors for both variants, muted tones the color panel reproduces (color on) and near-black tones (color off, the paper variant), so with color off the screen is clean black ink with no gray text to dither, and a theme change recolors it. The colors go through fastfetch's own settings (`keyColor`, `outputColor`, `{#1}` in a format), so `fastfetch | cat` and `--pipe` print plain text.

**In color with Apps ticked.** The About window has its own app id, `omarkable-fastfetch`, which the session floats and which is on `omarkable-display`'s list of color apps (`OMK_COLOR_APP_LIST`): with Apps ticked under Color (the default) the window is in color even with the Status bar and the Wallpaper unticked, like Xournal++. `fastfetch` typed in a terminal prints the same colors, but a terminal is not a color app, so it stays a fast black-and-white window (a color pass redraws more slowly, which typing would feel) unless you add `foot` to the color apps or choose All apps. A terminal of your own becomes a color app when started as one: `foot --app-id omarkable-fastfetch`.

Under the boxes it reads "Project by Petar Smilajkov (Peconi) · x.com/peconi", then "Please also check out 1PodcastApp.com & CloudPropeller.com" (the labels of the site's credits): the addresses are plain text you can type, because e-ink cannot click and the same config prints through pipes.

## What gets installed

`apps/fastfetch/install.sh` runs inside the chroot as root during install-light, like every app installer (idempotent, `OMK_DRY_RUN=1` prints the plan).

| Path in the root | What |
|---|---|
| `/etc/xdg/fastfetch/config.jsonc` | the default fastfetch config for every user. fastfetch reads `~/.config/fastfetch/`, `~/fastfetch/`, `/etc/xdg/fastfetch/`, then `/etc/fastfetch/` (`fastfetch --list-config-paths`), so this wins over Omarchy's `/etc/fastfetch/config.jsonc` (package omarchy-settings) and a user's own `~/.config/fastfetch/config.jsonc` wins over both |
| `/usr/local/bin/fastfetch` | wrapper around `/usr/bin/fastfetch` that swaps the text logo for the image (below); `/usr/local/bin` comes first on the session's PATH |
| `/usr/local/bin/omarkable-sysinfo` | the tablet's values, one field per call (`omarkable-sysinfo all` prints every field) |
| `/usr/local/bin/omarkable-about` | the About window: `foot --app-id omarkable-fastfetch` (floats by the session's rule, a color app), 104 x 40 cells; `--render` draws it in the current terminal and redraws on resize, `--print` prints it once |
| `/usr/local/lib/omarkable/fastfetch/` | `mark-accent.svg` (copy of `branding/dist/mark-accent.svg`, the mark with its accent parts; both styles share it), `logo.txt` (the text logo), `omarkable-fastfetch-logo` (renderer), `mark-570-000000-4f6e2f.sixel` and `mark-570-000000-233411.sixel` (the image pre-rendered for the session's foot in the omarkable theme, color and paper), `mark.stamp` |
| `/usr/local/bin/neofetch` | a link to `fastfetch`, while the real neofetch (no longer in Arch's repositories) is not installed in `/usr/bin`; removed again when it is |
| `/usr/local/share/applications/org.omarkable.about.desktop` | launcher entry "About this tablet". Named `org.omarkable.about`, not `omarkable-about`: the touch grid hides desktop ids that start with `omarkable-` (they are Settings actions) |

fastfetch itself comes from `apps/defaults`; the installer adds it with pacman only when it is missing.

## The logo

**Image (sixel).** foot shows sixel images (it lists `4` in its device attributes); it has no kitty graphics protocol. On a plain `fastfetch` run on a terminal, the wrapper asks the terminal five things in one write and reads the answers for at most half a second: its cell size in pixels (`CSI 16 t`, or `CSI 14 t` divided by `stty size`), its foreground color (`OSC 10`), its color 2 (`OSC 4`, the theme's green) and its device attributes (`CSI c`, which every terminal answers, so it ends the reply). When sixel is listed it runs `fastfetch --logo-type raw --logo <image> --logo-width W --logo-height H`, with the mark rendered:

- at the height of the text logo (15 rows) rounded down to a multiple of 30 pixels, so the mark's 15-cell grid lands on whole pixels and the image fills whole sixel bands (6 pixels): foot in the session has 18 x 39 pixel cells (JetBrainsMono Nerd Font 11 at scale 2), so the mark is 570 x 570 pixels, 38 pixels per grid cell, 32 x 15 cells;
- in the terminal's foreground color on a transparent background (`P2=1`), so it is black on the light theme and white on a dark one, with the dog-ear and the wink in the terminal's color 2 (sixel color register 2, drawn over the same band after a `$`); a terminal that does not answer `OSC 4` gets the mark all in ink;
- pure ink and accent: `rsvg-convert` renders the brand's accent mark, a pixel is drawn when the mark covers at least half of it, and it is accent when it is green (no grey edges for the panel to dither).

The images for the session's foot in the omarkable theme are rendered at install time (about 0.8 s each on the tablet); any other size, ink or accent (another theme) goes to `~/.cache/omarkable/fastfetch/mark-<px>-<ink>-<accent>-<stamp>.sixel` on first use. The stamp is the mark's checksum, so a changed mark renders again.

**Text (fallback).** `logo.txt` is the mark at 30 pixels (2 pixels per grid cell, the size of the bar mark's artwork) in Unicode half blocks: one column per pixel and two pixels per row, 30 x 15 cells, made by `omarkable-fastfetch-logo text --size 30` and committed as `apps/fastfetch/logo/mark.txt`. It is a fastfetch logo file: `$2` before the dog-ear and the wink (the config's logo color 2, green), `$1` before the rest (color 1, ink). The config names it, so it is what fastfetch shows everywhere the wrapper does not swap in the image: over ssh from a terminal without sixel, in the Linux console, with `--pipe`, with any logo or config option, with `OMK_FASTFETCH_IMAGE=0`, and when the terminal does not answer.

## Where each value comes from

Read at run time inside the chroot (its `/proc` and `/sys` are fresh instances of the stock kernel's). Values below were read by hand on the tablet over ssh on 2026-12-24 and match the About screen.

| Row | Source | On the tablet |
|---|---|---|
| Tablet | `/proc/device-tree/model` `reMarkable Ferrari` mapped to the product name; any other model is printed as it is | reMarkable Paper Pro |
| SoC | `/sys/devices/soc0/soc_id` (`i.MX8MM` = NXP i.MX 8M Mini), core count and `CPU part` 0xd03 (Cortex-A53) from `/proc/cpuinfo`, clock from `cpufreq/cpuinfo_max_freq` | NXP i.MX 8M Mini, 4x Cortex-A53 @ 1.80 GHz |
| GPU | the SoC's GPU, Vivante GC600 (GC NanoUltra); "not used" unless `/dev/galcore` or an etnaviv DRM device exists | Vivante GC600, not used (software rendering) |
| Display | table keyed on the model | 11.8" Gallery 3 color e-ink, 2160x1620, 229 ppi |
| Front light | `/sys/class/backlight/rm_frontlight` actual / max, rounded down like the top bar | 84% (1734 of 2047) |
| RAM | fastfetch's memory module (`/proc/meminfo`) | used / 1.92 GiB |
| Root | fastfetch's disk module on `/`: the filesystem the omarkable root lives on (light mode: the tablet's encrypted /home, shared with the stock notebooks) | 14.07 GiB / 46.32 GiB, ext4 |
| Storage | the eMMC: `/sys/block/mmcblk0/size` x 512, name from `device/name` | 58.32 GiB eMMC (TY2964) |
| Battery | `max1726x_battery` capacity and status, plus `max77963-charger` online and status | 100%, charging; or full, on USB power; or on battery |
| Pen | `elants-marker-battery` (then any `*marker-battery`): capacity and status when `present` is 1 | Marker not connected |
| Keyboard | `rM_Keyboard` in `/proc/bus/input/devices` | reMarkable Type Folio |
| Wi-Fi | the wireless interface's SDIO id (`0471:0205` = NXP IW612, as in Linux's `sdio_ids.h`) and `operstate`; the network name is never shown | NXP IW612, Wi-Fi 6, connected |
| OS | `/usr/local/share/omarkable/VERSION` as the build number (`omarkable 1.0.612`; the file holds `vTRAIN.N-SHA7` from `tools/version.sh`, written by the installer and the dev loop; docs/install.md "Versions"; else `(version unknown)`) on the base system's name from `/usr/lib/os-release`, in bold | omarkable 1.0.612 on Arch Linux ARM |
| Build | the same file's whole line, `v1.0.612-3eae645` (`-dirty` for a build of a modified tree): the details line under OS | `v1.0.612-3eae645` |
| Mode | light when the mount at `/` is a bind of a subdirectory (`/proc/self/mountinfo` root field), else full (full mode's `state/installed` is a copy of light mode's and still says light, so the slot's `/usr/lib/omarkable/full/boot-ok` decides first) | light, beside the stock reMarkable OS; in full mode: full, on the spare system slot |
| Host, WM, Packages, Shell, Terminal, Font, Uptime | fastfetch's own modules | omarkable, Sway 1.12, pacman count, bash, foot 1.29.0 |
| Kernel | `uname -r`; the vendor build suffix is shortened | Linux 6.12.49 (reMarkable's stock kernel) |
| Theme | the Omarchy theme link `~/.local/state/omarchy/current/theme` and `omarkable-brand style` | omarkable e-ink, Omarchy lettering |
| Installed | modification date of `/usr/local/share/omarkable` (replaced on every install) | 2026-12-24 (today) |

Rows that print nothing are hidden by fastfetch, so another board shows its own model and no Paper Pro rows.

**Not detectable at run time** (table values, keyed on the device-tree model or SoC id):

- the panel's size, resolution, density and type: the panel sits behind reMarkable's e-ink engine, and the only DRM mode (`LVDS-1`, 405x1084) is the controller's timing, not the panel;
- the GPU's name: the stock device tree has no GPU node at all, so nothing names it; the i.MX 8M Mini's 3D GPU is the GC NanoUltra, which etnaviv reports as GC600;
- Wi-Fi 6: from the chip id (IW612 is an 802.11ax part), not from the link;

## Tests

- `apps/fastfetch/tests/test-fastfetch.sh` (Mac, Linux, inside the chroot): the accent mark copy equals `branding/dist` (both styles), `mark.txt` and `config.jsonc` equal their generators' output, the dog-ear and wink are logo color 2, the config uses palette color names only (and no escape sequences), the boxes keep their colors, About's app id is floated by the session and listed as a color app, install.sh pre-renders the omarkable theme's color 2, every `omarkable-sysinfo` field against a fake Paper Pro sysfs/procfs (and an unknown board), the wrapper's pass-through cases and its color 2 question, and a sixel's header, color registers, band count and terminator.
- `apps/fastfetch/tests/shot.sh OUT.png [SECONDS] [-- CMD]` (tablet, stock side, root): its own headless sway (pixman) inside the chroot as the session user with its own `XDG_RUNTIME_DIR`, the session's look, wallpaper and top bar, runs `omarkable-about`, takes a grim screenshot, stops what it started. It never touches xochitl, the panel bridge or a running session. The screenshot above is its output, downscaled.

Regenerate after changes: `python3 apps/fastfetch/tools/make-config.py` (rows and colors of the config), `apps/fastfetch/bin/omarkable-fastfetch-logo text --size 30 > apps/fastfetch/logo/mark.txt` (needs `rsvg-convert`), and copy `branding/dist/mark-accent.svg` to `apps/fastfetch/logo/mark-accent.svg` when the mark changes.
