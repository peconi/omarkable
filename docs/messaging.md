# Signal, WhatsApp and Discord

Owner: comms. Files: `apps/signal/` (gurk and its window), `apps/whatsapp/` (the WhatsApp tile), `apps/discord/` (discordo, opt-in). User guide: [guide/apps.md](guide/apps.md), "Signal and WhatsApp" and "Discord (opt-in)".

Both link to the user's account as a secondary device, the way Signal Desktop and WhatsApp Web do. Linking needs the phone to scan a QR code, so it is the user's step; omarkable's part ends at a clear QR screen.

## Signal: gurk

| Question | Answer | How it was checked |
| --- | --- | --- |
| Why gurk | A maintained Signal client for the terminal (Rust, on whisperfish's presage and Signal's own libsignal), linked as a secondary device, with official aarch64 Linux releases; draws without a GPU, as foot does | GitHub releases and repository, 2026-12-25 |
| Version | 0.11.0 (released 2026-11-27), `gurk-aarch64-unknown-linux-gnu.tar.gz`, tarball and binary pinned by sha256 in `apps/signal/install.sh`; needs glibc 2.39 (Arch Linux ARM has newer) | release asset digests, `readelf` on the binary |
| License | AGPL-3.0. omarkable downloads the official binary at install time and runs it as a separate program; nothing of gurk is in this repository | `LICENSE` in the gurk repository |
| Disk | 44.9 MB (one binary, not stripped) | the release tarball |
| Not chosen | signal-cli (Java: a JVM costs hundreds of MB on a 2 GB tablet), scli (a front end to signal-cli), Signal Desktop (Electron, no official Linux aarch64 build) | project pages |

The window (`omarkable-signal`):

- Linked (gurk's message store `~/.local/share/gurk/gurk.sqlite` exists): a foot window, app id `org.omarkable.signal`, JetBrainsMono Nerd Font at 15 pt, which foot draws at 20 px, the size of the bar's status text.
- Not linked: the same, full screen and white on black. gurk prints its QR code for dark terminals (light squares as solid blocks, `qrcode` crate `Dense1x2` with the colors swapped, `src/signal/mod.rs`), so on omarkable's black-on-white terminal the code would come out inverted; in the inverted window it shows as the usual dark code on a white field. Before the code, gurk asks for a display name (local only) and a passphrase (it encrypts gurk's SQLite databases; gurk can keep it in its config file or ask at each start).
- Nothing is registered with Signal until the phone scans the code; Ctrl+C cancels and leaves only gurk's local files (`~/.config/gurk`, `~/.local/share/gurk`), which a new start reuses.

## WhatsApp: WhatsApp Web in Brave

Upstream Omarchy ships WhatsApp as a web app (`/usr/share/omarchy/applications/WhatsApp.desktop`: `omarchy-launch-webapp https://web.whatsapp.com/`, icon `whatsapp` in hicolor). `apps/whatsapp/install.sh` installs exactly that entry as `/usr/local/share/applications/WhatsApp.desktop`, read from the omarchy package at install time, and adds Brave's window class, keywords and omarkable's marker. `omarchy-launch-webapp` opens the default Chromium-based browser (Brave on omarkable) with `--app=URL`: a window without tabs or address bar, with its own app id.

## Discord: discordo (opt-in)

**Third-party Discord clients are against Discord's Terms of Service.** Discord can limit or ban an account it sees using one (it acts on "self-bot" style use, and has flagged unofficial clients before). Many people use discordo without trouble, but omarkable cannot make it safe: Discord is an app the user chooses to install, never part of the default install, and its first start shows this warning again before the login screen.

