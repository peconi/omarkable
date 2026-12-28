# LocalSend on omarkable

Owner: apps/localsend. Files: `apps/localsend/install.sh`, `apps/localsend/bin/omarkable-localsend`, `apps/localsend/autostart.conf`, `apps/localsend/tests/test-watch.sh`. Facts checked on 2026-12-24.

## Summary

omarkable sends and receives files with phones and laptops that run the official LocalSend app (protocol v2, HTTPS on TCP 53317, multicast discovery on 224.0.0.167), for example a phone tethering the tablet on the go.
It uses the official LocalSend CLI 1.19.1, a terminal program the LocalSend project ships in its own GitHub releases, built from the same Rust protocol core the LocalSend app uses.
The receiver runs all session long in a detached tmux session and costs about 25 MB of RAM. A request appears in the bar ("LS? Phone 2 files 1.5 MB") and waits for Y (accept), N (decline) or P (accept and pair); nothing from an unpaired sender is ever saved without that answer. Files land in `~/Downloads`.
Sending is `omarkable-localsend send --to <device> <files>`, or the TUI: open the LocalSend window, press D for the device list, then 1-9 to pick files in its file picker.
Tested on the tablet: a round trip with a Mac running the same CLI, over Wi-Fi and over USB, and a send from the tablet to the official LocalSend app 1.19.2 on macOS, sha256 equal every time.

## What was picked and why

The packages doc listed LocalSend as "skip" because the only option then considered was the Flutter app. The operator overruled that: sending files to and from the device is key. Candidates, read on 2026-12-24:

| Option | What it is | aarch64 | Receive | Discovery, HTTPS | Activity | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| Official LocalSend CLI 1.19.1 (`localsend/localsend`, `cli/`) | ratatui TUI plus headless `send --to`, Rust, Apache-2.0 | release assets `LocalSend-CLI-1.19.1-linux-arm-64.tar.gz` (glibc, 4.7 MB download, 12.7 MB binary) and `-musl`; AUR `localsend-cli-bin` packages the same file | interactive Y/N/P, pairing (paired senders proven by their client certificate are auto-accepted) | multicast IPv4 and IPv6, known-address probes, subnet scan fallback; TLS with a persistent self-signed identity | 106k-star project, release 2026-12-12 | picked |
| Official LocalSend app 1.19.1 (Flutter) | the GUI phones and laptops run | `LocalSend-1.19.1-linux-arm-64.tar.gz` (32 MB) and `.deb`; AUR `localsend-bin` | GUI dialog, PIN option | full | same | fallback only: GTK 3 plus OpenGL, which on this GPU-less device means Mesa llvmpipe; 150 to 300 MB RAM while open (ESTIMATE: Flutter desktop app with a 13.3 MiB-per-buffer full-screen window and software GL); its animated UI suits e-ink badly |
| omasend-tui (`huacnlee/omasend`) | Omarchy-native client with a TUI, Rust, MIT, on the LocalSend core | linux aarch64 release | asks before accepting, no PIN | multicast plus subnet probe, HTTPS only | 72 stars, first release 2026-09 | good, but a young one-person fork of what the official CLI already does |
| localgo (`bethropolis/localgo`) | Go CLI and daemon, MIT | linux arm64 release, AUR `localgo-bin` | `serve` with `ctl approve/reject`, PIN | multicast, HTTPS, TOFU | 22 stars | most daemon features, smallest community |
| lsq (`AlexDevFlow/lsq`) | Rust CLI, Apache-2.0 | linux aarch64 release | asks by default, PIN | multicast, HTTPS | 23 stars, one release (2026-07) | solid, but early |
| localsend-go (`meowrain`) | Go CLI, MIT | linux arm64 release | yes | yes | 155 stars | older protocol work; the official CLI supersedes it |
| localsend-cli (`0w0mewo`) | Go CLI | yes | yes, PIN | yes | 54 stars | its README now says it is deprecated because "the official CLI is now available" |

