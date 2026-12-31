# omarkable: contract between the parts

omarkable puts an Omarchy-style Linux desktop on the reMarkable Paper Pro (codename ferrari, NXP i.MX 8M Mini QuadLite, 2 GB RAM, 11.8 in Gallery 3 color e-ink, Type Folio keyboard). Keyboard-first, TUI-first, tuned for e-ink, with a pen and touch path for everything. Every part below has one owner; change another part's interface only through this file, and update that part's doc in the same commit ([AGENTS.md](../AGENTS.md), hard rule 11).

## Hard rules

The full list, with why each exists, is in [AGENTS.md](../AGENTS.md), "Hard rules". The ones that shape the interfaces below:

- The repo never contains reMarkable's files (libraries, Qt build, waveforms `*.eink`, FPGA bitstreams, firmware, kernels). They are read from the user's own tablet at install time and stay on the tablet. `.gitignore` blocks the usual names; `tools/check-no-vendor-files.sh` must pass before every commit.
- The repo will be public at 1.0: no personal names, home paths, serials, MAC addresses, Wi-Fi names, IPs other than the fixed USB address `10.11.99.1`, or secrets in any file or commit.
- Light mode never changes the stock OS partitions: everything persistent lives under `/home/root/omarkable/`, and what a session changes on the stock side at run time (the palm rejection rule in `/run/udev/rules.d`, the CPU, Wi-Fi and Bluetooth power settings) is undone when it ends. A reboot or `omarkable stop` returns to the stock reMarkable UI.
- Full mode writes only the inactive A/B root slot (`root_b`), keeps the stock OS on the other slot as the way back, and every write needs the plan id of a fresh dry run plus the typed phrase (`ERASE root_b`, `BOOT root_b`, `RESTORE root_b`, `KERNEL root_b`, `LAUNCHER root_b`). The one write to the running stock slot is the reMarkable-side launcher's startup unit and its wants link (`launcher install --persist`, phrase `STARTUP root_a`, owner-approved; [stock-launcher.md](stock-launcher.md) section 5). Every start of the slot gets one attempt and falls back to the stock OS unless `omarkable-boot-ok` acknowledges it ([full-mode.md](full-mode.md) sections 2 and 5).
- Host scripts run on macOS (bash 3.2, BSD tools) and Linux (bash 4+, GNU tools). Scripts that run on the stock reMarkable OS are POSIX `sh` with BusyBox tools; code inside the Arch root may use bash. Each script's shebang says where it runs.

## Layout

```
install-omarchy.sh            host entry point: --light | --full | --uninstall | --download-only, --kernel stock|omarkable, --dry-run, --yes, --host, --key, --wait, --allow-untested-os, --verbose
install-omarchy-light.sh      exec ./install-omarchy.sh --light "$@"
install-omarchy-full.sh       exec ./install-omarchy.sh --full "$@"
uninstall-omarchy.sh          undo: --light | --full | --all, --dry-run (puts reMarkable back on both slots)
host/                         host-side shell library (ssh/key bootstrap, checks, payload push); host/remote/ runs on the stock OS   owner: installer
tests/host/                   host tests with fake ssh/scp/curl/ssh-keygen on PATH                                                    owner: installer
device/                       scripts that run ON the tablet (light install, launcher, chroot, lib/omk-light.sh) and the dev loop   owner: rootfs
rootfs/                       what goes inside the Arch Linux ARM root: package lists, configs, session helpers, themes             owner: rootfs
bridge/                       panel daemon: compositor frames -> reMarkable display engine (dist/ holds our built binary)           owner: bridge
full/                         full mode (A/B slot) installer, overlay, kernel pin, reMarkable-side launcher                         owner: full
apps/                         app installers run inside the root (apps/<name>/install.sh)                                           owner: per app
packages/                     curated app manifests (default, optional) with sources                                                owner: packages
branding/                     logo and wordmark sources (SVG) and exports in branding/dist/                                         owner: branding
upstream/                     upstream Omarchy as a pinned submodule and the patch queue                                            owner: parent
tools/                        repo checks (vendor-file guard), render-modes.py, hw-probe/, bench/                                   owner: parent
spikes/                       experiments and their findings; not shipped                                                           owner: parent
docs/                         SPEC.md (parent), one doc per area (owner of that area), user guides in guide/
```