| Question | Answer | How it was checked |
| --- | --- | --- |
| Why discordo | The most used maintained Discord client for the terminal: about 5,900 stars, GPL-3.0, Go, pushed 2026-11-17; login by QR code (scanned with the Discord phone app), email and password, or a pasted token; themeable styles; a single static binary, about 23 MB of RAM at the login screen | GitHub repository and API, 2026-12-26; the tablet |
| Not chosen | endcord, now Donacord (Python, more features, but source-available rather than open source, and its Linux binaries are x86_64 builds); oxicord (archived); cordless and 6cord (archived since 2021) | repositories and their READMEs, 2026-12-26 |
| Version | upstream commit `976d758` (2026-11-17), pinned as `DISCORDO_COMMIT` in `apps/discord/install.sh`; `discordo -version` prints `v0.0.0-dev`, because upstream sets no version in source builds | `git log`, the tablet |
| Binary | discordo publishes no release binaries (only CI artifacts that expire after 90 days), so `apps/discord/build.sh` builds the pinned commit on a Linux computer: Go 1.27.5 (sha256-pinned), `CGO_ENABLED=0 GOOS=linux GOARCH=arm64`, tag `no_voice` (no sound output on the Paper Pro, and voice needs cgo audio), `-trimpath -buildvcs=false -ldflags '-s -w -buildid='`. Two builds in fresh folders gave the same bytes, sha256 `b050bedb...bf9a8` (21.2 MB, static), pinned as `DISCORDO_BIN_SHA256`. `build.sh --check` compares a rebuild with the pin | the build host, 2026-12-26 |
| Download | the installer fetches `discordo-linux-arm64` from omarkable's release `discordo-2026.11.17-976d758` and checks the sha256; `OMK_DISCORDO_BIN=/path` takes a local build instead (checked the same way). The asset is attached to that release when the public repository is published; until then a build from `build.sh` is the way in | `apps/discord/install.sh` |
| License | GPL-3.0. omarkable builds upstream's unmodified source and runs it as a separate program; nothing of discordo is in this repository, and the release names the source commit | `LICENSE` in the discordo repository |