Sources: GitHub API (stars, pushes, release assets and their sha256 digests), each project's README, the AUR RPC, and the CLI's code at tag v1.19.1 (`cli/src`). VERIFIED unless marked.

Why the official CLI: it is maintained by the LocalSend authors with the app, it speaks the protocol through the app's own core (so a protocol change reaches it in the same release), it is a TUI (an append-only event log, a device list and a file picker; no animation, which suits e-ink), it ships a prebuilt aarch64 binary with a published checksum, and it receives with an explicit accept by default.

What it lacks, and what omarkable adds:
- No daemon mode: receiving needs its interactive terminal. `omarkable-localsend start` runs it in a detached tmux session on its own socket (`tmux -L omarkable-localsend`) and restarts it if it crashes.
- No notifications: a small watcher reads the receiver's terminal output (tmux `pipe-pane`), keeps a one-line state in `$XDG_RUNTIME_DIR/omarkable-localsend/state`, and signals waybar (RTMIN+10) only when the state changes; the bar never polls the CLI.
- No PIN: the CLI neither asks for one nor sends one (a receiver that requires a PIN answers 401, which the CLI reports as "PIN required (not supported by the CLI)"). Phones keep their PIN setting off for the tablet, or the user sends to a phone with PIN turned off.

## Install

`apps/localsend/install.sh` runs inside the chroot as root and is safe to run again (a rerun prints nothing but its last line):

1. `tmux` from the Arch Linux ARM repos (`pacman -S --needed`; with a stale database it falls back to a full `-Syu`, never a partial upgrade).
2. The CLI: downloads `LocalSend-CLI-1.19.1-linux-arm-64.tar.gz` from the LocalSend release (or takes `OMK_LOCALSEND_TARBALL=/path`), checks the tarball sha256 `2f472d5da0fe2cf941503506e687d5e6dcd02bd315265506e925ac5a86a2ba65` and the binary sha256 `879cf101e941c25dd5f20fb546135a114ab1339401fb277733a431f2f1e636fc`, installs `/usr/local/lib/omarkable/localsend/1.19.1/localsend-cli`, links `/usr/local/bin/localsend-cli`, removes older versions. A wrong checksum stops the install before anything is written (tested with a corrupted tarball). No binary is ever kept in the repo.
3. `/usr/local/bin/omarkable-localsend` and `/etc/omarkable/autostart.d/50-localsend.conf` (`exec omarkable-localsend start`), rootfs's autostart hook. `OMK_LOCALSEND_AUTOSTART=0` leaves the receiver off.
4. `~/Downloads` for the session user.

The glibc build is used because the chroot always has a current glibc; the static musl build (`-musl`, sha256 `5f491756789930a2609ee57001dfc71947af565d8afdbb5582c05e62049257fb`) would also run on the stock OS outside the chroot if that is ever wanted.

