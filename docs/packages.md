# Packages: what omarkable installs and why

Owner: packages. Files: `apps/defaults/install.sh` (the installer), `apps/defaults/default.txt` and `apps/defaults/omarchy-repo.txt` (the lists it installs; `packages/default.txt` and `packages/omarchy-repo.txt` are links to them, because the payload ships only `apps/`), `packages/optional.txt`, `packages/aur.txt`, `packages/vendor.md`, `packages/verify-aarch64.py`, `apps/defaults/tests/measure-apps.sh`. Facts checked and measured on 2026-12-24; the default browser, Omarchy Shell and LocalSend rows brought up to date on 2026-12-25.

## Summary

The default set is a terminal laptop under upstream's Omarchy Shell (the session's GUI): foot and tmux on sway workspaces, Omarchy's everyday CLI tools, neovim with Omarchy's LazyVim, lazygit, Claude Code and Codex, aerc for mail, zk for notes, zathura for EPUB and PDF, Omawrite for writing, Brave for sign-ins (the default browser since 2026-12-24; Firefox optional with `OMK_APPS_FIREFOX=1`), the 1Password CLI, Tailscale, and LocalSend (apps/localsend, in the default install). KOReader and Xournal++ come with the pen apps (apps/pen, docs/pen.md).
It is installed on the tablet by `apps/defaults/install.sh` (runs inside the chroot as root, idempotent, `OMK_DRY_RUN=1` prints the plan): `default.txt` from Arch Linux ARM, and Omarchy itself with Omarchy Shell (`omarchy`, `omarchy-settings`, `quickshell`), Omawrite, `omarchy-nvim`, Claude Code, Codex, the 1Password CLI and Brave (`brave-bin`) from upstream Omarchy's `[omarchy]` aarch64 repository, which the operator approved on 2026-12-24. Firefox (`OMK_APPS_FIREFOX=1`) and the 1Password desktop app (`OMK_APPS_1PASSWORD_DESKTOP=1`) are optional; `OMK_APPS_BRAVE=1` is still accepted and changes nothing.
Measured on the tablet (2026-12-24, while Firefox was still the default browser): the default set added 196 packages and 2.6 GiB of installed files to the chroot (4.9 GB in total with the session base) and took about 6 minutes on Wi-Fi plus 3 minutes to prewarm LazyVim. A fresh light install with Brave and Omarchy Shell came to 5,176 MB (round trip, 2026-12-25, docs/install.md "Verified"). RAM while open (PSS): Firefox about 500 MiB with one page, Brave about 400 MiB, Omawrite and zathura 85 to 100 MiB, Claude Code and Codex about 110 to 120 MiB at their login screens, the TUIs 10 to 45 MiB.
Two findings change plans: Omarchy 4 "Quattro" replaced Typora with Omawrite and retired impala, bluetui and wiremix; and the stock Paper Pro kernel config enables neither TUN nor WireGuard, so on the stock kernel only Tailscale in userspace mode works as a VPN.

## How each fact was checked

- VERIFIED (repo): the name, version, architecture and installed size come from the aarch64 sync databases at `http://mirror.archlinuxarm.org/aarch64/{core,extra,alarm}/` and `https://pkgs.omarchy.org/stable/aarch64/omarchy.db`, downloaded and parsed on 2026-12-24. `packages/verify-aarch64.py` repeats this and fails on any name that is not there (proven red with a fake name, an x86_64-only AUR package and a name missing from `[omarchy]`).
- VERIFIED (AUR): the package's PKGBUILD was read and its `arch=()` lists `aarch64` or `any` (`https://aur.archlinux.org/packages/NAME`); the checker repeats this.
- VERIFIED (vendor): the download URL answered HTTP 200 with the stated size, or the vendor's API listed the asset, on 2026-12-24.
- VERIFIED (code): read in the upstream source at the stated commit.
- SOURCE CLAIM: a vendor or project page says so, linked; not tested by us.
- ESTIMATE: our number with its method; to be replaced by measurements in Phase 1 (see "Measuring on the tablet").
- Disk numbers are installed sizes (`%ISIZE%`) of the dependency closure on top of the session base `base` + `sway` (1,035 MB, 198 packages), computed by `verify-aarch64.py --sizes`. "With deps" means what installing that one package adds on top of the base (or on top of `default.txt` for optional apps).

## Where packages come from

1. Arch Linux ARM `[core]`, `[extra]` and `[alarm]` (aarch64), from the live ALARM mirrors the chroot already uses: everything in `default.txt` and `optional.txt`. `install.sh` runs one `pacman -Syu --needed` transaction (no partial upgrades).
2. Upstream Omarchy's `[omarchy]` repository (`omarchy-repo.txt`, approved 2026-12-24): `omarchy-keyring`, `omarchy`, `omarchy-settings`, `quickshell`, `omawrite`, `omarchy-nvim`, `claude-code`, `openai-codex`, `1password-cli`, `brave-bin` by default; `1password`, `herdr`, `folio`, `plain` optional. `install.sh` fetches Omarchy's packaging key `40DFB630FF42BCFFB047046CF0134EE680CAC571` from Omarchy's Web Key Directory (as upstream's `bin/omarchy-update-keyring` does; keys.openpgp.org as fallback), signs it locally, appends `[omarchy]` to `/etc/pacman.conf` (backup `pacman.conf.omk-before-omarchy`), and installs those names as `omarchy/NAME`.
3. Vendor downloads (`vendor.md`): LocalSend CLI (apps/localsend); the Claude Code, 1Password and Brave recipes there are now fallbacks for when `[omarchy]` is unavailable. We never redistribute these binaries.
4. AUR (`aur.txt`): fallbacks and extras only; nothing in the default set needs makepkg any more.

### Why `[omarchy]` comes after Arch Linux ARM, on the live mirrors (judged 2026-12-24)