## Fixed paths on the tablet

- SSH: `root@10.11.99.1` over the USB-C Ethernet gadget (Developer Mode). The installer installs the user's key `~/.ssh/omarkable_ed25519` once (the user types the root password from Settings > General > Help > About > Copyrights and licenses). Full mode answers at the same address with its own host key, pinned as `omarkable-full`.
- `/home/root/omarkable/` is the light-mode home (and full mode's base on the reMarkable side):
  - `payload/` the repo's `device/`, `rootfs/`, `bridge/dist/`, `bridge/device/`, `branding/dist/` and `apps/` (plus `full/` in full mode) as pushed by the host. Replaced as a whole on every install, except that a light-mode update keeps the existing `payload/full` (the way back into full mode and the reMarkable-side launcher run from it). Also `VERSION`: one line `vTRAIN.N-SHA7` from `tools/version.sh` (docs/install.md "Versions").
  - `root/usr/local/share/omarkable/VERSION` the same line inside the root (in full mode `/usr/local/share/omarkable/VERSION`): the one version source every program on the tablet reads (`omarkable-version`, `omarkable --version`, fastfetch, `/etc/os-release`).
  - `root/` the Arch Linux ARM aarch64 root (chroot).
  - `vendor/` links or copies of the reMarkable display runtime the bridge needs, made on the device by `bridge/device/collect-vendor.sh` (owner: bridge; never leaves the tablet).
  - `state/` the session's state, seen inside the root as `/var/lib/omarkable/state`: `session.conf` (settings, written only through the root helpers), `pin.hash`, `firstrun.done`, `remarkable.env`, `requests/`, `stock-power.env` (light mode, during a session), `logs/`.
  - `full/` full mode's files on the reMarkable side: the image stage, the slot backup, the kernel files, the launcher.
- `/home/omarkable/` (full mode only, on the reMarkable's data partition; owner: full mode's storage, [storage.md](storage.md)): `.omarkable-data` marker, `full-home/omk/` is full mode's `/home/omk` (bound at every start), `full-cache/pacman/` its `/var/cache/pacman/pkg`. Full mode writes nothing else on that partition; `./uninstall-omarchy.sh --full` keeps it unless the user types `REMOVE DATA`. In the slot: `/etc/omarkable/storage.env` (`OMK_STORAGE=data|slot`) says where the home lives, `/run/omarkable/storage.state` (`OMK_STORAGE_STATE=data|slot|fallback`, `OMK_STORAGE_REASON`) what the start did; `omarkable-storage bar` is the bar's text.
- `/home/root/omarkable/bin/omarkable` is the light-mode launcher: `omarkable start` stops xochitl and starts the session, `omarkable stop` ends it and restarts xochitl; xochitl is always restarted if the session dies, after `systemctl reset-failed xochitl` (its start limit reboots the tablet on the fifth start in 10 minutes).
- Full mode's own paths: the state at `/var/lib/omarkable/state` (the same layout as light mode's `state/`), the display runtime at `/usr/lib/omarkable/vendor`, the bridge at `/usr/lib/omarkable/panel/omarkable-panel`, the installer's copies at `/usr/lib/omarkable/full`, omarkable's kernel files at `/var/lib/omarkable/kernel/<tag>`, the updater's files at `/var/lib/omarkable/update` (both modes, inside the root), logs at `/var/log/omarkable/` and in the journal.

## Host -> device interface (installer calls rootfs and full)