Updating: change `LS_VER` and the two checksums (the tarball's from the release's asset digest, the binary's from `sha256sum` after extracting), run `tests/test-watch.sh`, then do a round trip; the watcher matches the CLI's log lines, so read the CLI's changelog for changed messages.

Note for other app installers: the chroot's base set has no `cmp` (diffutils); compare with `sha256sum`.

## Receive

- On first start the helper writes `~/.config/localsend-cli/config.toml` once (alias `omarkable`, destination `~/Downloads`); the user may edit it and it is never overwritten. The CLI keeps its identity (certificate and key, mode 0600) and paired devices in the same folder.
- A request from an unpaired sender shows the sender and its files in the LocalSend window and in the bar, and waits. Answer in the window (Y, N, P) or with `omarkable-localsend accept` / `decline` from a key binding. P pairs: from then on that sender's certificate is auto-accepted, and only a sender that proves that certificate over TLS counts as paired. A text message is shown in the window without saving a file.
- Received files never overwrite an existing file (the CLI picks a unique name) and an upload that does not complete is removed.
- Bar states (`omarkable-localsend status`): `LS` (receiving is on), `LS? <sender> <n> files <size>` (waiting for an answer), `LS <- <sender>` (receiving), `LS +<n> <sender>` (received, shown for 10 minutes or until the window is opened), `LS msg <sender>`, `LS off`.
- The window: `omarkable-localsend open` opens foot (app id `omarkable-localsend`) attached to the receiver, or focuses it when it is open.

## Send

- `omarkable-localsend send --to <alias or IP> <file or folder>...` sends without a window and exits with the result; `--text "..."` sends a message. Without `--to` it asks for the device in the terminal (or opens a window when started from a key binding).
- In the LocalSend window: D lists paired and discovered devices, 1-9 sends to that device and opens the CLI's file picker.
- A send runs beside the receiver on TCP 53318 (the receiver holds 53317) with the same identity, so pairings hold both ways.

## Ports and network

- TCP 53317: the receiver's HTTPS server (LocalSend's default; phones expect it).
- TCP 53318: the server of a running send (peers answer its announcement there).
- UDP 53317: multicast announcements on 224.0.0.167 and ff12::fd3a:e420.
- Discovery tries multicast, then known addresses of paired devices, then a scan of the local subnets, so a phone hotspot that drops multicast still works; `--to <IP>` always works.
- The stock reMarkable OS has no packet filter (`iptables` and `nft` are absent), so nothing needs opening on the tablet. The chroot shares the stock OS's network, so the receiver answers on Wi-Fi and on the USB link (10.11.99.1).
- The CLI's "share via link" (W then S) and "receive via link" (W then R) modes serve plain HTTP to browsers; while one is on, pairing auto-accept is off. They are off by default.

## RAM and disk

Measured on the tablet (PSS from `/proc/<pid>/smaps_rollup`, receiver idle): `localsend-cli` 18.2 MB, its tmux server 3.1 MB, the restart loop 1.5 MB, the bar watcher 1.8 MB; about 25 MB in all. Disk: 12.7 MB for the CLI, 1.7 MB for tmux and libutempter.

## Security

- Receive needs an explicit accept by default; nothing is auto-accepted from a stranger. Auto-accept exists only for a device the user paired with P, identified by its TLS client certificate.
- Transfers use TLS with each device's self-signed certificate, the LocalSend model: the first contact is trust on first use, so on an untrusted network check the sender name before pressing Y.
- The receiver runs as the session user, never as root, and writes only to `~/Downloads`.
- No PIN support in the CLI (see above). A receive PIN would need the app or a CLI release that adds it.

## Tested (2026-12-24, tablet on OS 3.29.1.0, chroot Arch Linux ARM)

- Wi-Fi, Mac mini (official CLI 1.19.1, macOS arm64) to tablet: `localsend-cli --port 53319 send --to omarkable mini-to-tablet.bin`; tablet bar `LS? mini-cli-test 1 file 300.0 KB`; `omarkable-localsend accept`; sha256 `6d59b32cdb68c487d3065f91be0568b83ae3c4c488de33d72112a202473b8013` on both sides.
- Wi-Fi, tablet to Mac mini (CLI receiver answered Y): `omarkable-localsend send --to mini-cli-test tablet-to-mini.bin`; sha256 `b71aa2b9ddab3540b8b0a87a0ea612d0310804a44ab24a6345bb500a2d06eced` on both sides.
- USB link, laptop CLI to tablet and back: sha256 `eec5d0ab...34a9` and `e599eec5...04a3` equal.
- Tablet to the official LocalSend app 1.19.2 on macOS (accepted in the app): sha256 `0d6d9154...60fa` equal. The app listed the tablet as "omarkable, HTTPS, CLI" in its nearby devices. The app-to-tablet direction was not run to the end (GUI tests on that machine were stopped); the CLI-to-tablet legs use the same core and protocol.
- Decline: `omarkable-localsend decline` made the sender report "Declined" and nothing was written.
- The receiver restarted 5 s after its CLI was killed; `stop` left no process behind; a corrupted tarball stopped the installer with nothing installed; `tests/test-watch.sh` passes on bash 3.2 and 5 and goes red when the prompt pattern is broken.