Install and remove (inside the root, as root; nothing happens without `OMK_APPS_DISCORD=1`, and the installers' loop only keeps an already installed copy current):

```sh
sudo OMK_APPS_DISCORD=1 bash /usr/local/share/omarkable/apps/discord/install.sh
sudo bash /usr/local/share/omarkable/apps/discord/install.sh --remove
```

The window (`omarkable-discord`, the grid tile "Discord" with the Nerd Font's Discord mark):

- foot with app id `org.omarkable.discord`, JetBrainsMono Nerd Font at 15 pt (20 px, the bar's status text), no bell (`bell.system=no`, `bell.urgent=no`). discordo itself plays no sounds; a mention raises a desktop notification, which is silent on omarkable (`notifications.enabled` in the config turns those off too).
- The first start shows the terms notice; Enter goes on (remembered in `~/.local/state/omarkable/discord-notice-accepted`), q closes. The text folds to the window, so it reads in a half-width tile.
- `apps/discord/config.toml` (installed as `/usr/local/share/omarkable/discord/config.toml`, passed with `-config-path` unless `~/.config/discordo/config.toml` exists, which then wins): every theme style black on white with no color and no dim (gray) text, focus and state shown by bold, reverse and underline; no avatars, attachment or autocomplete image previews; typing indicators not received (a redraw every few seconds while someone types); chroma's `bw` style for code blocks. Checked against discordo's own config loader at the pinned commit: no unknown key, 42 styles, none dim or colored.
- discordo keeps the login token in the Secret Service (gnome-keyring), never in a file. Two traps found on the tablet, both fixed: the session user never got upstream's default keyring (`install/user/default-keyring.sh`), so gnome-keyring waited on a password prompt for a new keyring and answered no call (`omarkable-shell-profile` now runs upstream's script once, like btop's theme link, and restarts a daemon that started without it); and sway's session bus is a private `dbus-daemon` that only queues Secret Service calls, while gnome-keyring runs on the user bus. discordo waits for the keyring without a time limit, so the helper picks the bus whose keyring answers within 4 s (the user bus first) and otherwise says so instead of showing a blank window.

Logging in (the user's step; not done in testing): open the Discord tile, read the notice and press Enter, press Ctrl+L to move to the QR tab, then on the phone open the Discord app > Settings > Scan QR Code and scan the code. The phone asks to confirm the login. Email and password (Password tab) or a pasted token (Token tab) work too.

## Measured on the tablet (2026-12-25 and 2026-12-26, full mode)

| What | Result |
| --- | --- |
| gurk install | `apps/signal/install.sh` with the pinned tarball: binary checked, `gurk --version` prints `gurk 0.11.0`; 45 MB on the root slot |
| Signal first start | the tile's command opened the full-screen white-on-black window with the steps, then gurk's display name and passphrase prompts; after them gurk printed "Linking new device with device name: gurk@omarkable" and the QR code: dark modules on a white field with its quiet zone, about 1,180 x 1,300 panel pixels (13 x 14 cm), fully on screen. Screenshots `p5-signal-link-start.png`, `p5-signal-qr.png` (private research folder) |
| gurk memory at the QR screen | 32 MB resident (`VmRSS` and `VmHWM` 32,012 kB); a linked gurk with chats was not measured (that needs the link) |
| Cancel | Ctrl+C ended gurk and closed the window; gurk left its QR code PNG in a `/tmp/.tmp*` folder, which `omarkable-signal` now removes after a cancel. The test's name, passphrase and gurk folders were deleted, so nothing half-linked stays (the phone never scanned the code) |
| WhatsApp first start | the tile (`gtk-launch WhatsApp`) opened WhatsApp Web's "Scan to log in" page with its QR code in an app window without tabs or address bar, app id `brave-web.whatsapp.com__-Default` (so upstream's `chrome-...` class is replaced). Screenshot `p5-whatsapp-qr.png` |
| WhatsApp memory | 75 s after the start, at the QR page: MemAvailable 1,224 MB before, 846 MB after, so 378 MB for Brave with WhatsApp Web (12 processes, Pss sum 588 MB including shared pages); back to 1,227 MB after closing the window, and Brave exited with it |
| WhatsApp disk | that one Brave start wrote 151 MB into Brave's profile and cache: components Brave fetches on its first runs (49 MB of component installers, the certificate revocation list, an on-device suggestion model, ad-block lists) plus 20 MB of WhatsApp Web's service worker. On the 4 GiB system slot that took free space from 211 MB to 59 MB; deleting Brave's component installer cache and `~/.cache/BraveSoftware` (both rebuilt when needed) brought it back to 118 MB |
| Discord install (2026-12-26) | `apps/discord/install.sh` without `OMK_APPS_DISCORD=1`: the opt-in message, nothing installed; with it and the build host's binary: sha256 checked, tile, helper and config installed; a rerun copies nothing. 21 MB in `/usr/local/lib/omarkable/discordo` |
| Discord first start | on workspace 9, the tile's command opened the terms notice in a half-width window; with the notice accepted for the test (marker removed afterwards) discordo showed its login screen black on white, and Ctrl+L the QR tab: dark modules on a white quiet zone, about 700 x 780 panel pixels in the half-width window. Not logged in. Screenshots `omk-discord-notice.png`, `omk-discord-login.png`, `omk-discord-qr.png` (private research folder) |
| Discord memory | discordo 23.4 MB resident at the login screen, 26.7 MB at the QR tab; MemAvailable fell by 23 MB and 33 MB with its foot window; a logged-in discordo with servers was not measured (that needs the login) |
| App grid | after the installers the grid shows Signal (a locked message bubble) and WhatsApp (its glyph from the Nerd Font) once the resident grid restarts; the installers now end the resident grid so the session starts it again with the new tiles. Screenshot `p5-comms-grid-tiles.png` |

Verdict: Signal in gurk is cheap (32 MB at the link screen, 45 MB on disk) and fine as a default. WhatsApp costs what a browser costs (about 380 MB of RAM while open, and Brave's first-run disk use), so it stays a tile that is opened when needed and closed after; on full mode's slot, disk is the tighter limit until the data image exists.

## Sources

- gurk-rs: https://github.com/boxdot/gurk-rs (release v0.11.0, `src/signal/mod.rs`, `src/onboarding.rs`).
- discordo: https://github.com/ayn2op/discordo (commit `976d758`, `docs/config.md`, `internal/ui/root/token.go`, `internal/config/theme.go`).
- Upstream Omarchy at the pinned release: `install/user/default-keyring.sh`, `applications/WhatsApp.desktop`, `bin/omarchy-webapp-install`, `bin/omarchy-launch-webapp`.
