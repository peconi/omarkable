# App audit on the panel (2026-12-25)

Every app reachable from the app grid and the Omarchy menu, opened on the panel in full mode at Interface size Medium (sway output scale 1.75; 1 mm = 9 panel pixels), alone and tiled two and three across, and judged by eye on the screenshot (grim in the session): a light page, body text at least about 2.5 mm, touch targets about 6 mm where the app is touch-driven, nothing cut off when tiled. Fixes are configuration only: no app's code is patched.

Screenshots: one before and one after per app, taken with grim in the session, are kept outside this repository: they show the owner's session.

## Status

Checked on the panel in two QA passes, full mode at Medium, landscape, the omarkable theme (paper): pass 1 on 2026-12-25 (v1.0.392-9763913; every app alone, tiled two and three across, the bar's dropdowns, the first-run tour) and pass 2 on 2026-12-26 (v1.0.395-31af147 and this branch: the fixes of pass 1, the portrait bar, wallpapers, btop tiled, zathura, Settings). Alone, Tiled 2 and Tiled 3 say PASS when the screenshot shows a light page, readable text and nothing cut off or overlapping, FIXED when a pass found a fault that a later build fixed (checked again on the panel), n/a where the window floats or fills the screen. Screenshot names are files in the project's private research folder (`p12-qa-*` pass 1, `p13-qa2-*` pass 2), not in this repository: they show the owner's session.

| App (how it opens) | Alone | Tiled 2 | Tiled 3 | Notes | Screenshots |
| --- | --- | --- | --- | --- | --- |
| Terminal (foot; grid, Super+Return) | PASS | PASS | PASS | black on white, 11 pt | terminal, tiled2-terminal-btop, tiled3-terminal-yazi-btop |
| Files: Folio (grid tile, Super+Shift+F) | PASS | PASS | PASS | Omarchy's file manager, proportional text, light | files-folio, folio-after, tiled2-folio-papers, tiled3-folio-papers-terminal |
| Files: yazi (fallback, in a terminal) | PASS | not run | PASS | hovered row solid black | files-yazi, tiled3-terminal-yazi-btop |
| btop (grid tile, Super+Shift+T) | PASS | FIXED | FIXED | below 80 x 24 cells btop showed only its "too small" screen, whose labels are bright white (two numbers on a white pane: 69 x 43 at half width, 45 x 43 at a third); the btop shim now picks the boxes that fit (cpu + proc at half, proc at a third) and changes them on resize; its titles are the theme's black | btop, tiled2-terminal-btop, p13: btop-half-before, btop-third-before, btop-alone, btop-half, btop-third, btop-back-half |
| Neovim (grid, Super+Shift+N) | PASS | not run | PASS | | neovim, tiled3-neovim-mail-zathura |
| Mail (aerc) | PASS | not run | PASS | the account wizard, readable | mail, tiled3-neovim-mail-zathura |
| About (fastfetch) | PASS | not run | PASS | the tablet's hardware and the mark | about, tiled3-koreader-terminal-about |
| Key bindings (Super+K) | FIXED | n/a | n/a | descriptions were cut at the column edge; the columns now fit the text (31af147) | keybindings |
| Tablet tour (Settings > General > Tour, the first run's end) | FIXED | n/a | n/a | five pages readable; the last page now names Settings, General, Help, Tour (31af147) | tour-01 to tour-14 |
| Settings (omarkable-grid; gear, Super+Ctrl+Escape) | PASS | n/a | n/a | Display & power shows Auto-sleep 30 min selected (his setting), Network tab with Wi-Fi, Wake on LAN and Printers | net-tab, net-tab-list, net-wol-on, net-wol-off, printers, after-printers, p13: settings-display |
| Bar and its dropdowns (clock, weather, LocalSend, refresh, color, Wi-Fi, light, battery, pen) | PASS | n/a | n/a | every panel inside the screen; portrait at Medium: the empty workspace numbers step out so the numbers no longer meet LocalSend's arrow (smallest gap between items 44 px); portrait at Large the clock steps out (by design) | bar-clock, bar-weather, bar-localsend, bar-refresh, bar-color, bar-wifi, bar-light, bar-battery, bar-pen, bar-after, p13: portrait-medium, portrait-large |
| Wallpapers (Style > Background, Super+Ctrl+W) | PASS | n/a | n/a | omarkable paper (7), Catppuccin Latte color (3), Gruvbox color (6): every background drawn, no black blocks, next, previous and Super+Ctrl+W cycle | p13: walls-sheet |
| Speed Test > Network (Omarchy menu > Trigger) | PASS | n/a | n/a | light window, download and upload | speedtest-net |
| Speed Test > Disk | FIXED | n/a | n/a | showed "Write" twice; now read and write in the order measured (31af147) | speedtest-disk |
| Install / Remove package (floating terminal) | PASS | n/a | n/a | fzf list and package details readable | pkg-install, pkg-remove |
| Hostname, Time zone | PASS | n/a | n/a | | hostname, timezone |
| LocalSend (CLI receiver) | PASS | n/a | n/a | floating; the black shapes around it are the wallpaper's mark | localsend |
| Update (omarkable-update tui) | PASS | n/a | n/a | installed version, channel, the menu | update-tui |
| tldr (in a terminal) | PASS | n/a | n/a | Omarchy's tldr client | tldr, tldr-hold |
| Papers (PDF, xdg-open) | FIXED | PASS | PASS | PDF text was unevenly spaced (no Helvetica or Arial metrics); ttf-liberation (Omarchy's sans and serif) fixed it | pdf-xdg-open, papers, papers-after, tiled2-folio-papers |
| Zathura | FIXED | not run | PASS | near-black page surround in pass 1; /etc/zathurarc black on white (31af147): the surround is white (99 % white pixels) | zathura, tiled3-neovim-mail-zathura, p13: zathura-alone |
| Omawrite (Qt Quick) | PASS | PASS | not run | | omawrite, tiled2-omawrite-xournalpp |
| Xournal++ (GTK 3) | PASS | PASS | not run | 13 pt interface font | xournalpp, tiled2-omawrite-xournalpp |
| KOReader | PASS | not run | PASS | at a third the page keeps its width and the column shows its left part (KOReader's own page fit) | koreader, tiled3-koreader-terminal-about |
| Brave | PASS | PASS | not run | small interface text (Chromium's own scale) | brave, tiled2-brave-terminal |
| reMarkable sync, Signal (gurk), WhatsApp | not opened | not opened | not opened | they show the owner's library and messages; left to a session with sample accounts | |

## What changed, and why

- **Speed test** (operator: "speed test for network is dark"): upstream's Speed Test panels draw white dials and text on a 78 % black scrim, fixed in `shell/Ui/SpeedTestOverlay.qml`; no theme or setting reaches it. The menu rows now run `omarkable-speedtest network|disk`, which runs the same helpers (`omarchy-network-speedtest down`, then `up`; `omarchy-disk-speedtest`) in a floating foot window (app_id `org.omarchy.speedtest`, 16 pt, black on white): the value updates at most once a second (each rewrite is a small panel update), the last value stays in bold, R runs again, any key or a tap closes it (mouse reporting is on while it waits).
- **btop** (operator: "all dark and almost unreadable"): the session user was created before Omarchy was installed, so it never got upstream's `btop.conf` nor the `current.theme` link, and btop used its built-in Default theme, which fills the window black. `omarkable-shell-profile` now installs app defaults from `rootfs/config/user/<app>/` into `~/.config/<app>/` (managed: replaced on updates until the user edits the file) and makes the link, so btop takes the current e-ink theme's btop.theme (generated by upstream's `omarchy-theme-set` from the theme's colors) and follows theme switches. The theme check on the tablet (`~/.local/state/omarchy/current/theme/btop.theme` present for the `-ink` themes) is still to do; without it btop's fallback would draw light gray text on the white page. btop rewrites its whole `btop.conf` whenever it quits (its own header and comments, every setting it knows), because the first line does not name the running btop's version; the profile's checksum then called every quit an edit and stopped updating the file. It now compares settings for `btop.conf`: an edit is a setting other than the copy installed last, or other than btop's own default (`btop --default-config`) for a setting that copy does not name (VERIFIED on the tablet 2026-12-26, btop 1.4.8: after a quit the profile left btop's rewrite alone, and a newer shipped file replaced it; `device/tests/test-omarchy-profile.sh`).
- **Files** (operator: "when we open files it's very tiny"): Omarchy's own file manager is Folio (Qt Quick, follows the theme); the grid and Super+Shift+F take it first once it is installed (package list below). yazi stays the fallback and in the terminal, now black on white.
- **GTK**: 13 pt interface font (menus, dialogs, the file chooser).
- **Menu**: Style > Background and Super+Ctrl+W step to the theme's next wallpaper (`omarkable-theme background next`; upstream's switcher key).
- **btop tiled** (QA pass 2): btop needs 80 x 24 cells for its four boxes; a half-width window has 69 x 43 at Medium and a third 45 x 43, and below its minimum btop draws only "Terminal size too small" with bright white labels. `rootfs/shims/btop` (first on the session's PATH) starts the real btop with the largest set that fits (the user's own boxes, else cpu + proc, else proc) from a copy of the user's btop.conf in the runtime directory (its themes linked, the user's file untouched) and starts it again when the window changes size class. It hands btop the terminal itself: a stdin named /dev/tty makes btop take the Linux console's 16-color TTY theme.
- **Themes from a tool's shell** (QA pass 2): `omarkable-theme` exports `OMARCHY_PATH`; run from a shell without the session's environment, omarchy-theme-set's templates failed and the current theme lost btop.theme, foot.ini and shell.toml.
- **Pass 1 fixes** (31af147): Key bindings' columns fit the text, the disk speed test's order, the tour's way back, ttf-liberation for PDFs, zathura black on white, the portrait bar's workspace numbers.


## Omarchy's choices against ours (upstream 4.6.3)

The operator's rule: use Omarchy's own tools, and its alternatives only where Omarchy offers them. Upstream's lists are `install/omarchy-base.packages` and `default/omarchy/omarchy-menu.jsonc` at the pin (VERIFIED, read from the submodule). Quattro (4.x) retired the Wi-Fi, Bluetooth and audio TUIs (impala, bluetui, wiremix) for Omarchy Shell's own panels over NetworkManager, BlueZ and PipeWire (`bin/omarchy-upgrade-to-quattro` removes them), so at the pin there is no Omarchy TUI for those three.

| Job | Omarchy 4.6.3 | omarkable now | Verdict |
| --- | --- | --- | --- |
| Terminal | foot (in the base list; the default terminal) | foot | same |
| Activity monitor | btop (Super+Shift+T, `org.omarchy.btop`) | btop | same; light config (this audit) |
| Speed test | Omarchy Shell's Speed Test panels over `omarchy-network-speedtest` and `omarchy-disk-speedtest` | the same helpers in a light window (`omarkable-speedtest`) | same tools, light window (this audit) |
| About | `omarchy-launch-about` (fastfetch) | `omarkable-about` (fastfetch with the tablet's hardware) | same tool |
| File manager | Folio (`omarchy-launch-files`, Super+Shift+F) | Folio (yazi as the fallback) | same |
| Editor | Plain by default; Neovim offered under Setup > Defaults > Editor | Neovim with LazyVim | an Omarchy alternative; keep |
| Browser | Chromium by default; Brave offered | Brave | an Omarchy alternative; keep |
| Wi-Fi | Omarchy Shell's network panel (NetworkManager) | Settings > Network (iwd in full mode, the stock NetworkManager in light mode) | keep: full mode has no NetworkManager |
| Bluetooth | Omarchy Shell's Bluetooth panel (`omarchy-bluetooth`, BlueZ) | `omarkable-bt` in Settings | keep for now; try upstream's panel in full mode once BlueZ runs there |
| Audio | Omarchy Shell's audio panel (PipeWire) | none (no sound hardware) | hidden |
| Document reader | Papers (GNOME, GTK 4) | Papers, KOReader (e-ink reader); zathura where installed | same, plus the device's reader |
| Markdown and notes | Omawrite; Obsidian | Omawrite; zk | Omawrite same; Obsidian too heavy (Electron); zk is not Omarchy's |
| Mail | none (HEY as a web app) | aerc | not Omarchy's; the operator's call |
| File transfer | LocalSend (Flutter app) | the LocalSend CLI | same protocol, a fraction of the memory |
| Signal | Signal desktop (`omarchy-launch-signal`) | gurk (TUI) | Signal desktop has no aarch64 Linux build that fits; keep |
| WhatsApp | a web app | a web app window in Brave | same pattern |
| tldr pages | tldr | tldr | same |
| Image viewer, calculator | omaview, omacalc | none | optional |

## Package swaps for the apps lane

Written as a list because `apps/defaults/**` and `full/keep.txt` belong to the apps lane right now:

1. Add `folio` (the `[omarchy]` repository, 6 MB installed; depends on qt6-base, qt6-declarative, qt6-imageformats, qt6-multimedia, qt6-svg, qt6-wayland, libarchive) to the defaults, as the Files app. Check the closure with `python3 packages/verify-aarch64.py --sizes` first: qt6-multimedia may pull a media backend the slot does not have room for; if so, Folio goes with the large apps on the data partition.
2. Then yazi becomes optional (it stays useful in a terminal; 32 MB).
3. zathura (381 MB alone, 227 MB marginal) is not Omarchy's: drop it (KOReader opens PDF and EPUB) or replace it with Omarchy's `papers` after a size check.
4. tealdeer back to Omarchy's `tldr`, or keep tealdeer on purpose (faster start on the A53); the operator's call.
5. Nothing to add for Wi-Fi, Bluetooth or audio: Omarchy 4.6.3 has no TUI for them (its shell panels need NetworkManager, BlueZ and PipeWire); Settings keeps omarkable's pages.