- Upstream lists `[omarchy]` first and pairs it with its own ALARM snapshot (`https://arm-stable-mirror.omarchy.org/$arch/$repo`, newest build in it 2026-12-02). Compared on 2026-12-24: the live ALARM mirrors are newer for 3,060 packages and older for none; switching the chroot to the snapshot would downgrade 66 installed packages (glib2, dbus, libinput, foot, curl among them) under the running session, so no switch.
- With the live mirrors, `[omarchy]` first would pin names it also carries to its older builds (for example `wlroots0.20` 0.20.2 against ALARM's 0.20.3, which sway needs), so `install.sh` appends it last: ALARM's builds win for shared names, and only `omarchy-repo.txt`'s names come from Omarchy. Those are self-contained (Claude Code, Codex, `op`, Brave, 1Password bundle their runtimes), plain Lua (`omarchy-nvim`), or Qt 6 public API (`omawrite`, built against Qt 6.12.1, the version both mirrors carry).
- Skew found anyway, inside ALARM itself: `libmupdf` 1.28.7-2 is linked against `cmark-gfm` 0.29.0.gfm.13 while `[extra]` ships gfm.14 (the soname carries the full version), so zathura's PDF and EPUB plugin failed to load (`libcmark-gfm.so.0.29.0.gfm.13: cannot open shared object file`). The snapshot has the matching pair. `install.sh` bridges it for zathura alone (links in `/usr/local/lib/omarkable-compat`, which the zathura wrapper puts on `LD_LIBRARY_PATH`; Arch builds with full RELRO, so a plugin that loads has all its symbols) and removes the bridge once libmupdf links again. VERIFIED: PDF and EPUB render (screenshots in the measurement run).
- The switch, if ever needed (for example for upstream's Hyprland stack), is explicit and reversible: back up `/etc/pacman.conf` and `/etc/pacman.d/mirrorlist`, set `Server = https://arm-stable-mirror.omarchy.org/$arch/$repo`, move `[omarchy]` above `[core]`, run `pacman -Syyuu` (downgrades to the snapshot); to undo, restore both files and run `pacman -Syyu`. Not run on the tablet.

## Upstream Omarchy's set, decided for this device

Upstream is `omacom/omarchy` (the old `basecamp/omarchy` URL redirects there), default branch `quattro`, read at commit b501ba6 (2026-12-24): `install/omarchy-base.packages` (185 packages) plus `install/omarchy-aarch64.packages`. VERIFIED (code). Upstream's `omarchy-x86_64-only.packages` is empty, meaning every base package has an aarch64 build in the repositories upstream configures (`[omarchy]` plus its ALARM snapshot); for us the question is which of them suit a 2 GB e-ink tablet. Four base names (`nvim`, `omarchy-splashd`, `omarchy-tiny-launcher`, `omarchy-tiny-status`) are not in the stable aarch64 database yet, presumably only on upstream's rc or edge channel (VERIFIED absence in stable).

| Upstream package | aarch64 source | omarkable | Why |
| --- | --- | --- | --- |
| foot | extra | default | Omarchy's default terminal (VERIFIED, `manual/25-terminal.md`); draws with pixman on the CPU, the right terminal without a GPU |
| tmux | extra | default | several shells per window, cheap |
| fzf, ripgrep, fd, eza, zoxide, bat, jq, less, man-db | extra/core | default | small, static output, Omarchy's daily set |
| starship | extra | default | Omarchy's prompt; static text |
| gum | extra | default | prompts for our own TUI scripts and the first-run wizard |
| fastfetch | extra | default | prints once |
| btop | extra | default, on demand | animated and color-heavy, so it ships an e-ink config (5 s updates, block graphs, gray theme) and never autostarts; it answers "what is eating my 2 GB" |
| lazygit | extra | default | the git TUI |
| nvim + omarchy-nvim (LazyVim) | extra `neovim`; `omarchy-nvim` only in `[omarchy]` | default (neovim + LazyVim, animations off) | Omarchy offers it under Setup > Defaults > Editor; Quattro's default editor on new installs is Plain, a Qt Quick window (VERIFIED, `manual/25-terminal.md`); TUI-first means neovim here; LazyVim's snacks animations and smooth scroll must be off for e-ink |
| tldr | extra | default (was swapped for tealdeer until 2026-12-25) | Omarchy's own client (Python, 3.4.4-1; nothing new beyond Python, which the default set has); tealdeer started faster on an A53, but the rule is Omarchy's tools |
| folio | `[omarchy]` | default (2026-12-25) | Omarchy's file manager (Qt Quick), the Files app (Super+Shift+F); 5 MiB itself, 156 MiB of new dependencies (ffmpeg 45, v4l-utils 13, mbedtls3 12, qt6-multimedia 8, codecs), shared libraries in the slot; yazi stays in the terminal |
| git, openssh, unzip, wl-clipboard, xdg-terminal-exec | extra/core | default (xdg-utils instead of xdg-terminal-exec until rootfs picks the launcher) | basics |
| omawrite | `[omarchy]` only | default (`omarchy/omawrite`) | the Typora replacement the operator asked for |
| obsidian | `[omarchy]` | skip | Electron, 323 MB on disk, 300 MB or more RAM, GPU-first; zk plus neovim or Omawrite covers notes |
| google-chrome | `[omarchy]` (aarch64 build exists) | skip | proprietary, the heaviest browser here; Brave is the one browser |
| impala, bluetui, wiremix | extra | default since 2026-12-27 (apps/nettui) | upstream Quattro retired all three for NetworkManager and its own panels (VERIFIED, `bin/omarchy-upgrade-to-quattro` lists the groups "impala iwd", "blueberry bluetui", "wiremix pavucontrol" for removal); the owner wants the TUIs back (a terminal UI wherever one exists, AGENTS.md first principle 6): impala 0.9.0 (4.6 MiB) on full mode's iwd, bluetui 0.8.3 (2.9 MiB) on its BlueZ and wiremix 0.11.0 (3.3 MiB) on its PipeWire, opened from Omarchy menu > Setup, Settings and Super+Ctrl+Shift+W, B and M as Omarchy 3 did; sound goes only to Bluetooth headphones, through upstream's audio panel (apps/audio) |
| networkmanager | extra | in every root as a dependency of upstream's `omarchy` package; enabled in full mode by apps/barpanels only with `OMK_BARPANELS_NM=1` (off by default, docs/rootfs.md) | in light mode the stock OS owns Wi-Fi; in full mode NetworkManager drives iwd as its Wi-Fi backend, so upstream's Wi-Fi panel and Settings > Network work (docs/rootfs.md, "Full mode's panel services") |
| upower | extra | full mode, apps/barpanels (1.1 MB installed) | upstream's battery panel reads the battery through UPower; omarkable's power profiles answer on power-profiles-daemon's D-Bus interface (`omarkable-powerprofiles`), so power-profiles-daemon itself is not installed |
| tailscale (Install > Service) | extra | default | Omarchy's VPN of choice |
| folio, plain, omacalc, signed, hype | `[omarchy]` | optional via `[omarchy]` (folio, plain); skip the rest | Qt Quick apps; yazi covers files |
| omaview | `[omarchy]` 0.1.2 | default since 2026-12-27 (apps/media) | Omarchy's picture viewer and media player (it replaced imv and mpv upstream); upstream's mimeapps.list opens pictures and videos in it. 1.1 MiB: its Qt 6 and FFmpeg dependencies are Folio's. HEIC (iPhone photos) needs `kimageformats` 6.33 (4.4 MiB) and `libheif` 1.23 (3.5 MiB, with openh264 and libde265 6.7 MiB), which omaview's README names and upstream's base set lacks |
| herdr, pi-coding-agent, playwright-cli | `[omarchy]` | optional via `[omarchy]` (herdr) | agent tools; try before defaulting |
| localsend | `[omarchy]` (Flutter GUI) | default via apps/localsend (official LocalSend CLI 1.19.1, TUI, about 25 MB RAM measured) | the Flutter GUI is skipped; the CLI receives and sends with the same protocol (docs/localsend.md) |
| libreoffice-fresh, docker, podman | extra | skip | RAM and disk |
| omarchy, omarchy-settings, quickshell (Omarchy Shell) | `[omarchy]` | default | the session's GUI: upstream's Omarchy Shell on Qt Quick's software renderer, with omarkable's tablet profile (docs/rootfs.md, "Omarchy Shell"); verified on the panel in full mode |
| hyprland and its helpers, omarchy-tiny-launcher and -status, plymouth, kmscon | extra/`[omarchy]` | skip (never started) | Hyprland needs GLES 3.0; the session is sway on pixman. Hyprland, uwsm and greetd come in as dependencies of `omarchy` and stay unused |
| cliamp | `[omarchy]` 3.1.0 | default since 2026-12-27 (apps/media) | upstream's music TUI (base set, Super+Shift+Alt+M); plays to PipeWire, so to Bluetooth headphones in full mode; songs open in it. 36.1 MiB, plus yt-dlp and its Python modules (36.3 MiB): +72.4 MiB; yt-dlp also pulls in Node.js (73.4 MiB). In full mode cliamp's and Node.js's binaries live on the data partition (docs/storage.md section 11): 108 MiB off the slot. Picked over cmus (2 MiB, not Omarchy's), ncmpcpp with mpd (28 MiB, a daemon) and termusic (178 MiB with GStreamer and mpv) because upstream ships it |
| flowtunes, fantasi, omarchy-local-ai, superwhisper-bin | `[omarchy]` | skip | no speaker (sound only through Bluetooth headphones, full mode); local models do not fit in 2 GB |
| fcitx5 and its addons, cups, gpu-screen-recorder, ffmpeg, yt-dlp | extra | skip | not this device's job |
| zram-generator | extra | full mode (added to the slot by `full/install-full.sh prepare`) | swap on zram; the stock kernel has `CONFIG_ZRAM=m` with the zstd backend (VERIFIED, ferrari_defconfig); light mode uses the stock OS's zram |

Omarchy's web apps (`omarchy-webapp-install`, Chrome `--app` windows) are skipped: each web app is a browser instance, 300 MB or more on this RAM. Omarchy's TUI launchers (`omarchy-launch-or-focus-tui`, floating terminals) are a session concern for rootfs; every TUI in the default set runs in foot, so rootfs can bind them to keys the same way.

## Decisions by area

### Terminals and workspaces

- Default: `foot` run as one `foot --server` with `footclient` windows, `tmux` inside, sway workspaces from rootfs. All VERIFIED (repo, `[extra]`).
- Why foot: it renders glyphs with pixman on the CPU and needs no GL at all, it is Omarchy's default terminal, and server mode shares one process and one glyph cache across windows. Ghostty (`[omarchy]` only) and Alacritty/kitty want OpenGL.
- Pixel cost: every full-screen 2160x1620 XRGB buffer is 2160 x 1620 x 4 = 13,996,800 bytes (13.3 MiB). A Wayland client keeps two or three such buffers, so a full-screen window costs 27 to 40 MiB in buffers before its own memory. Tiled terminals split the screen, so three tiled terminals cost about one screen's worth, not three. This is why "a few terminals" is cheap and a stack of full-screen GUI windows is not.
- Disk: foot 1.6 MB, tmux 1.8 MB with deps.

### AI coding agents

- Default: Claude Code 2.1.358 from `[omarchy]` (`omarchy/claude-code`, Anthropic's native `linux-arm64` binary packaged for pacman; `claude --version` ran on the tablet). MEASURED: 116 to 125 MiB PSS at the login screen. SOURCE CLAIM for longer use: about 180 MB at a fresh prompt, 320 MB after resuming a session, 660 MB after a multi-hour session (SOURCE CLAIM, Linux `ps` numbers for 2.1.285, https://github.com/anthropics/claude-code/issues/98420). Plan for one Claude session at a time and restart long ones.
- Supporting defaults: `git`, `github-cli` (43 MB), `ripgrep`, `fd`, `jq`, `base-devel`.
- Default: Codex 0.180.0 from `[omarchy]` (`omarchy/openai-codex`; `codex --version` ran on the tablet; 491 MiB on disk because the package bundles a voice host with GStreamer). MEASURED: 105 to 107 MiB PSS at the login screen.
- Optional: OpenCode (`opencode` 2.1.4, `[extra]`, 218 MB), Gemini CLI (`gemini-cli`, `[extra]`, 168 MB with nodejs), Pi and herdr through `[omarchy]`. Omarchy's own agent docs list `claude`, `codex` and `opencode` as its agents (VERIFIED, `manual/32-ai.md`).
- Local models (Omarchy's `omarchy-local-ai`): skip; 2 GB shared with the display path cannot hold a useful model.

### Markdown editor: Omawrite, DHH's Typora replacement

- What it is: Omawrite (`github.com/omacom/omawrite`, MIT, 293 stars, created 2026-06-21, last push 2026-12-17) is "a dead-simple Markdown writing app built with Qt Quick and C++". Omarchy 4 "Quattro" made it the default writing tool and dropped Typora: it is in `install/omarchy-base.packages` at b501ba6 and Typora is not (VERIFIED, code); the Quattro PR says "Add Omawrite ... as the default writing tool replacing Typora" (SOURCE CLAIM, https://github.com/omacom/omarchy/pull/6231). Its README says to install it from the Omarchy package repository.
- aarch64: `[omarchy]` has `omawrite` 0.7.9 built for aarch64 (VERIFIED, repo); the AUR `omawrite` is x86_64-only and stuck at 0.5.0 on a qmake build upstream replaced with CMake (VERIFIED, PKGBUILD read); the source builds with Qt 6 packages that all exist in ALARM `[extra]`.
- No GPU: no shader or graphical-effect QML in `src/` (VERIFIED, grep at f4e8f01), so Qt Quick's software backend should draw it. Ship with `QT_QUICK_BACKEND=software` and check that its dialogs do not animate. UNTESTED on the panel.
- Cost: 1.3 MB app, +263 MB with the Qt 6 Quick runtime (+126 MB more for `cmake` if built on the tablet; remove after the build). RAM: 60 to 100 MB while open (ESTIMATE: Qt Quick app with a QML engine and one 13.3 MiB window buffer set).
- Default because it was asked for by name. The TUI way to write Markdown, neovim, is also in the default set; both open the same files.

### eBook reader

- Default: `papers`, GNOME Papers, Omarchy's own document viewer (in upstream's `omarchy-base.packages`, VERIFIED at the pin; `[extra]` 51.1-1 for aarch64): PDF, DjVu, TIFF and comics through poppler. The operator's rule is to ship Omarchy's tools, not other Linux alternatives, so it replaced zathura on 2026-12-25 (the app audit, docs/app-audit.md). A GTK 4 app: the wrapper `apps/defaults/bin/papers` sets `GSK_RENDERER=cairo` for the CPU renderer. Cost, from the aarch64 repository databases of 2026-12-25 (dependency closures, VERIFIED): Papers itself 18 MiB; 121 MiB beyond the rest of the new default set (GTK 4 57 MiB, gst-plugins-bad-libs 17 MiB, gtksourceview5, libadwaita, djvulibre); dropping zathura and its MuPDF plugin frees 173 MiB (libmupdf, tesseract and its data, gtk4 shared now with Papers). Not yet run on the panel: libadwaita's animations on e-ink are UNKNOWN. RAM: UNKNOWN.
- zathura (keyboard-first, vim keys) was the default until then; roots that have it keep it and its wrapper (`pacman -Rns zathura zathura-pdf-mupdf` removes it).
- Also installed: KOReader, by the pen apps (apps/pen, docs/pen.md, from KOReader's own linux-arm64 release; the AUR `koreader-bin` and its aarch64 `.deb` are the other routes, VERIFIED). It is built for e-ink (no animations, refresh-aware UI, the best EPUB typography here), but on our desktop it is an SDL window that cannot drive our refresh modes itself, and its desktop keyboard support is thinner than zathura's. The `.deb` is a 29 MB download. RAM: 60 to 120 MB (ESTIMATE).
- Aside: KOReader also publishes `koreader-remarkable-aarch64` builds for the stock reMarkable OS (VERIFIED, release assets); that route runs inside xochitl, not in omarkable.
- Skip: Foliate (WebKitGTK, animated page turns), sioyek and TUI EPUB readers such as epy or bk (not packaged for aarch64 in ALARM or the AUR).

### Notes

- Default: `zk` 0.15.7 (VERIFIED, `[extra]`, 13 MB): plain Markdown notes in `~/notes`, daily notes, links and tags, fuzzy search through fzf, and an LSP server that neovim's LazyVim uses for link completion. The same files open in Omawrite. RAM only while a command runs.
- Optional: `nb` (AUR, `arch=(any)`, a bash script with git sync and encryption) for people who want sync built in; `xournalpp` (`[extra]`, +35 MB) for pen notes and PDF annotation, since the Paper Pro has a pen; `syncthing` to sync `~/notes` (about 50 MB resident while running, ESTIMATE).
- Skip: Obsidian (Omarchy's notes app; Electron, 323 MB, 300 MB or more RAM, GPU-first), Rnote (GTK 4, GPU-first).

### Mail: aerc

The ask was the most common new mail TUI, TUIs only. Candidates, measured on 2026-12-24:

| Client | Kind | Arch installs, Nov 2026 (pkgstats) | Trend Nov 2024 to Nov 2026 | GitHub stars | Last commit | aarch64 |
| --- | --- | --- | --- | --- | --- | --- |
| aerc | TUI, Go, 2019 | 1.74 % | flat (1.59 to 1.74) | 314 on the read-only mirror; the primary repo is on sourcehut, which has no stars | 2026-12-06 | `[extra]` 0.22.0 |
| neomutt | TUI, C, mutt fork | 3.29 % | falling (4.43 to 3.29) | 3,882 | 2026-12-23 | `[extra]` 20260616 |
| himalaya | CLI (TUI is a separate new project, himalaya-tui, 115 stars) | 0.75 % | rising (0.46 to 0.75) | 7,923 | 2026-11-28 (v3.0.0) | `[extra]` 2.2.1, behind upstream |
| meli | TUI, Rust | 0.06 % | | 919 | 2026-12-04 (v0.9.0) | not in ALARM; AUR is x86_64-only and out of date |

Sources: `https://pkgstats.archlinux.de/api/packages/NAME` and its `/series` (share of Arch systems reporting the package; x86_64 Arch, the best neutral install count there is); GitHub API for stars and commits; ALARM and AUR databases. VERIFIED.

- Pick: aerc. It is the most installed mail TUI of the post-mutt generation (29 times meli), maintained, packaged for aarch64 in the official repo, one 20 MB binary (+32 MB with deps), vim keys, IMAP, SMTP, JMAP, Maildir and notmuch built in, and it composes in an embedded terminal with `$EDITOR` (neovim). neomutt has more installs and stars, but they are falling, it is the old generation, and Gmail OAuth needs an external script. RAM: 30 to 60 MB while running (ESTIMATE, Go process with header cache).
- HTML mail: aerc's HTML filter uses `w3m` and `dante`'s `socksify` (aerc's own optional dependencies: "dante: for showing HTML messages", "w3m: for showing HTML messages", VERIFIED, repo metadata). Both are in the default set; w3m doubles as the TUI browser.
- IMAP: `source = imaps://user@host`, password from `source-cred-cmd`, which can be the 1Password CLI: `source-cred-cmd = op read "op://<vault>/<item>/password"`. IDLE and Gmail's X-GM-EXT-1 are supported (`use-gmail-ext = true`). VERIFIED (code, `doc/aerc-imap.5.scd` on sourcehut master).
- Gmail, simplest: turn on 2-Step Verification and create an app password; Google allows "OAuth, or ... 2-Step Verification with an app password for email clients that don't support OAuth" (SOURCE CLAIM, https://knowledge.workspace.google.com/admin/sync/set-up-gmail-with-a-third-party-email-client). Workspace admins can disable app passwords.
- Gmail with OAuth 2.0: aerc has `imaps+xoauth2://` and `imaps+oauthbearer://`; with `token_endpoint`, `client_id` and `client_secret` it treats the stored password as a refresh token and fetches access tokens itself; without `token_endpoint` the password is used as the access token, so `source-cred-cmd` can call a token helper (VERIFIED, aerc-imap(5)). The one-time consent needs your own Google OAuth client ID and a browser; neomutt's `contrib/oauth2/mutt_oauth2.py` (VERIFIED, file exists upstream) or `oama` (AUR `oama-bin`) do that dance and print fresh tokens for aerc.
- Optional: `neomutt` (+38 MB), `himalaya` for scripts and agents (a JSON-capable mail CLI is handy next to Claude Code), `isync`/`msmtp`/`notmuch` for an offline Maildir setup.

### Browser

The ask: Brave, or something lighter, for basics and sign-ins. Sign-in pages (OAuth consent, passkeys, 1Password's extension) need a full JavaScript engine, which rules out the truly light browsers.

| Browser | aarch64 source | Installed (with new deps) | RAM, one light tab | Notes |
| --- | --- | --- | --- | --- |
| Firefox 162 | `[extra]`, VERIFIED | firefox 286 MiB; +495 MB with its new dependencies | MEASURED: PSS 496 MiB (6 processes, RSS sum 768 MiB, MemAvailable -345 MiB) on example.com; PSS 504 MiB on github.com/login | official package; not shipped (operator, 2026-12-26) |
| Chromium 159 | `[extra]`, VERIFIED | +493 MB | 300 to 450 MB (ESTIMATE); 267 MB on a Pi 4 with Chromium 78 in 2020 (SOURCE CLAIM, https://www.linuxlinks.com/raspberry-pi-4-chronicling-the-desktop-experience-memory-usage/2/) | official package |
| Brave 1.101 | `[omarchy]` `brave-bin` (the default), vendor zip, AUR; VERIFIED | 502 MB | MEASURED: PSS 397 MiB (11 processes, RSS sum 948 MiB, MemAvailable -223 MiB) on example.com; PSS 449 MiB on github.com/login with a restored second tab | `--renderer-process-limit=2`, no GPU |
| Google Chrome 159 | `[omarchy]` only | 470 MB | as Chromium | Omarchy's default; proprietary |
| qutebrowser, Falkon | `[extra]` | 12 to 18 MB plus QtWebEngine (Chromium inside) | as Chromium | a second engine, no saving |
| Epiphany, luakit | `[extra]` | WebKitGTK | 200 to 300 MB (ESTIMATE) | WebKit without a GPU is slow; weaker site compatibility |
| NetSurf, Dillo | `[extra]` | 3 to 5 MB | 20 to 50 MB (ESTIMATE) | no JavaScript: no sign-ins |
| w3m, lynx, links, elinks | `[extra]`/`[core]` | 3 to 6 MB | under 20 MB | text only; w3m is in the default set |
| Ladybird | AUR x86_64 only | | | not available |

- Pick: Brave as the one GUI browser, w3m for text (operator's choice, 2026-12-24; open decision 2). `omarchy/brave-bin` is a pacman package, so pacman updates it; it is what the operator uses elsewhere, it blocks ads natively, and Omarchy's Install > Browser offers it. Measured, it is the lighter of the two here: about 100 MiB less PSS than Firefox on the same pages and 120 to 150 MiB less drop in MemAvailable. It is the browser full mode keeps in its 4 GiB slot.
- Firefox is not shipped (operator, 2026-12-26: "I do not want to ship Firefox with this, just Brave"). It was the default until 2026-12-24 and optional until 2026-12-26; measured it took about 100 MiB more than Brave on the same pages (table above). A user can still `pacman -S firefox`; nothing in omarkable sets it up or binds it.
- A leaner browser that is still complete? Upstream Omarchy's aarch64 repository (checked 2026-12-26) offers Brave, Brave Origin (`brave-origin-bin` 1.101.68: the same Chromium engine and release as Brave without its rewards, wallet, VPN and AI extras; upstream's menu has it as a browser choice), Chromium, Google Chrome, Zen (Firefox-based, 388 MiB installed; Firefox measured about 100 MiB more than Brave) and Ladybird (alpha). Nothing lighter keeps full sign-in support: Brave Origin is the only leaner variant, with the same engine, so its memory saving would be small (not measured). Not added.
- How it was measured (`apps/defaults/tests/measure-apps.sh`, 2026-12-24): each browser alone in a private headless sway (2160x1620, scale 2, pixman) as the session user, fresh profile, page loaded, 40 s settle, PSS and RSS summed over the browser's process tree from `/proc`, plus a grim screenshot (both browsers drew both pages). Other agents' sessions were running on the tablet at the time, so the MemAvailable deltas are noisy; PSS is the number to compare.
- No GPU: Brave runs through the `/usr/local/bin/brave` wrapper with `--ozone-platform=wayland --disable-gpu`. Expect slow scrolling.
- Omarchy's own integration: Brave comes from the default list, not from upstream's `omarchy-install-browser brave`, so `apps/defaults/install.sh` runs that installer's Brave steps through upstream's own helpers (`apps/defaults/brave-setup.sh`, on every install and update; only the package add is left out): the managed policy directory `/etc/brave/policies/managed` (upstream's `omarchy.json`, its Memory Saver policy for machines with 8 GiB or less, `recommended/omarchy.json`), `~/.config/brave-flags.conf` copied from upstream's `chromium-flags.conf` when it is missing (Wayland, the GNOME keyring, upstream's Copy URL, yt-dlp and WhatsApp extensions with their native hosts) plus omarkable's lines (`--disable-gpu --renderer-process-limit=2 --disable-smooth-scrolling --wm-window-animations-disabled`, each added once when missing, so they also reach a Brave started past the wrapper), the system title bar for a profile that does not exist yet, and the theme color. The Widevine link is skipped: no package ships a Widevine CDM for aarch64.
- The 1Password extension (owner, 2026-12-29: "it takes quite a long time to download and install it manually (this is a slow tablet)"): `apps/defaults/brave-setup.sh` step 7 downloads its CRX (Chrome Web Store id `aeblfdkhhhdcdjpifhhbdiojplfjncoa`, 1Password's own) from Google's update service `https://clients2.google.com/service/update2/crx` when the apps are installed, checks it as Chromium's `crx_verifier.cc` does (`apps/defaults/crx3-verify.py`: CRX3 format, the declared id is 1Password's, the developer proof for that id, the Web Store publisher proof by the key whose SHA-256 Chromium pins, every RSA and ECDSA signature over the signed header and archive, a manifest version), keeps it as `/usr/local/lib/omarkable/brave-extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa.crx` and names it in `/usr/share/chromium/extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa.json` (`external_crx` and `external_version`), the external-extensions directory Brave's Linux build reads (the path is in its binary). Brave installs it at its next start from that file, enabled, as an external extension the user can remove (Chromium then keeps it removed); it updates from the Web Store like any other. Measured on the tablet (2026-12-29, Brave 1.101.68, extension 8.12.51.2, an 18.8 MB CRX, 46 MB unpacked, a fresh profile): with the local CRX the extension was unpacked 6.9 s after Brave started and its service worker ran at 7.0 s; with the Web Store's update URL instead (what the policy route `ExtensionSettings` or `ExtensionInstallForcelist` does, a download at Brave's start) it was not installed after 280 s (`curl` alone took about 3 minutes for the CRX on that Wi-Fi). Policy installs were not chosen for a second reason: `normal_installed` and `force_installed` extensions cannot be removed by the user. The CRX is third-party software we may not pass on, so it is never in the repo or an image (`packages/proprietary.txt`, a `file` row; an image lists it as left out and `omarkable-left-out` fetches it after the first start). Where no download happens (an update's configs-only rerun, the image build, offline) the file names the Web Store update URL instead, so Brave fetches it itself at its next start, and the next full run of `apps/defaults/install.sh` puts the local CRX in. A Brave profile that already has the extension (the user added it) while no such file exists gets nothing written, so his Brave stays as it is. The file is never removed once written: Chromium uninstalls an external extension whose provider no longer lists it.
- Theme color: upstream's `omarchy-theme-set` runs `omarchy-theme-set-browser` on every theme switch (Style > Theme, `omarkable-theme set`), which writes the theme's background into `/etc/brave/policies/managed/color.json` through upstream's passwordless rule for `wheel`. Every omarkable theme has a white page in both variants, so Brave's tab strip and toolbar stay white (`#ffffff`); a new profile on the fallback e-ink theme gets the same from its `chromium.theme`.

### 1Password

- Default: the 1Password CLI `op` 2.44.0 from `[omarchy]` (`omarchy/1password-cli`; installed and `op --version` run on the tablet). 45 MiB, no resident memory. (The AUR `1password-cli` is the fallback.) It is the TUI-friendly half: `op read` feeds secrets to aerc, git and scripts, and `op item get <item> --otp` prints the current TOTP code in the terminal, so 2FA codes work without a GUI (VERIFIED, the reference shows `--otp  Output the primary one-time password for this item` and `op item get Google --otp`: https://developer.1password.com/docs/cli/reference/management-commands/item/). Without the desktop app, `op signin` signs in directly and asks for the Secret Key and password instead of system authentication (VERIFIED, https://developer.1password.com/docs/cli/get-started/).
- Browser: the 1Password browser extension (in Brave) signs in on its own and covers passkeys and form fill; 1Password lists only "Locking and unlocking the 1Password browser extension with the 1Password app" among the app integrations (VERIFIED, https://support.1password.com/install-linux/), so the extension does not need the desktop app.
- Default since 2026-12-26 (operator: "we are missing 1Password"): the desktop app from upstream Omarchy's own aarch64 repository (`omarchy/1password` 8.12.50, 216 MiB download, 614 MiB in `/opt/1Password`; VERIFIED on the tablet 2026-12-26), as upstream installs `1password` and `1password-cli` together. Signed by Omarchy's packaging key like the rest of `[omarchy]`, updated by pacman, nothing vendored here. `/usr/local/bin/1password` starts it on Wayland without the GPU, and an entry of the same name in `/usr/local/share/applications` points the app grid and Omarchy's launcher at that wrapper (the package's own entry runs `/opt/1Password/1password` directly). Full mode keeps `/opt/1Password` on the data partition (storage.md section 11). On the tablet (full mode, 2026-12-26): installed with `pacman -S omarchy/1password` into the bound directory (slot free space unchanged, 614 MiB on the data partition, the sandbox helper's setuid and the browser helper's setgid bits kept), started from its launcher entry through the wrapper (`--ozone-platform=wayland --disable-gpu`), its welcome screen in a light theme and crisp at Medium; 9 processes, PSS 375 MiB (RSS sum 711 MiB) at the welcome screen; closed with no process left. Nothing was typed into it. The vendor's arm64 tarball (`https://downloads.1password.com/linux/tar/stable/aarch64/1password-latest.tar.gz`, GPG `.sig` alongside; vendor.md) stays the fallback for a root without `[omarchy]`. The AUR `1password` is x86_64-only (VERIFIED); `[omarchy]` has an aarch64 build (VERIFIED). It adds the SSH agent, system-authentication unlock for `op` (needs polkit and an agent) and app-driven extension unlock. It is Electron: 643 MB on disk; MEASURED at its welcome screen: PSS 222 MiB (9 processes, RSS sum 340 MiB). `OMK_APPS_1PASSWORD_DESKTOP=1` installs `omarchy/1password` plus `gnome-keyring`, and the `/usr/local/bin/1password` wrapper runs it with `--ozone-platform=wayland --disable-gpu`; unlock, then close it. It was installed, measured and removed again on the tablet (off by default).
- Verdict: yes, it fits. Full 2FA (TOTP through `op`, passkeys through the extension) works with the CLI default; the desktop app is the "sick" extra when RAM allows. Omarchy's own installer adds `1password` and `1password-cli` together and seeds the Chrome/Chromium extension (VERIFIED, `bin/omarchy-install-service-1password`).

### VPN

- What upstream Omarchy offers (VERIFIED, `manual/36-networking.md` and `bin/` at b501ba6): Tailscale as a first-class service (Install > Service > Tailscale: package `tailscale`, `tailscaled` enabled, `tailscale up --accept-routes`, a bar panel, Taildrop, a bridge to a second tailnet, Mullvad exit nodes listed in the panel); NordVPN (Install > Service > NordVPN, AUR `nordvpn-bin`); WireGuard through NetworkManager (`nmcli connection import type wireguard file x.conf`, "needs nothing installed"); OpenVPN through `networkmanager-openvpn`.
- aarch64: `tailscale` 1.106.6, `wireguard-tools`, `openvpn`, `networkmanager-openvpn` in `[extra]`; `nordvpn-bin`, `netbird-bin` and `mullvad-vpn-bin` in the AUR with aarch64. VERIFIED.
- The catch: reMarkable's `ferrari_defconfig` (kernel source 3.29.1.0, tarball in `reMarkable/linux-imx-rm` branch `rmpp_6.12.49_v3.29.x`) sets neither `CONFIG_TUN` nor `CONFIG_WIREGUARD`, so both default to off (VERIFIED, code). Light mode and full mode both run reMarkable's kernel, so kernel WireGuard, `wg-quick`, OpenVPN, NordVPN, NetBird and Tailscale's normal mode cannot create interfaces. To confirm on the device: `zcat /proc/config.gz | grep -E 'TUN|WIREGUARD'` and `ls /dev/net/tun` (recon).
- What works on the stock kernel: Tailscale with `tailscaled --tun=userspace-networking`, which reaches the tailnet without a TUN device and offers a SOCKS5/HTTP proxy for outbound apps (SOURCE CLAIM, Tailscale's "Userspace networking mode" page, https://tailscale.com/kb/1112/userspace-networking). SSH, git and aerc through the proxy are the realistic uses; incoming connections such as Tailscale SSH into the tablet are to be tested.
- Default: `tailscale` (54 MiB disk) and `wireguard-tools` (ready for a kernel that has WireGuard); `apps/tailscale` sets Tailscale up (docs/guide/tailscale.md). Full mode: upstream's `tailscaled.service` as root, with omarkable's drop-in (`/etc/systemd/system/tailscaled.service.d/10-omarkable.conf`): it starts after the data partition's apps, through `omarkable-tailscale daemon`, which picks the kernel's TUN device when it opens and iptables works, else userspace networking with the proxy on `localhost:1055`; the session user is the operator (`tailscale set --operator`), and the first `tailscale up` enables and starts the service through one sudo rule (exactly `systemctl enable --now tailscaled.service`), as upstream's Install > Service > Tailscale does. VERIFIED on the tablet (full mode, omarkable's kernel v6.12.49-omk4, 2026-12-26): TUN opened (`opened 4 of 4 TUN queues`), but tailscaled failed at start (`router.Up: setting netfilter mode: could not get iptables version`) because Arch's iptables speaks nftables and the kernel has no nf_tables; with the legacy iptables first on its PATH it started, and since the kernel lacks `xt_mark` (the MARK target and mark match of tailscaled's rules) it runs with netfilter off, which post-start sets and the wrapper adds to `tailscale up` while not logged in (a plain `up` would put it back on); no policy routing (`IP_MULTIPLE_TABLES`), so routes go to the main table and IPv6 inside the tailnet is off. `tailscale up` as `omk` then printed the sign-in link; tailscaled used about 60 to 72 MiB RSS. The bar: upstream's panel runs `tailscale up` and opens the sign-in link with `omarchy-launch-browser` only once `up` exits (it waits for the login) unless the status already said NeedsLogin, and the browser died when it did (the systemd user manager has no `WAYLAND_DISPLAY`); so the wrapper, called without a terminal, opens `omarkable-tailscale-login` (a QR code from `qrencode`, the link, a notification) as the link appears, and an `omarchy-launch-browser` shim sends Tailscale sign-in links there. Light mode: `/usr/local/bin/tailscale` starts `tailscaled --tun=userspace-networking` as the session user (state in `~/.local/state/tailscale`, socket in `/run/user/1000/tailscale/`, proxy on `localhost:1055`) for `tailscale up` and `login`, never for `status`; `/etc/omarkable/autostart.d/60-tailscale.conf` starts it with the session after a login. VERIFIED earlier in light mode: `tailscale up` printed the sign-in link; tailscaled 42 MiB RSS. Not logged in to a tailnet on the tablet yet (the owner's account), so traffic is untested. Optional: `openvpn`, `nordvpn-bin`, `netbird-bin`. Mullvad: through Tailscale's Mullvad exit nodes, or its plain WireGuard configs on a WireGuard kernel; its Electron app is skipped.
- Unlocking full VPN support needs `tun.ko` and `wireguard.ko` for the stock kernel. The config sets `CONFIG_MODULE_SIG=y` and does not set `CONFIG_MODULE_SIG_FORCE` (VERIFIED, code; the running kernel's `/proc/config.gz` must confirm), so modules built from reMarkable's published source with the same config may load unsigned (with a taint), or a custom kernel can enable them; Developer Mode allows custom kernels. Open decision 5; the work belongs to rootfs or full.

### neovim and LazyVim

- Default: `neovim` 0.13 with `omarchy/omarchy-nvim` (LazyVim with its plugins cached in `/etc/skel`), copied to the user once by upstream's own `omarchy-nvim-setup`, plus `tree-sitter-cli` and `base-devel` for the parsers.
- First start, MEASURED: LazyVim then installs its Mason tools (lua-language-server, stylua) and compiles about 24 Tree-sitter parsers, which took 721 MiB RSS (573 MiB PSS) in 56 processes on the tablet. So `install.sh` prewarms it once: it opens a note in a tmux-hosted `nice -n 19 nvim` and quits when nvim has had no helper process for 20 s (165 s on the tablet; `OMK_APPS_NVIM_PREWARM=0` skips it). `~/.local/share/nvim` is 87 MiB after setup and 251 MiB after the prewarm.
- After that, MEASURED: PSS 43 MiB (RSS 52 MiB, 3 processes) with a note open; startup 0.6 s headless.
- E-ink settings: `~/.config/nvim/lua/plugins/omarkable-eink.lua` (created once) turns off snacks animations and smooth scrolling and the cursor blink; the colorscheme comes from the omarkable e-ink theme below.
- Omarchy's apps read Omarchy's current theme from `~/.local/state/omarchy/current/theme/` (Omawrite: `colors.toml`; omarchy-nvim: `neovim.lua`). Without one they come up dark (Omawrite drew white on near-black, LazyVim used tokyonight-moon), which fills the panel with black. `install.sh` links that path, once, to `/usr/local/share/omarkable-theme/eink/` (black on white, `mode = "light"`, LazyVim `tokyonight-day`). VERIFIED: Omawrite draws black on white, nvim reports `colors=tokyonight-day bg=light`.

## Every default app: disk and RAM

Disk "alone" is what the package adds on top of the session base by itself (repo closure); shared libraries are counted in every row that needs them, so the rows add up to more than the set total. RAM is MEASURED on the tablet on 2026-12-24 (`apps/defaults/tests/measure-apps.sh`): PSS summed over the app's process tree 30 to 40 s after it opened, RSS sum in brackets; apps that are not open cost nothing.

| Package | Why | Disk alone | RAM while open |
| --- | --- | --- | --- |
| foot, foot-terminfo | terminal, CPU rendering | 1.6 MB | 10 to 15 MB per server, plus window buffers (ESTIMATE) |
| tmux, bash-completion, starship | shells and prompt | 14 MB | 3 to 10 MB (ESTIMATE) |
| fzf, ripgrep, fd, eza, zoxide, bat, jq, less, tldr | everyday CLI | 31 MB | per command |
| man-db, man-pages | manuals | 96 MB | per command |
| unzip, zip, rsync, wget, openssh, xdg-utils, wl-clipboard | basics | 19 MB | per command |
| gum, fastfetch | scripts, system summary | 18 MB | per command |
| btop | monitor on demand | 1.7 MB | 9 MiB (9) |
| git, lazygit, github-cli | code | 195 MB (git pulls Perl) | lazygit 24 MiB (26) |
| neovim, tree-sitter-cli, omarchy-nvim | editor, LazyVim | 49 MB + 56 MiB + 251 MiB in `~/.local/share/nvim` | 43 MiB (52) with a note open, after the prewarm |
| base-devel | compiler for parsers and AUR builds | 602 MB alone, 439 MB marginal | only while building |
| yazi | file manager | 32 MB | 33 MiB (34) |
| omaview, kimageformats, libheif, chafa | pictures (HEIC included) in a window and in the terminal (apps/media) | 1.1 + 4.4 + 6.7 + 10.7 MiB (repository closures, 2026-12-27) | see docs/app-integration.md |
| cliamp | music TUI (apps/media) | 72.4 MiB with yt-dlp | see docs/app-integration.md |
| impala, bluetui, wiremix | Wi-Fi, Bluetooth and sound TUIs (apps/nettui) | 4.6 + 2.9 + 3.3 MiB (iwd, BlueZ and PipeWire are full mode's already) | see docs/app-integration.md |
| zk | notes | 13 MB | per command |
| papers | PDF, DjVu, comics (Omarchy's viewer) | 18 MiB itself, 121 MiB marginal (repository closure, 2026-12-25) | UNKNOWN (zathura, its predecessor: 86 MiB with a 2.9 MB PDF) |
| folio | Files (Omarchy's file manager) | 5 MiB itself, 156 MiB marginal (repository closure, 2026-12-25) | UNKNOWN |
| aerc, w3m, dante | mail and text web | 113 MB (w3m pulls Perl) | aerc 28 MiB (33) in its account wizard |
| tailscale, wireguard-tools | VPN | 57 MB | tailscaled 40 MiB (42) while running |
| avahi, nss-mdns, cups, cups-filters, ghostscript, cups-pk-helper, system-config-printer | printing (upstream's set; apps/printing, docs/guide/printing.md) | 90.74 MiB for the 17 packages the tablet lacked, 29.92 MiB download (pacman on the tablet, 2026-12-25; the slot lost 82 MB, docs left out) | avahi-daemon 4.9 MiB (1.6 PSS) always; cupsd 15.7 MiB (11.4 PSS) once a print or a printer list starts it |
| ttf-jetbrains-mono, ttf-nerd-fonts-symbols-mono, ttf-dejavu | fonts | 21 MB | shared |
| omawrite (`[omarchy]`) | Markdown writing | 263 MB with Qt 6 Quick | 86 to 97 MiB (100 to 108) with a note open, Qt Quick software renderer |
| claude-code (`[omarchy]`) | AI agent | 334 MiB | 116 to 125 MiB at the login screen; up to 660 MB in long sessions (SOURCE CLAIM) |
| openai-codex (`[omarchy]`) | AI agent | 491 MiB | 105 to 107 MiB at the login screen |
| 1password-cli (`[omarchy]`) | passwords and TOTP | 45 MiB | per command |
| brave-bin (`[omarchy]`, default) | GUI web and sign-ins | 502 MB | 397 MiB (948, 11 processes) on example.com; 449 MiB on github.com/login plus a restored tab |
| omarchy, omarchy-settings, quickshell (`[omarchy]`) | Omarchy Shell, the session's GUI | pulls Hyprland, uwsm and greetd as dependencies (never started) | quickshell 158 MiB RSS in the idle full-mode session (docs/full-mode.md, section 13) |
| 1password (`[omarchy]`, default) | password manager app | 614 MiB | 375 MiB (711, 9 processes) at its welcome screen in full mode, 2026-12-26 (222 MiB in light mode, 2026-12-24) |

## Budgets

### Disk

| Layer | Installed size | Source |
| --- | --- | --- |
| Session base: `base` + `sway` closure (rootfs owns it) | 1,035 MB | VERIFIED (repo closure) |
| Default set on the tablet's chroot (`default.txt` plus the six `[omarchy]` defaults of that day) | +196 packages, +2,609 MiB installed | MEASURED: `pacman -Qi` before and after `install.sh`, packages reachable from the two lists (2026-12-24, with Firefox, before Brave and Omarchy Shell joined the default set) |
| Chroot total after the default set | 4,935 MB (`du -sxm`, was 2,173 MB with the session base and its pacman cache); 5,176 MB for a fresh install with Brave and Omarchy Shell (2026-12-25) | MEASURED |
| LazyVim data per user after the prewarm | 251 MiB | MEASURED |
| pacman cache during the install | about 1 GB, removed at the end (`yes \| pacman -Scc`; `pacman -Scc --noconfirm` keeps it, the prompt defaults to no) | MEASURED |
| Everything in `optional.txt` on top | +1,519 MB (Chromium alone 493 MB) | VERIFIED (repo closure) |
| Optional `[omarchy]`, ALARM and AUR apps | (the 1Password app joined the default set on 2026-12-26: 614 MiB) | VERIFIED |

The Paper Pro has 64 GB of eMMC (VERIFIED, https://support.remarkable.com/s/article/About-reMarkable-Paper-Pro) with about 46 GB free per the feasibility research; light mode lives on the same `/home` as the user's notebooks, so the installer must check free space (SPEC step 1) against about 5 GB for the default set with caches. The ALARM root tarball also carries `linux-aarch64` (421 MB), which light mode never boots; rootfs can drop it.

Full mode has the same default set (2026-12-25; before, its 4 GiB slot left out Codex and the compiler). Its slot keeps a lean base and the large apps live on the reMarkable's encrypted data partition, bound into their usual paths at every start: Brave 400 MiB, Codex 490 MiB, Claude Code 334 MiB, the 1Password app 614 MiB, the C headers 203 MiB, gcc's own directory, KOReader 93 MiB, gurk and the reMarkable sync, and the binaries of 20 MiB or more (gh, op, gdb, tailscaled, tailscale, lazygit, yazi) (`full/lib/data-apps.txt`; how it works, pacman included: docs/storage.md section 11). VERIFIED on the tablet: the slot went from 3,311 MB used and 857 MB free without Firefox, Codex and the compiler to 2,668 MB used and 1,500 MB free with them. Folio's codec libraries (156 MiB) and Papers' GTK 4 stack (121 MiB) are shared libraries in `/usr/lib` and will stay in the slot.

### RAM

Total 2,048 MiB. Our part of an idle session is small; the operating system floor is not known until recon measures it.

| Layer | Resident | Source |
| --- | --- | --- |
| Kernel, page tables, CMA pool (`CONFIG_CMA_SIZE_MBYTES=32` unless the device tree overrides it) | 100 to 150 MB | CMA VERIFIED (ferrari_defconfig); rest ESTIMATE |
| Stock services left running in light mode (systemd, journald, udev, D-Bus, Wi-Fi, sshd) with xochitl stopped | 40 to 80 MB | ESTIMATE; recon measures |
| Bridge plus reMarkable's display engine | 30 to 60 MB | ESTIMATE; owner bridge |
| sway on pixman, one 2160x1620 output, two or three 13.3 MiB buffers | 45 to 60 MB | ESTIMATE (buffer math) |
| foot server with three tiled terminals, tmux, three shells | 50 to 70 MB | ESTIMATE (buffer math) |
| Idle total | about 270 to 420 MB, leaving about 1.6 GB | sum |
| Typical work: + neovim 45, aerc 30, Claude Code 120 (more as a session grows) | about 470 to 620 MB | MEASURED apps (PSS) on the estimated idle total |
| Heavy: + Brave 400, Omawrite 90 | about 0.96 to 1.11 GB | MEASURED apps on the estimates above |
| Too much without zram: + 1Password desktop 220 and a long Claude session (up to 660) | 1.6 to 2.0 GB | MEASURED and SOURCE CLAIM |

- zram is needed: the stock kernel has `CONFIG_ZRAM=m` with the zstd backend (VERIFIED, ferrari_defconfig), and upstream Omarchy configures swap on zram with `zram-generator` on aarch64 (VERIFIED, `install/omarchy-aarch64.packages`). Owner: rootfs.
- An out-of-memory policy that kills the biggest app first (systemd-oomd, or `earlyoom` from optional.txt) keeps the session and the bridge alive; Omarchy A shipped the same fix after Firefox froze 1 GB iPads (VERIFIED, Omarchy A `CHANGELOG.md`).
- Rules the set follows: one GUI browser, opened for a task and closed; no Electron app in the default set; the 1Password desktop app is unlock-and-close; agents other than Claude Code are optional.

## Measuring on the tablet (Phase 1)

`apps/defaults/tests/measure-apps.sh NAME...` (stock side, root) does it: its own headless sway as the session user on a private `XDG_RUNTIME_DIR` (a running panel session is not touched), each app opened alone, PSS and RSS summed from `/proc/*/smaps_rollup` over the app's process tree (TUIs in a private tmux, found by their terminal), a grim screenshot per GUI app, MemAvailable before and during; it leaves nothing running. `smem` is not packaged for aarch64. Still to measure: each app after five minutes of real use on the panel, and the idle session floor (rootfs, bridge).

## Notes for the other parts (not decisions for the operator)

- apps/defaults ships wrappers in `/usr/local/bin` (first on the session's PATH) instead of session-wide variables: `omawrite` (`QT_QUICK_BACKEND=software`, Wayland), `zathura` (`GSK_RENDERER=cairo`, the soname bridge), `brave` and `1password` (Wayland, no GPU); apps/tailscale ships `tailscale` (the daemon on demand, the sign-in window).
- rootfs: install `xdg-desktop-portal-gtk` for Omawrite's file dialogs (Omawrite opens and saves through the portal file picker, VERIFIED, README); swap on zram; fonts. Full mode's network daemon is decided: iwd, as upstream Omarchy before Quattro (docs/full-mode.md, section 4).
- rootfs: ship e-ink configs for btop, bat, lazygit, aerc (no colors that dither badly), and `foot --server`; neovim, the browser wrappers and the Omarchy theme now come from apps/defaults, and Omarchy Shell's tablet profile from rootfs (docs/rootfs.md).
- installer: run `packages/verify-aarch64.py` in CI or before a release; it needs network and `zstd`.

## Open decisions for the operator

1. DECIDED 2026-12-24: `[omarchy]` added (after ALARM's repos, live mirrors; see "Why `[omarchy]` comes after Arch Linux ARM").
2. DECIDED 2026-12-24: the one GUI browser is Brave (operator's choice; `brave-bin` from `[omarchy]`). Before that Firefox was the default; since 2026-12-26 it is not shipped at all (operator: "just Brave"). Measured, Brave used about 100 MiB less than Firefox on the same pages (397 against 496 MiB PSS), and `[omarchy]` makes it a pacman package; flipping the default back is one line in `default.txt` and `omarchy-repo.txt`.
3. Claude Code updates: its own auto-updater (always current, a 351 MB download in the background now and then) or pinned and updated by `omarkable update` with `DISABLE_AUTOUPDATER=1`.
4. DECIDED 2026-12-26: the 1Password desktop app is in the default set (operator: "we are missing 1Password"), with the CLI, both from `[omarchy]`; before, it was off by default (643 MB disk, 222 MiB PSS at its welcome screen) and the CLI plus the browser extension were the default.
5. VPN on the stock kernel: Tailscale in userspace mode only (default), or build `tun` and `wireguard` modules for reMarkable's kernel (light mode), or a custom kernel (full mode) to get kernel WireGuard, Tailscale's normal mode, OpenVPN and NordVPN.
6. Keep `base-devel` (439 MB) in the default set: LazyVim compiles its Tree-sitter parsers with it (the prewarm needs gcc), so it stays; AUR builds no longer need it.
7. Gmail in aerc: app password (default instructions) or OAuth 2.0 with your own Google OAuth client.