1. Host checks the device (model `reMarkable Ferrari` in `/proc/device-tree/model`, SSH works = Developer Mode, the stock release against the tested list, free space on `/home`, battery), writes `VERSION` with `tools/version.sh --write`, then pushes the payload with `tar -C <repo> -cf - device rootfs bridge/dist bridge/device branding/dist apps` (plus `full` in full mode) into `/home/root/omarkable/payload.new`, which `host/remote/payload-install.sh` renames into place.
2. Host downloads the Arch Linux ARM aarch64 root tarball once into its cache (`~/.cache/omarkable/`, or `$XDG_CACHE_HOME`), verifies its checksum against the published `.md5` and streams it to `/home/root/omarkable/cache/alarm-aarch64.tar.gz`.
3. Host runs `sh /home/root/omarkable/payload/device/install-light.sh` over SSH with environment `OMK_YES=1` when `--yes`, `OMK_DRY_RUN=1` when `--dry-run`. Exit code 0 = installed; non-zero = failed, message on stderr, nothing half-enabled.
4. Full mode: host runs `sh /home/root/omarkable/payload/full/install-full.sh` with `prepare`, `plan`/`install` and `switch` (each a dry run first, then `--execute --plan-id ID --confirm PHRASE`); the same script also serves `status`, `restore`, `uninstall`, `auto-update`, `kernel status|set` and `launcher status|install [--persist]|remove` ([full-mode.md](full-mode.md) section 3). After the slot write and before the switch the host runs `launcher install --persist` (skipped with `OMK_STOCK_LAUNCHER=0`).
6. Updates ([update.md](update.md)): an update payload is the tree `device/omk-tree.sh` lays out (`share/` = `rootfs/` with `branding/` and `apps/`, also `share/stock/`, used by light mode only: its reMarkable-side files, that is the launcher, `omk-chroot.sh`, `omk-common.sh`, `omk-light.sh`, `omk-light-refresh.sh` and the panel bridge; `device/omk-apply.sh`, `full/` = the overlay, the slot library, `install-full.sh`, `kernel-pin.env`, `units.env`) plus `update.env` (`VERSION`, `SHA`, `BRANCH`), `changelog.txt` and `SHA256SUMS` (every other file), as one `.tar.gz`. A computer copies it to `/var/lib/omarkable/update/incoming/` inside the root (light mode: under `/home/root/omarkable/root`) and runs the root's updater on it, `omarkable-update update --from FILE --yes` (light mode inside the chroot through `omk-chroot run`; on a tablet without the updater yet, the copy in the payload, `share/bin/omarkable-update`). On the tablet, `omarkable update --from FILE` (full mode: `/usr/local/bin/omarkable`; light mode: the launcher `/home/root/omarkable/bin/omarkable`) does the same. The tablet applies it with that tree's `omk-apply.sh`, the same applier as the dev loop. In light mode `omk-light-refresh.sh` then replaces each of `bin/omarkable`, `bin/omk-chroot`, `lib/omk-common.sh`, `lib/omk-light.sh` and `payload/bridge/dist/aarch64/omarkable-panel` under `/home/root/omarkable` that differs from its copy in the root's `share/stock/` (the computer's push and the dev loop after the apply, the launcher after its `update` and before every `start`). The updater's own files: `/var/lib/omarkable/update/` (`settings.env`: `OMK_UPDATE_CHANNEL`, `OMK_UPDATE_AUTO`, `OMK_UPDATE_REPO`, `OMK_SYSTEM_CHANNEL`; `state.env`: installed, previous, last check; `rollback/`; `repo/`, the partial clone; `history.log`). It never writes `/home/omk`.
5. Uninstall: `./uninstall-omarchy.sh` runs `sh /home/root/omarkable/payload/device/uninstall-light.sh` (stops the session, removes `/home/root/omarkable`, leaves the stock OS untouched) and, for `--full`, `install-full.sh uninstall` ([recovery.md](recovery.md)).

## Session (rootfs + bridge)

