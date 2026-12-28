# Vendor downloads at install time

These apps come from their vendors' own servers when the user installs omarkable. The repo holds only the recipe (URL pattern, check, target path); it never contains or mirrors their binaries, and the install cache stays on the user's machine.
Labels: VERIFIED means checked first-hand on 2026-12-24 (HTTP 200 on the URL, an API listing, or the vendor's file read); SOURCE CLAIM means the vendor's page says so and we did not test it.
Rule for every recipe: download over HTTPS to the tablet's cache, verify before anything is extracted or run, install to a fixed path, record the version in `state/vendor.lock`, and fail closed (no install) when a check fails.

## Claude Code (fallback; the default comes from [omarchy])

- Since the operator approved Omarchy's `[omarchy]` repository (2026-12-24), `apps/defaults/install.sh` installs `omarchy/claude-code` (the same native binary, pacman owns updates). The recipe below is the fallback when that repository is unavailable.

- What: Anthropic's native Claude Code binary for `linux-arm64` (glibc), a self-contained Bun executable.
- URL pattern: `https://downloads.claude.ai/claude-code-releases/latest` returns the version; `https://downloads.claude.ai/claude-code-releases/<version>/manifest.json` lists each platform's `checksum` (SHA-256) and `size`; the binary is `https://downloads.claude.ai/claude-code-releases/<version>/linux-arm64/claude` (a zstd copy is at `.../claude.zst`, checked against `manifest.zst.json`). VERIFIED: version 2.1.358, `linux-arm64` entry present, 350,676,552 bytes, also `linux-arm64-musl`.
- Check: SHA-256 of the binary equals the manifest's `checksum` for `linux-arm64`; this is what Anthropic's own `https://claude.ai/install.sh` does (VERIFIED, script read). The manifest has no detached signature, so trust rests on HTTPS to `downloads.claude.ai`.
- Install: run the verified binary's `claude install` as the user, as install.sh does (VERIFIED, script read); the launcher lands under `~/.local/bin` (SOURCE CLAIM, Anthropic's setup docs). Set `DISABLE_AUTOUPDATER=1` in the session environment if the operator wants updates only through `omarkable update` (an open decision in docs/packages.md).
- Alternative: AUR `claude-code` (aarch64, same URL and SHA-256 pinned in its PKGBUILD) when pacman should own the file; listed as optional in aur.txt.
- License: proprietary, Anthropic's terms (`https://code.claude.com/docs/en/legal-and-compliance`). Not redistributable by us.
- Size: 351 MB on disk. RAM: about 180 MB at a fresh prompt, 320 MB after resuming a session, 660 MB after hours (SOURCE CLAIM, a Linux user's `ps` numbers for 2.1.285, https://github.com/anthropics/claude-code/issues/98420).

## LocalSend CLI (default)

- What: LocalSend CLI 1.19.1, the official command-line LocalSend (send and receive on the LAN), license Apache-2.0.
- URL: `https://github.com/localsend/localsend/releases/download/v1.19.1/LocalSend-CLI-1.19.1-linux-arm-64.tar.gz`, SHA-256 `2f472d5da0fe2cf941503506e687d5e6dcd02bd315265506e925ac5a86a2ba65`.
- Install: by `apps/localsend/install.sh` (pinned, checksum-checked, never kept in the repo); details in `docs/localsend.md`.

## 1Password CLI (fallback; the default is `omarchy/1password-cli`)

- What: `op`, a static Go binary.
- URL pattern: `https://cache.agilebits.com/dist/1P/op2/pkg/v<version>/op_linux_arm64_v<version>.zip`. VERIFIED: v2.44.0 returns HTTP 200, 15,478,034 bytes.
- Check: the zip holds `op` and a detached `op.sig`; verify with `gpg --verify op.sig op` against key `3FEF9748469ADBE15DA7CA80AC2D62742012EA22` from `https://downloads.1password.com/linux/keys/1password.asc` (key URL VERIFIED HTTP 200; the `op.sig` layout is a SOURCE CLAIM from 1Password's CLI docs, `https://developer.1password.com/docs/cli/get-started/`). The AUR `1password-cli` PKGBUILD pins the zip's SHA-256 and lists the same key in `validpgpkeys` (VERIFIED, PKGBUILD read).
- Install: `/usr/local/bin/op`; the `onepassword-cli` group and setgid bit matter only for the desktop-app integration (SOURCE CLAIM, same docs page).
- License: proprietary (1Password). Not redistributable by us.
- Size: 47 MB on disk, no resident memory (it runs per command).

## 1Password desktop app (optional; `OMK_APPS_1PASSWORD_DESKTOP=1` installs `omarchy/1password`, the tarball below is the fallback)

- What: the Electron app, needed for the SSH agent, system-authentication unlock of `op`, and unlocking the browser extension from the app.
- URL pattern: `https://downloads.1password.com/linux/tar/stable/aarch64/1password-latest.tar.gz` and the pinned form `.../1password-<version>.arm64.tar.gz`. VERIFIED: both return HTTP 200, 238,820,050 bytes (8.12.50); `1password-latest.tar.gz.sig` returns HTTP 200.
- Check: `gpg --verify 1password-latest.tar.gz.sig 1password-latest.tar.gz` against key `3FEF9748469ADBE15DA7CA80AC2D62742012EA22` (VERIFIED, 1Password's page says the tarball is signed with this key: `https://support.1password.com/install-linux/`).
- Install: extract to `/opt/1Password` and run `/opt/1Password/after-install.sh` as root, the vendor's documented tarball route for ARM (VERIFIED, same page). It needs a Secret Service (`gnome-keyring` in optional.txt) and a polkit agent for system authentication.
- The AUR `1password` package is `x86_64` only (VERIFIED), so the tarball is the aarch64 route; Omarchy's own `[omarchy]` repository carries an aarch64 `1password` 8.12.50 build (VERIFIED, repo database), see omarchy-repo.txt.
- No GPU: run with `--disable-gpu` and `--ozone-platform=wayland` (Electron flags; works in principle, UNTESTED on this device).
- License: proprietary (1Password). Not redistributable by us.
- Size: 643 MB installed (the `[omarchy]` package's installed size). RAM: an Electron app, plan 200 to 350 MB while open (ESTIMATE); close it after unlocking.

## Brave (optional; `OMK_APPS_BRAVE=1` installs `omarchy/brave-bin`, the zip below is the fallback)

- What: Brave's official Linux arm64 build. Brave states Linux support for "ARM (arm64 / aarch64)" (SOURCE CLAIM, `https://brave.com/linux/`).
- URL pattern: `https://github.com/brave/brave-browser/releases/download/v<version>/brave-browser-<version>-linux-arm64.zip`, with `.sha256` and `.sha256.asc` beside it. VERIFIED: release v1.101.68 (2026-12-22) lists all three assets.
- Check: SHA-256 from the `.sha256` file, and the `.sha256.asc` signature against Brave's release signing key (fingerprint and its official URL to be pinned in the installer when this option is chosen; not checked yet).
- Install: extract to `/opt/brave.com/brave`, add a `.desktop` file; or build AUR `brave-bin` (same zip, SHA-256 pinned, aarch64, VERIFIED) so pacman tracks it.
- License: MPL-2.0 for Brave's code plus Chromium's BSD-style licenses. Redistribution would be allowed, but we still download from Brave.
- Size: 502 MB installed (`brave-bin`). RAM: like Chromium, plan 300 to 450 MB with one light tab (ESTIMATE, see docs/packages.md).

## Omawrite (default from `omarchy/omawrite`; the source build below is the fallback)

- What: DHH's Markdown writing app that replaced Typora as Omarchy's default in Omarchy 4 "Quattro" (VERIFIED: `omawrite` is in upstream's `install/omarchy-base.packages` at commit b501ba6; upstream PR "Omarchy Quattro" says "Add Omawrite, a dead-simple Markdown writing app, as the default writing tool replacing Typora", SOURCE CLAIM, `https://github.com/omacom/omarchy/pull/6231`).
- Source: `https://github.com/omacom/omawrite/archive/refs/tags/v<version>.tar.gz` (MIT, fonts OFL-1.1). VERIFIED: tag v0.7.9 (2026-11-30); releases carry no binaries.
- Check: pin the tarball's SHA-256 per version in our PKGBUILD (rootfs or packages owner adds it when the decision lands).
- Build: CMake with Qt 6 Core, Gui, Widgets, Qml, Quick, QuickControls2, DBus, PrintSupport, Concurrent (VERIFIED, upstream CMakeLists.txt). Needs `cmake`, `qt6-base`, `qt6-declarative`, `qt6-wayland`, `xdg-desktop-portal` (all in ALARM `[extra]`). The AUR `omawrite` PKGBUILD cannot be reused: `x86_64` only and still on the old qmake build of 0.5.0 (VERIFIED).
- No GPU: the QML uses no `ShaderEffect`, `MultiEffect` or graphical-effects modules (VERIFIED by grep of `src/` at f4e8f01), so Qt Quick's software backend (`QT_QUICK_BACKEND=software`) should draw it; UNTESTED on the panel.
- Prebuilt alternative: Omarchy's `[omarchy]` repository has `omawrite` 0.7.9 for aarch64 (VERIFIED), see omarchy-repo.txt.
- Size: 1.3 MB for the app, about 250 MB with Qt 6 Quick if nothing else pulled Qt in. RAM: plan 60 to 100 MB while open (ESTIMATE).
