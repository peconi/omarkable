# Spike: native Omarchy (Hyprland + Omarchy Shell) on the Paper Pro

Owner: upstream. Done 2026-12-24 on the tablet (OS 3.29.1.0, kernel 6.12.49 vendor tree), in a separate root; nothing of light mode's root or the stock OS was changed, and the vkms module was removed at the end.

## Verdict

- **Omarchy Shell on sway (pixman) is the GUI path.** Upstream's own shell runs unchanged on sway with Qt Quick's software renderer: the floating bar, the full Omarchy menu, notifications, the idle service. It costs about 135 to 210 MiB of RAM, nothing at idle (0.0 to 0.3 % of a core), and typing stays as cheap as today's sway + waybar (sway 1.3 %, foot 0.8 % of a core at 10 keys a second). What sway lacks: the workspaces widget (Hyprland IPC only) and the dock's window actions. One small patch (a sway path for the workspaces widget) is the only code change needed; the tablet look is configuration.
- **Hyprland on llvmpipe works but is not viable as the default.** It starts and runs Omarchy's real config (Omarchy itself detects the CPU renderer and turns animations, blur and shadows off), but a full-screen redraw at 2160x1620 takes 320 to 560 ms (2 to 3 frames a second) against sway's 24 ms, and typing at 10 keys a second keeps Hyprland at 286 to 374 % of a core (three to four of the four A53 cores, about 0.3 core-seconds per keystroke) against sway's 1.3 %. On a battery tablet that is heat and battery drain on every keystroke, and a slow full-screen refresh for every menu, window switch and scroll.
- **RAM**: idle session with one terminal, resident set: sway + waybar 135 MiB; sway + Omarchy Shell 346 MiB; Hyprland + Omarchy Shell 387 MiB with the tablet profile (606 MiB with upstream's full default bar and theme).
- **Bridge**: `wlr-screencopy` works on both: every screenshot here is `grim` through `zwlr_screencopy_manager_v1` (Hyprland advertises version 3), so the bridge's v0 capture path needs no change for either compositor. vkms also exposes a `Writeback-1` connector, an alternative capture path for Hyprland on vkms (not tested).

## Numbers

Measured with `measure.sh` (VmRSS and PSS from `/proc`, CPU from `/proc/PID/stat` over 30 s), `typing.sh` (wtype into foot, 100 ms between keys, 308 characters in 32 s, no Enter) and `frametime.c` (a client that redraws every pixel of a 2160x1620 buffer each frame and times the frame callbacks; "small" damages a 400x100 pixel rectangle per frame, a few characters of typing). The output is 2160x1620 at scale 2 (light mode's default) in every session. Other omarkable children were using the tablet at the same time (light mode's sway, its first-run wizard, a parser build; load average 3 to 14), so per-process numbers are reported and the frame times carry that noise.

| | sway + waybar | sway + Omarchy Shell | Hyprland + Omarchy Shell |
| --- | --- | --- | --- |
| Compositor RSS (PSS), idle | 43 MiB (33) | 114 MiB (67) | 232 MiB (213) tablet profile; 371 to 405 MiB (335 to 366) upstream default |
| Bar RSS (PSS), idle | waybar 57 MiB (52) | quickshell 188 MiB (148) tablet profile; 211 MiB (174) upstream default | quickshell 135 MiB (121) tablet profile; 206 MiB (179) upstream default |
| foot (one window) | 35 MiB | 44 MiB | 20 to 29 MiB |
| Idle CPU (compositor, bar) | 0.0 %, 0.2 % | 0.0 %, 0.1 % | 2.5 to 2.7 %, 0.0 to 0.1 % |
| CPU while typing (compositor, bar, foot) | 1.1 %, 0.1 %, 0.7 % | 1.3 %, 0.2 %, 0.8 % | 286 to 374 %, 0.1 to 0.2 %, 0.2 % |
| Full-screen redraw, 2160x1620 | 23.7 ms per frame (42 fps; includes the client's own 14 ms fill), compositor 34 % | same compositor | 320 ms (colour management off), 371 ms (on), 559 ms under load; 1.8 to 3.1 fps; compositor 238 to 346 % |
| Small damage (400x100) | 16.7 ms (vsync-bound), compositor 5 % | same | 16.8 to 18.4 ms (vsync-bound), compositor at least 140 % |
| Omarchy menu IPC round trip | | 921 ms (load average 6) | 95 ms (quiet), 1,301 ms (load average 11) |

The sway session disables wlroots' direct scanout (`WLR_SCENE_DISABLE_DIRECT_SCANOUT=1`) so that it composites every frame like Hyprland does here; without it the full-screen test handed the client's buffer straight to the headless output and measured nothing (16.7 ms at 0.1 % CPU).

## Screenshots

All taken inside the session with `grim` at 2160x1620, downscaled to 720 px. Omarchy's own themes and first-run notices; nothing personal.

| | |
| --- | --- |
| ![Omarchy Shell on sway](shots/sway-omarchy-shell.png) sway, upstream default theme | ![Omarchy menu on sway](shots/sway-omarchy-shell-menu.png) sway, Omarchy menu |
| ![Omarchy menu on Hyprland](shots/hypr-omarchy-shell-menu.png) Hyprland on llvmpipe, Omarchy menu and dock | ![Hyprland tablet profile](shots/hypr-tablet-dock.png) Hyprland, tablet profile (white theme, floating bar) |
| ![sway tablet menu](shots/sway-tablet-menu.png) sway, tablet profile, Omarchy menu | ![sway tablet terminal](shots/sway-tablet-foot.png) sway, tablet profile, borderless foot |

The first-run notices pile up because each new session ran upstream's first-run again; a real install runs it once.

## What Omarchy Shell needs from the compositor (code reading at v4.6.3)

Read in `upstream/omarchy/shell/` (156 QML files), then checked on sway:

- 16 files import `Quickshell.Hyprland`. The heavy users: the dock (12 references), the bar (9), notifications (6), the workspaces widget (6), `Ui/OverlayWindow.qml` (4, the base of the menu and panels). The workspaces widget lists only `Hyprland.workspaces` and switches with `Hyprland.dispatch`; there is no sway/i3 (`Quickshell.I3`) or ext-workspace fallback. On sway it shows 1 to 5 with none active, also after `swaymsg workspace 3` (VERIFIED, screenshot).
- The rest is compositor-neutral Wayland: layer-shell surfaces, `ToplevelManager` (wlr-foreign-toplevel), the notification server on D-Bus, tray, clock, network, the idle service (ext-idle-notify; on sway it started upstream's screensaver after 150 s, VERIFIED).
- `Commons/Style.qml` reads three Hyprland options through `hyprctl` and keeps its defaults when Hyprland is absent.
- Overlays (menu, panels) wait for the Hyprland monitor that matches their screen but have a 250 ms reveal fallback; on sway the menu appears through it (VERIFIED).
- The launcher and menus open over the shell's IPC (`omarchy-menu toggle root`, Super+Space upstream), so sway binds the same commands (`bindsym Mod4+space exec omarchy-menu toggle root` in `session.sh`).

## Tablet profile (operator: "don't desktopize it, it is a tablet")

`tablet-profile.sh` applies it through upstream's user-override files only, no patch: Omarchy's own `white` theme; Hyprland `general.border_size = 0`, no rounding, animations, blur, shadows or colour-management pass (`~/.config/hypr/looknfeel.lua`); Omarchy Shell bar with no background (floating on the page) and only tray, network, battery, weather and clock, idle screensaver and auto-lock off (`~/.config/omarchy/shell.json`). On sway: `default_border none`. Not done yet: a plain white background instead of the theme's image, a larger touch target size for the menu, the dock's Apps grid on sway (not verified).

## How it was set up

Separate root `/home/root/omarkable/spike-root` (9.7 GB with the full upstream set), next to light mode's `root/`, which this spike never touches.

1. `make-packages.sh` (host): upstream's default set for a generic aarch64 machine, composed from the pinned submodule exactly as `bin/omarchy-pkg-defaults aarch64` does, plus `omarchy` and `omarchy-keyring`, minus `skip.txt` (Docker and container runtimes, GPU-only tools, local AI models, x86 emulation): 173 names in `packages.txt`. Not in stable aarch64 today: `dotnet-runtime`, `nvim`.
2. `push.sh` (host) copies the device scripts and upstream's aarch64 `pacman-stable.conf`, `mirrorlist-stable` and key from the pin to `/home/root/omarkable/spike/`.
3. `make-root.sh` (tablet) extracts light mode's cached Arch Linux ARM tarball after its `.md5` check and runs `setup-in-root.sh` in the root: upstream's `pacman.conf` (`[omarchy]` first, then `arm-stable-mirror.omarchy.org`) plus `DisableSandboxFilesystem`/`DisableSandboxSyscalls`; Omarchy's packaging key from its Web Key Directory for `pkgs@omarchy.org`, accepted only with the fingerprint upstream pins (`40DFB630FF42BCFFB047046CF0134EE680CAC571`), as `bin/omarchy-update-keyring` does; the ALARM kernel, firmware and mkinitcpio removed; one `pacman -Suu` of the set (2,172 MiB download, 6,838 MiB installed, 847 packages); the session user created after the packages so upstream's `/etc/skel` lands in it.
4. Fixes a pre-populated root needs that upstream's pacstrap into an empty root does not: `--ask=4` lets pacman replace ALARM's `ex-vi-compat` with upstream's `vi`; `shims/systemd-cat` because Omarchy starts the shell through `systemd-cat` and a chroot has no journald. File capabilities cannot be set on the tablet's `/home` (sway, gstreamer and gvfs post-install hooks report it); nothing here needed them.
5. `spike-chroot.sh` mounts fresh proc/sys/dev/devpts/shm/run instances on a private self-bind and, by default, no `/run/udev`: without the udev database libinput inside the root sees no input devices, so neither compositor ever read the tablet's keyboard, pen or touch. Typing tests use the virtual-keyboard protocol (`wtype`).
6. Sessions: `session.sh sway waybar|shell` (sway headless, pixman, `WLR_LIBINPUT_NO_DEVICES=1`) and `session.sh hypr` (Hyprland 0.57.2 on the vkms card, `LIBSEAT_BACKEND=noop`, `AQ_DRM_DEVICES=/dev/dri/card1`, `LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe`; Omarchy's renderer probe recorded `llvmpipe (LLVM 23.1.5, 128 bits)`). Both start the shell with upstream's `omarchy-launch-shell`, `QT_QUICK_BACKEND=software` and Omamobile's `QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=5000`. Upstream sets nothing for the shell on GPU-less machines; its software-rendering support is Hyprland-side (`bin/omarchy-hyprland-software-rendering`, `default/hypr/software-rendering.lua`). `stop-session.sh` ends every process of the root.

### vkms for the stock kernel

Hyprland has no software renderer and needs a DRM device for GBM; `/dev/dri/card0` belongs to reMarkable's panel engine and the stock kernel has no vkms (and no `drm_shmem_helper`).

- `build-vkms.sh` cross-built `vkms.ko` and `drm_shmem_helper.ko` on the shared x86_64 Ubuntu 24.04 build host (Ubuntu's `gcc-aarch64-linux-gnu` 13.3, `nice -n 19 make -j4`; `throttle.sh` pauses it while the host's owner project builds) from reMarkable's tarball `linux-imx-rel-6.0-y-3.29.1.0-eadc2c7b4701.tar.gz` (sha256 `0195788788e506fa2b2e7cf32112f6eee14930a8ad4d58be2b9960582c7d62bc`, branch `rmpp_6.12.49_v3.29.x` of `reMarkable/linux-imx-rm`), `ferrari_defconfig` plus `CONFIG_DRM_VKMS=m` and the running kernel's local version (the defconfig carries `+git+eadc2c7b4701`, the device runs `+git-imx8mm-ferrari-geadc2c7b4701`). vermagic matches: `6.12.49+git-imx8mm-ferrari-geadc2c7b4701 SMP preempt mod_unload modversions aarch64`.
- CONFIG_MODVERSIONS caught a real difference: the device kernel was built with GCC 16.2 (`/proc/version`), and 2,258 of 9,411 exported CRCs differ from a GCC 13 build of the same source and config, because attribute macros that only newer compilers expand (`__counted_by` in `include/linux/fs.h`, for example) change the text genksyms hashes without changing any layout. `kcrc.py` reads the running kernel's own CRC table out of its booted Image (from `/boot/fitImage` with `dumpimage`, located with the `__start___ksymtab*`/`__kcrctab*` bounds in `/proc/kallsyms`; validated: its `_printk` CRC equals the one in the device's own `zram.ko`) and rewrote the 10 differing imports in our two modules. The other 142 imports, including `drm_dev_register` and the atomic helpers, already matched. Neither the Image nor kallsyms leaves the build host or the tablet.
- `insmod` from `/home/root/omarkable/spike-modules/`: `[drm] Initialized vkms 1.0.0 for vkms on minor 1`, `/dev/dri/card1` with `Virtual-1` and `Writeback-1`; the node's group set to the root's `video` gid so only the spike user can open it (card0 stays out of reach). Kernel tainted (unsigned module, taint 8192), nothing in `/lib/modules`. After the tests: `rmmod vkms drm_shmem_helper`, `/dev/dri` back to `card0` only.

## Left on the tablet

`/home/root/omarkable/spike-root` (9.7 GB), `/home/root/omarkable/spike/` (scripts, logs) and `/home/root/omarkable/spike-modules/` (the two modules and a copy of `/proc/kallsyms`). Unmounted, nothing running. Delete with `rm -rf` of the three paths once `spike-chroot.sh status` prints nothing.

## Next steps this suggests

1. Light mode's GUI: sway + Omarchy Shell from `[omarchy]` (packages `omarchy`, `omarchy-settings`, `quickshell` and their dependencies), started with `omarchy-launch-shell` and the systemd-cat shim or a journald-free launcher, with the tablet profile as our own override files.
2. One patch in `upstream/patches/`: a `Quickshell.I3` path for the workspaces widget (and the bar's active-window lookups), written so it is acceptable upstream ("the shell on sway and other i3-IPC compositors").
3. Trim the shell's RAM: the tablet profile already took quickshell from 206 to 135 MiB on Hyprland by dropping bar widgets; the dock, agents panel and other plugins not needed on a tablet can be disabled the same way.
4. Hyprland stays out until the GPU is usable (the stock kernel switches the GC600 off, and it is GLES 2.0 only, below Hyprland's floor).