- Compositor: sway in the root, headless backend, pixman renderer. Hyprland needs OpenGL ES 3.0 and has no software renderer; the GPU is an ES 2.0 core (Vivante GC600). reMarkable's kernel keeps it off; in full mode omarkable's `omarkable-gpu` kernel turns it on (Settings > Graphics acceleration), but sway stays on pixman by default because GLES2 measured slower for the panel ([hardware.md](hardware.md) section 2.3).
- Input: libinput on the tablet's evdev devices (Type Folio keyboard, touch, pen) through the compositor's libinput backend. Light mode binds the stock `/run/udev` read-only into the root, puts the palm rejection rule into the stock side's `/run/udev/rules.d` for the session, and starts sway with the stock input group's gid so the gesture helper can read the evdev nodes ([rootfs.md](rootfs.md), "Light mode beside the stock OS"). Full mode runs its own udev with the root's rule.
- Panel: `bridge/` reads frames and damage from the compositor's Wayland socket (wlr-screencopy) and pushes them to the reMarkable engine with a refresh mode per update (fast mono while typing, the Pen waveform while the pen writes, quality gray or color when idle, full refresh on demand). It takes only `XRGB8888`/`ARGB8888` shm frames.
- First run: a full-screen TUI wizard asks for a 6-digit PIN (or a passphrase, or no PIN for now), the shortcut style (Mac or PC, and the Super key in PC style), the keyboard layout, the writing hand and the time zone, then offers a tour; answers go to `state/` through `omarkable-firstrun-root` ([firstrun.md](firstrun.md)).

## Run-time interfaces inside the session

All under the session user's `$XDG_RUNTIME_DIR` (`/run/user/1000` in the root) unless named otherwise.

| Path | Written by | Read by | What |
| --- | --- | --- | --- |
| `omarkable-panel.ctl` | `omarkable-display`, key bindings, tests | the bridge | control FIFO: `full`, refresh policy, `idle-ms`/`max-age-ms`/`full-after`, `zones`, `wallpaper`, `covers`, `overlay`, `pen ...`, `rotate`, `hold`/`release` ([bridge.md](bridge.md), "Control FIFO") |
| `omarkable-panel.status` | the bridge | `omarkable-display`, the gesture helper, tests | rotation, policy, timings, zones, wallpaper, covers, pen numbers |
| `omarkable-pen.active` | the bridge | `omarkable-display` | exists while the pen is near or writing; rotation waits for it to go |
| `omarkable-display.sock`, `omarkable-display.json` | `omarkable-display` | the bar, Settings, sway bindings | display and power commands; the current state |
| `omarkable-menu.zone` | the shell's `ShellOverlay.qml` | `omarkable-display` | the Omarchy menu card's column, sent to the bridge as `overlay` while a layer surface holds the keyboard ([pen.md](pen.md), "The menu's overlay zone") |
| `omarkable-grid.sock` | the app grid's clients | the resident grid | which page to show: one line of printable UTF-8, at most 64 bytes, sent within 2 s; anything else gets `no` and a log line, and never stops the grid answering |
| `state/requests/poweroff`, `state/requests/reboot` | `omarkable-settings-root` | the light-mode launcher's poststop | power off or reboot instead of returning to the stock UI |

## Top bar and branding

- The bar is upstream's Omarchy Shell bar with omarkable's tablet profile (`~/.config/omarchy/shell.json`, [rootfs.md](rootfs.md), "Omarchy Shell"): left the Omarchy menu, an Apps button and workspaces 1 to 5, always shown; center the clock and weather; right the tray, LocalSend, Wi-Fi, front light, tablet battery (`max1726x_battery`), pen battery (`elants-marker-battery`) and a Settings button. waybar with the omarkable mark and wordmark is the fallback (`OMK_SHELL=waybar`).
- E-ink rules for the bar: no animations, no blinking, update intervals of a minute or more except the clock and workspaces, black on white (color only where it carries meaning on the Gallery 3 panel, and only where the user's Color ticks put it).
- The lock and first-run screens show the large mark and wordmark from the branding style's `lockscreen_*` roles in `branding/dist/styles.json`; the e-ink themes repaint the accent parts in the theme's accent.
