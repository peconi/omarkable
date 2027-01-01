# Development on your own tablet

How to test new versions of omarkable on your own Paper Pro without losing your own setup each time. The dev loop itself (`tools/dev.sh tablet`, `device/omk-sync.sh`) is in [AGENTS.md](../AGENTS.md) ("Dev loop on a real tablet").

## Deploying over Wi-Fi (the dev loop off the cable)

`device/omk-sync.sh` reaches the tablet with plain `ssh` (by default the USB address `10.11.99.1`, or the alias in `--host` / `$OMK_SYNC_HOST`, usually `omk-full`). When the tablet is off the cable, give the route for that one command; never put an ssh wrapper on PATH, which leaks into the shell and reroutes every other ssh there.

| Option | Env (one command) | What every ssh call of the run gets |
| --- | --- | --- |
| `--wifi` | | `--ssh-config` from `git config omarkable.sshConfig`, `--hostname omarkable.local`, `--host omk-full`, each only where not given; with no config set it is refused (exit 2) |
| `--ssh-config FILE` | `OMK_SYNC_SSH_CONFIG=FILE` | `ssh -F FILE`; a FILE that is not there is refused (exit 2) before any ssh runs |
| `--hostname NAME` | `OMK_SYNC_HOSTNAME=NAME` | `ssh -o HostName=NAME` (the tablet's mDNS name or its Wi-Fi address) |

```sh
git config omarkable.sshConfig /path/to/the/private/ssh/hosts.conf   # once per clone (worktrees share it)
device/omk-sync.sh --wifi --dry-run     # read the changed: list
device/omk-sync.sh --wifi
tools/dev.sh tablet --wifi              # passes it on to both runs
```

The setting lives in the clone's `.git/config`, outside the tree, and only `--wifi` reads it: a run without it is unchanged. The alias stays `omk-full`: only its address changes, so its `HostKeyAlias omk-full`, its own known_hosts file and `StrictHostKeyChecking yes` still apply, and any other device that answers at that name (or at `10.11.99.1`) is refused. Every ssh call goes through one function (`rssh`): the mode check, the tree push, the apply and, in light mode, the reMarkable-side refresh and the session restart. Tested by `bash tests/host/run.sh omk_sync_route` (a fake ssh records each call's arguments).

## Developer switches (OMK_FEAT_*)

A feature that changes what the panel or the pen does is built behind its own switch, `OMK_FEAT_<NAME>=on|off` in the session's `state/session.conf`, so each one can be turned on or off alone and measured against the battery and latency baseline (a breakage then points at one switch). They are not Settings choices: developers measure with them, off is the kill switch, and users may change a default from a terminal too (the owner's word of 2026-12-31: an experiment and tinkerer project ships the best defaults and settings, and users can change things from the command line); the user guide lists them in docs/guide/display-and-power.md, "Change it from the command line". `feature list` shows each switch's state, its key, its default and whether it was changed (a line equal to the default is no change).

`draw-once`, `flash-on-view`, `direct-ink`, `osk-dark`, `osk-compact`, `osk-layout`, `osk-shortcuts`, `osk-longpress` and `osk-overlay` are on by default (each one first turned on alone on the owner's tablet and measured: draw-once took reading from 2.53 W to 1.29 W and the grid's settle from 9.0 s to 3.7 s, direct ink the pen's ink from 75 ms to 0.4 ms): no line = on, and only an explicit `OMK_FEAT_<NAME>=off` keeps one off (the owner's ruling of 2026-12-31, defaultson: a missing line is on, so every updated tablet gets them with the update, whose `session.conf` has no such line, and a switch someone turned off on purpose stays off). `slumber` and `color-ink-final` stay off unless a line says on. The default lives in one place, `DEFAULT_ON` in `omarkable-display` (its `feature_on` serves the status, `feature list`, direct ink and the bridge's `feature` lines, sent at every bridge start because the bridge reads no `session.conf` and starts with its switches off), plus the same rule in `omarkable-osk`'s `feat` for the six keyboard switches; the installers write no switch line into a new `session.conf`, and the battery bench records the daemon's list with the file's lines on top. Tested by `device/tests/test-display.py` NewInstallSwitches (both installers' new file, an updated tablet's file, an explicit off, the bridge lines, the status and the keyboard's arguments).

| switch | no line |
| --- | --- |
| `draw-once`, `flash-on-view`, `direct-ink` | on |
| `osk-dark`, `osk-compact`, `osk-layout`, `osk-shortcuts`, `osk-longpress`, `osk-overlay` | on |
| `color-ink-final`, `slumber`, `launch-boost`, `kblight-sleep-off`, `bt-sleep-closed` | off |

What each one changes (`OMK_FEAT_<NAME>`):

| Switch | What it changes |
| --- | --- |
| `OMK_FEAT_DRAW_ONCE` | One-off changes (a menu, a new window, a dialog, a page turned by a tap or a paging key, a status row) are drawn once in their final gray or color mode instead of a fast black-and-white pass first; the fast pass stays while the pen writes, a finger is down or the same spot keeps changing, and for 0.3 s after that. One-off changes wait for the screen to be quiet (about 50 ms) first. |
| `OMK_FEAT_FLASH_ON_VIEW` | The full refresh comes about 0.6 s after a view change the user caused (a window opened or closed, a workspace switch, the unlock, within 3 s of a tap, the pen or a key), at most one every 3 s, never under a finger or the pen; the automatic full refresh at a quiet moment is off. |
| `OMK_FEAT_COLOR_INK_FINAL` | Color pen strokes drawn in their color at once with the engine's color-ink pen path, instead of black first and their color 1 to 3 s after the pen lifts. |
| `OMK_FEAT_DIRECT_INK` | In Xournal++ provisional ink from the pen's own reports inside the page (docs/bridge.md, "Direct ink"). |
| `OMK_FEAT_OSK_DARK`, `OMK_FEAT_OSK_COMPACT`, `OMK_FEAT_OSK_LAYOUT`, `OMK_FEAT_OSK_SHORTCUTS`, `OMK_FEAT_OSK_LONGPRESS`, `OMK_FEAT_OSK_OVERLAY` | The on-screen keyboard as on the reMarkable (the keyboard table below). |
| `OMK_FEAT_SLUMBER` | Suspend on a still reading page (docs/slumber.md), read by its own root service `omarkable-slumber.service`. |
| `OMK_FEAT_LAUNCH_BOOST` | The memory bus held at full speed for 1.5 to 3 s while the app grid, Settings, a menu or an app opens ("Launch boost" below), read by its own root service `omarkable-launchboost.service` at every request. |
| `OMK_FEAT_KBLIGHT_SLEEP_OFF` | The Type Folio's key light 0 for each sleep and its level back at the wake ("Key light off for a sleep" below), read by the display daemon at each sleep. |
| `OMK_FEAT_BT_SLEEP_CLOSED` | The Bluetooth core put to sleep while Bluetooth is off or blocked ("Bluetooth core asleep while closed" below): the kernel's own switch, written by the root helper; only omarkable kernel omk9 and later have it. |

Without a running session, `feature on` and `feature off` only save the choice; the next session starts with it.

```
omarkable-display feature list              # every switch, on or off, with its key
omarkable-display feature on direct-ink     # NAME as listed, or its key (OMK_FEAT_DIRECT_INK)
omarkable-display feature off direct-ink
```

The root helper (`omarkable-settings-root set`) takes any `OMK_FEAT_<NAME>` with `on` or `off` only. The battery bench records the switches it found in each run's `meta.json` (`features`). Switches today: `direct-ink` (docs/bridge.md, "Direct ink"). The on-screen keyboard's (`omarkable-osk` reads them when wvkbd starts; flipping one, or a new Interface size while `osk-dark` or `osk-compact` is on, restarts the keyboard, shown again if it was shown; stock reMarkable's own keyboard is the model: black, 13 mm rows, alternates only on a 300 ms long press, an action bar with Tab, Undo, Redo and a hide key):

| switch | on | off |
| --- | --- | --- |
| `osk-dark` | stock reMarkable's colors (black keys, white glyphs, a pressed key white with a black glyph), bold glyphs of stock's size (a 40 px em on the panel at every Interface size), no antialiasing (wvkbd alone gets `rootfs/wvkbd/fonts-mono.conf` as its `FONTCONFIG_FILE`); the X inverted | the white keyboard |
| `osk-compact` | heights fixed on the panel: 560 px (62 mm, 26 %) portrait, 440 px (49 mm, 27 %) landscape at every Interface size (`-H`/`-L` = physical / `OMK_SCALE`: 373/293, 320/251, 280/220) | 980 / 735 px at Medium (45 %) |
| `osk-layout` | `wvkbd-omarkable`, omarkable's own layout (`rootfs/wvkbd/layout.omarkable.h`): Super next to Space, no Compose key on the letters, a shortcut row (portrait, 5 rows) or side columns (landscape, 4 rows), symbols and F keys on two `123` pages; falls back to `wvkbd-mobintl` when the binary is missing | `wvkbd-mobintl` |
| `osk-shortcuts` | with `osk-layout`: sway binds the row's keys at run time (`omarkable-osk keys`, again at every reload through `exec_always`) to `omarkable-key` (Undo, Redo, Cut, Select all as Ctrl chords in GUI apps and nothing in terminals; Copy and Paste as Ctrl+Insert / Shift+Insert everywhere), and the row's Hide key (on release) replaces the X (`omarkable-osk.geom` says `"dismiss": false`) | the keys reach the app as plain Undo, Redo, XF86Copy, ... keys; the X |
| `osk-longpress` | stock's long press (`--longpress 300`, wvkbd patch 0001): a key with alternates types on release; held 300 ms it shows its alternates (`osk-layout`'s letters carry them), the next tap types one and the letters come back; Shift held 300 ms is Caps Lock; keys without alternates type on press as before | every key types on press, accents only through the Compose key (`wvkbd-mobintl`) |
| `osk-overlay` | in the apps of `OMK_OSK_OVERLAY_APPS` (session.conf, app ids or a part of one, spaces or commas; default `koreader xournalpp omaview`) the keyboard lies over the window instead of shrinking it (the input-method helper runs `omarkable-osk show --overlay`, which sends SIGRTMIN+2 before it shows; every other show sends SIGRTMIN+1, the height reserved again; wvkbd patch 0002); KOReader's own keyboard is not turned on: ours floats over its page | the keyboard always reserves its height (the windows shrink) |

With every keyboard switch off wvkbd gets exactly the arguments of before (`device/tests/test-gestures.py` OskRework, OskPatches). `osk-longpress` and `osk-overlay` act only when the build's list `/usr/local/lib/omarkable/wvkbd-patches` names their patch: a wvkbd without it rejects `--longpress` and dies on SIGRTMIN+1/+2. The patches are omarkable's TEMPORARY changes to exactly wvkbd 0.21.1 (owner-approved 2026-12-30, `rootfs/wvkbd/patches/0.21.1`, GPL-3.0 like wvkbd, NOTICE): `build-wvkbd.sh` applies the folder of the pinned version only, so the next wvkbd pin builds wvkbd unchanged and the switches go quiet; worth offering upstream as pull requests (wvkbd has no long press and no run-time exclusive-zone switch). Tests: `rootfs/wvkbd/tests/test-patches.sh TARBALL` in an Arch root with the build tools and sway (the long press through `tests/lp-test.c`, wvkbd's own key handling with its Wayland calls wrapped: a tap types the base key on release, a 300 ms hold opens the alternates and the next tap types one and returns, Shift held is Caps Lock, keys without alternates have no long press; the overlay in a headless sway; the drop rule). A flipped switch restarts the keyboard only after the root helper wrote it (at most 5 s), so the restart reads the new switch. `setup-chroot.sh` builds both wvkbd programs from the pinned tarball (`rootfs/wvkbd/build-wvkbd.sh`, with the patches), and again when the layout files or the patches change. The configs-only update path does not compile, so the same build also ships prebuilt (`packages/wvkbd-omarkable`, pinned by sha256 in `rootfs/config/wvkbd-pkg.env`): `omarkable-wvkbd-pkg apply` (the update's step 3c; also `setup-chroot.sh` before it compiles) installs it when a program is missing, when the installed build is of other layout files or patches, or when the pin moved past the package it installed, keeps the files it replaces (`omarkable-wvkbd-pkg rollback`, then `enable`), refuses a wrong sha256, any other file in the package and a program that does not start on the tablet, and restarts the keyboard on the update's reload; a build from source of the same files is left alone. A change of the layout files, the patches or the wvkbd pin therefore needs a rebuilt package: `device/tests/test-wvkbd-pkg.sh` fails until the pin's stamp matches `rootfs/wvkbd`, and `packages/wvkbd-omarkable/README.md` has the FireFly build and the publish step. Until then an updated tablet keeps its keyboard as it is (the stale package is not installed).

### Launch boost (`launch-boost`, off until measured on battery)

Why: on battery nothing holds the memory bus while the panel is still, so it idles at 100 MT/s, about 17 times slower memory than its 3000 MT/s (docs/hardware.md, section 8.3). omarkable's kernel raises it for a second on every input event, but an open started by a program (`swaymsg exec`, the grid's client, a menu row, a key binding's command) is no input event, so everything before the first frame (Python's start, GTK's layout and draw, sway's composite, the screen copy) runs at the low speed: the grid took 3.3 to 7.4 s and Settings 3.8 to 12.8 s to their first frame on battery against 0.43 and 0.94 s on the cable. Once the panel updates, its display controller holds the bus itself.

What it does: `rootfs/bin/omarkable-launchboost` runs as root (`omarkable-launchboost.service`, full mode only, skipped where the kernel has no `/sys/devices/platform/busfreq/enable`). The kernel has no devfreq device for the bus, only busfreq's `enable` switch, so a boost writes 0 there (the bus held at High) and 1 back when its time is up. The launchers ask by one non-blocking write to its FIFO `/run/omarkable/launchboost` (owned by the session user, mode 0600); nothing waits for it, and nothing happens when the service is not there:

| who asks | how long |
| --- | --- |
| `omarkable-grid apps` (the bar, a gesture, a key, `swaymsg exec`) | 1.5 s |
| `omarkable-grid settings [TAB]` and the tab pages, the grid's Settings tile | 2.5 s |
| an app started from the grid, or through the `uwsm-app` shim (Omarchy's menu rows and key bindings) | 3 s |
| the `omarchy-shell` shim on a call that opens something (menus, panels; never while locked), the system menu | 1.5 s |

Rules: the service reads `OMK_FEAT_LAUNCH_BOOST` in `session.conf` at every request (off = nothing at all). Requests do not stack: each moves the end to the latest of the old end and now plus its time (100 to 5000 ms). One hold lasts at most 10 s however often it is renewed, then no boost for 2 s. It takes only a 1 it finds, so a 0 someone else wrote (`perf-tablet.py --bus high`, `tools/bench/busfreq/`) is never taken over or put back. Time is the boot clock (`/proc/uptime`, which counts a suspend), read at least every 250 ms while it holds, so a boost never outlives a sleep; the suspend path (`omarkable-settings-root suspend`) also lets go right before it writes `/sys/power/state` (`release --sleep`, which refuses boosts until `awake` after the wake, or 120 s), and the unit's stop (a crash too) puts the bus back (`ExecStopPost=... release`). `omarkable-launchboost status` prints the switch, whether it holds and the switch's value. Cost: about 0.46 W more while held (docs/hardware.md, the bus alone), so about 0.7 to 1.4 J per open. Tested by `device/tests/test-launchboost.sh` (fake busfreq and boot clock).

The measurement before it may become a default (battery only: the cable holds the bus High anyway, so on the cable both runs are the same). Full mode, the cable out (each run's `launch-conditions` line must say `charger_online` 0 and `usb_udc` not configured), the power profile as found, `python3 tools/bench/perf/perf-host.py push`, then as root on the tablet from `/var/tmp/omk-bench`:

```
omarkable-launchboost status                                   # switch=off held=no enable=1 (the service is up)
python3 perf-tablet.py launch grid --runs 5 --warmup           # off
python3 perf-tablet.py launch settings --runs 5 --warmup
python3 perf-tablet.py launch koreader --runs 5 --warmup
su omk -c 'XDG_RUNTIME_DIR=/run/user/1000 omarkable-display feature on launch-boost'
python3 perf-tablet.py launch grid --runs 5 --warmup           # on
python3 perf-tablet.py launch settings --runs 5 --warmup
python3 perf-tablet.py launch koreader --runs 5 --warmup
su omk -c 'XDG_RUNTIME_DIR=/run/user/1000 omarkable-display feature off launch-boost'
python3 perf-tablet.py launch grid --runs 2 --warmup           # off again: the drift check
omarkable-launchboost status                                   # held=no enable=1
```

Compare the median `first_frame` of each set and `bus_low_share_to_first` (near 1.0 off, near 0 on for the grid and Settings). `perf-tablet.py launch koreader` asks for the same 3 s an app tile asks before its `swaymsg exec` (taken only with the switch on). It may become a default when the grid's and Settings' first frame fall at least by half with no failed unit and nothing left held; the durations then follow the measured first frames on the bus at High (expected about 0.45 to 0.55 s for the grid and 1.0 to 1.2 s for Settings).


### Key light off for a sleep (`kblight-sleep-off`, off until measured) and the sleep gap hooks

Why: the omarkable sleep drew 89 mW against stock's about 10 mW average (claude research SLEEPGAP.md, lane sleepgap). The ranked suspects are the IW612's Bluetooth core left awake while Bluetooth is soft-blocked and Wake on LAN keeps the chip powered (20 to 35 mW by the data sheet), the Wi-Fi association for Wake on LAN (7 to 22 mW) and, small, the Type Folio's key light, which the kernel never switches off for a suspend (its backlight ops have no suspend hook).

`kblight-sleep-off`: the display daemon keeps the key light's level (`rm_keyboard_backlight`, 0 to 255) in the runtime folder (`omarkable-kblight-sleep`, so a daemon stopped during the sleep leaves it for the next one) and writes 0 together with the front light at the start of each sleep; the wake that ends the sleep puts that level back, a dark wake keeps it 0. Off: the key light is never read or written by the sleep (today's behavior).

The bench hooks: root-owned files on the `/run` tmpfs, read by the sleep path only while they exist, each doing one thing for that sleep and put back at its wake. A file that is not root's, not a regular file or holds another word is ignored. `tools/bench/battery` writes them for a sleep phase (`bt=`, `wakenet=`, `kblight=`) and removes them after it; not for daily use.

| file | words | what the sleep does |
| --- | --- | --- |
| `/run/omarkable/dev-bt-sleep` | `product`, `up` | `up`: with Wake on LAN armed and Bluetooth soft-blocked, `omarkable-settings-root suspend` unblocks it and runs `btmgmt power on` right before the sleep, so btnxpuart's own suspend step puts the core to sleep; the soft block is written back at the wake (the answer's `bt_sleep` says what it did). Bluetooth he has on, or a sleep without Wake on LAN, is left alone. The radio is on for the sleep and may reconnect a paired device |
| `/run/omarkable/dev-wakenet-sleep` | `product`, `off` | `off`: the display daemon does not arm Wake on LAN for that sleep (the setting stays On), so the root helper unloads both radio drivers (stock's deep sleep) |
| `/run/omarkable/dev-kblight-sleep` | `product`, `0` | `0`: the key light 0 for that sleep, as `kblight-sleep-off` does for every sleep |

The measurement: `tools/bench/battery/plans/sleepgap.plan` (docs/battery-tests.md, "Sleep gap"). Tested by `device/tests/test-power-quickwins.py` (RadiosAroundTheSleep, the Bluetooth hook), `device/tests/test-display.py` SleepGapHooks and `tools/bench/battery/tests/test_battbench.py`.

### Bluetooth core asleep while closed (`bt-sleep-closed`, off until measured)

Why: with Bluetooth blocked (Saver, or Bluetooth off) the IW612's Bluetooth core stayed awake through every Wake-on-LAN sleep: btnxpuart sends a last command when it closes the controller, which wakes the core, and its power save then returns early for a closed controller, so the device-wakeup GPIO never asks the core to sleep again (SLEEPGAP.md, lanes sleepgap2 and btsleep; 20 to 35 mW by the data sheet). omarkable kernel v6.12.49-omk9 (kernel patch 0012) adds the btnxpuart parameter `omk_sleep_closed`: with `Y` a closed controller is put to sleep at the close (kernel log `Entering ps_state = 0x01 (closed)`), and one closed while it was `N` at the next system sleep; the next power on wakes it first (`0x00 (open)`). The kernel's default is `N`, today's behavior.

`omarkable-display feature on|off bt-sleep-closed` asks the root helper (`omarkable-settings-root bt-sleep-closed on|off|status`), which:

- writes `Y` or `N` to `/sys/module/btnxpuart/parameters/omk_sleep_closed` when the loaded module has it (a core closed already goes to sleep at the next sleep);
- writes or removes `/etc/modprobe.d/omarkable-bt-sleep-closed.conf` (`options btnxpuart omk_sleep_closed=1`), so every load of the module takes it: the boot, and the reload after a sleep without Wake on LAN (that sleep unloads the driver);
- saves `OMK_FEAT_BT_SLEEP_CLOSED` in `session.conf` (no line = off) and prints one status line.

On a kernel without the parameter (omk8 and older: the module's parameter file is missing and `modinfo -F parm btnxpuart` does not name it) nothing changes and the status line says `not in this kernel`; `off` still removes a boot line an omk9 boot left. `feature list` shows the running kernel's value in front of the description: `[kernel: omk_sleep_closed=Y]`, `[not in this kernel]` or `[btnxpuart not loaded]`. Bluetooth he has on is not affected: an open controller keeps the driver's own power save.

The measurement: `tools/bench/battery/plans/btclosed.plan` (the runner's `btclosed=0|1`, docs/battery-tests.md, "Bluetooth core asleep while closed"). It may become a default when the pair shows the drop and three Bluetooth on/off cycles with the switch on all power on. Tested by `device/tests/test-display.py` BtSleepClosedSwitch and `tools/bench/battery/tests/test_battbench.py`.

## Keep your pairings between test installs

`tools/dev/devstate.sh` is a developer tool, not a product feature. A release test starts from a clean install and stays clean: nothing is ever restored unless you ask. While you develop, it keeps your own Bluetooth pairings, Wi-Fi networks, reMarkable cloud pairing, files and (optionally) session settings on your computer, so a reinstall does not mean pairing and adding everything again. It works with full mode. VERIFIED on a Paper Pro in full mode on 2026-12-28: a save converted from a backup and a `restore --dry-run` against the tablet (host tests: `bash tests/host/test-devstate.sh`). Restored onto a fresh public v1.0.3 install on 2026-12-28 (2 pairings, rmsync, Documents, KOReader, settings: refresh Calm, bar Solid, color on the wallpaper) in 48 s with no step by hand; that tablet had no drive yet, so its Drive files went into a plain folder, which the restore now refuses.

A developer tool, not a product feature. A release test starts from a clean install and stays that way; in dev, `tools/dev/devstate.sh` keeps your own Bluetooth pairings, Wi-Fi networks, reMarkable cloud pairing, files and (optionally) session settings on your computer, so a reinstall does not mean pairing and adding everything again. Full mode only.

1. `tools/dev/devstate.sh save --host omk-full --only dev` (the narrow set; without `--only` save takes everything, below) copies Bluetooth (`/var/lib/bluetooth`: the adapter and its paired devices with their link keys), Wi-Fi (iwd's network files in `/var/lib/iwd`), rmsync (the cloud pairing in `~omk/.config/omarkable/rmsync`, not the mirror) and files (`~omk/Documents`, `~omk/Drive`, KOReader's settings and reading positions without its cache) into `~/.config/omarkable/devstate/<UTC time>/`. `--only bluetooth,wifi,rmsync,files,settings` picks parts; settings (session.conf, the theme, the wallpaper picks) are saved only when named. `--name NAME` names the set; `--from-root DIR` saves from an unpacked backup laid out like the tablet's `/`. Expected last line: `devstate: saved: <folder>`.
2. `tools/dev/devstate.sh list` shows each set with names and counts only (devices, networks, file counts, theme): never a key, passphrase or token.
3. `tools/dev/devstate.sh restore [SET] --host omk-full` (default: the newest set; Bluetooth, Wi-Fi and rmsync) shows what would change, then asks before it writes (`--dry-run` stops there, `--yes` skips the question). It stops bluetoothd, puts the pairings back (root, 0700 and 0600) and starts it again; writes the Wi-Fi files (0600; iwd loads them from `/var/lib/iwd` by itself, no restart); puts the cloud pairing back for `omk` and prints `omarkable-rmsync status` with anything token-like redacted. Files and settings come back only with `--only`: files owned by `omk`, settings only through the product's own commands (`omarkable-theme`, `omarkable-display`) in the running session; the keyboard style, which has no setter without the PIN, is only reported (`omarkable-firstrun --reconfigure`). Settings go in an order where none undoes another: the power profile before the refresh level (a profile sets its own level), the color ticks before the theme (a tick that turns all color off or on switches the theme's variant), the background last. The Drive is exFAT (no owners, no modes): its files come back with their content and times, and a copy that only failed to keep owners there counts as done once every file matches. A fresh install has no drive yet (`omarkable-usbmode status`: `drive: none`): the Drive's files are then refused, the other folders still come back, until the drive is made once (`omarkable-usbmode drive`, or Settings > USB > Drive), because the drive mounts over `~/Drive` and would hide a plain folder there. Each folder and each part reports its own result; a failure skips none of the others and fails the run at the end (`devstate: N part(s) failed`). Expected last line: `devstate: restored: <parts>`. The Drive never carries what a Mac writes onto a drive it mounts (`.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.TemporaryItems`, `.DS_Store`, `._*`): save leaves it out, restore skips it in older sets, and a Drive that holds only that counts as empty (nothing to restore, so no drive is needed). The `keys` part (in save and restore by default) carries the owner's own SSH public keys: save records each key's name and fingerprint (never a key body), restore checks each against the file on this computer (a key that changed since the save is reported and not added) and adds it with `install-omarchy.sh --add-key FILE`, the first one with `--yes` so the lock screen's Forgot PIN? help names it, the others without the naming. The list is `OMK_DEVSTATE_KEYS` (comma separated `.pub` files, `~/` allowed), by default `~/.ssh/id_ed25519.pub` and `~/.ssh/id_rsa.pub` when present; never all of `~/.ssh`, so other projects' automation and deploy keys stay off the tablet. A set saved before this part gets this computer's list. `OMK_DEVSTATE_KEY` names the installer's `--key` when the ssh config does not give the host exactly one key. The installer takes an RSA key named by file whatever its size (the tablet's sshd takes 1024 bits and up); only its own offer of the keys it finds in `~/.ssh` skips RSA under 3072 bits.
4. Pairings belong to the Bluetooth adapter's address: a set saved on another tablet is refused (exit 4) unless `--force-adapter`, which moves them onto this tablet's adapter (the devices may still need pairing again).

The sets hold secrets (link keys, Wi-Fi passphrases, the cloud token): folders 0700, files 0600, refused inside a git repository (`OMK_DEVSTATE_DIR` moves the store). Never copy a set into the repository, an issue or a log. Exit codes: 0 done, 1 failed, 2 usage, 3 no full-mode tablet, 4 another adapter. Tested by `bash tests/host/test-devstate.sh`.

### Everything: the whole user state of the tablet

`tools/dev/devstate.sh save --host omk-full --name NAME` (no `--only`) saves everything a wipe and reinstall would take, so a test can put back exactly what the owner had. The lists live in one place, `ROOTS` and `EXCLUDE` in `tools/dev/devstate_all.py`, each line with its reason:

- the session user's whole home: every dotfile and every app's data (1Password, gurk/Signal, Brave, KOReader, Xournal++, nvim, shell history, `~/.ssh`, `~/.config/omarkable` with the rmsync pairing and state, `~/Documents`, the Drive's files when a drive is mounted);
- the system side: Wi-Fi (`/var/lib/iwd`, passphrases included), Bluetooth (`/var/lib/bluetooth`), Tailscale (`/var/lib/tailscale`), `/var/lib/omarkable/state` (session.conf and every omarkable setting, `pin.hash`, `lock.failures`, `pin.reset`, `pin.hash.undo`, `firstrun.done`, logs), the PIN's sudo rule (`/etc/sudoers.d/20-omarkable-firstrun`), the session user's `/etc/shadow` line (opaque), hostname, time zone, locale, console keymap, printers (`/etc/cups`), root's `authorized_keys`;
- never: rebuildable caches (`~/.cache`, Chromium and Electron caches under `~/.config/*/`, KOReader's render cache), what a Mac writes onto the Drive, the drive image itself (its files come through the mounted Drive), sockets and fifos, and the installed apps under `/opt` and the bind-mounted app folders (a reinstall brings them).

A set is content addressed: `files.jsonl` (one line per path: type, mode, owner, size, mtime, sha256 or link target), `objects/ab/<sha256>` (0600) and `manifest`. Every file's sha256 is taken on the tablet while it is read and checked against the copy on arrival; the set is kept only after the manifest checks out. A save sends only the files whose size or mtime changed since the previous everything set and hard-links the rest from it (each set stands alone; deleting one frees only its own files; every object it links is rehashed first, and a damaged or missing one is fetched from the tablet again), and prints its time, with a SLOW line when it took more than three times the previous one (`--full`: no previous set). On the owner's tablet (2026-12-29, over the cable): 12372 files, 681.5 MB, 33.8 s the first time; 1 file sent and 7.8 s the next. `tools/dev/devstate.sh verify SET` rehashes every object against the manifest. A set's name is letters, digits, `.`, `_` and `-`, never a path; a dropped connection mid-save keeps nothing ("the transfer was interrupted").

`tools/dev/devstate.sh restore SET --host omk-full` puts all of it back with its modes and owners: a dry run first (`--dry-run` stops there), then a question (`--yes` skips it). bluetoothd, tailscaled and cups are stopped while their state is written and started again; files the set does not have are left alone. Afterwards every entry is checked against the manifest (sha256, mode, owner, link target). Restart the session (or reboot) so running apps read their restored files. A set saved from another tablet (its serial, as a hash) is refused with exit 4 unless `--force`. Pairings belong to the Bluetooth adapter's address here too: when the tablet's adapter differs from the set's, the restore is refused (exit 4) unless `--force-adapter`, which moves the paired devices onto this tablet's one adapter and keeps its own adapter settings. Before the first write every object the restore sends is checked (a damaged set writes nothing); the set streams while the tablet answers, so any number of files goes through; a service that does not stop or start within 60 s is named and the restore fails; a dropped connection is reported as interrupted with the files the tablet confirmed, and running the same restore again writes only what still differs.

### Borrowing the owner's PIN

The owner's tablet has his own PIN. Agents that need to unlock it borrow it and give it back; nobody learns his PIN:

- `tools/dev/devstate.sh pin borrow --host omk-full` saves his PIN state byte for byte into the store (`pin/borrowed/bundle.json`, 0600: `pin.hash`, `lock.failures`, `pin.reset`, `pin.hash.undo`, the PIN's sudoers rule and his `/etc/shadow` line, never printed), then sets the agents' test PIN 111111 the product's own way (`omarkable pin reset`, then the helper's `pin` command as the lock screen sets a PIN after a reset, so sudo takes it too). Refused (exit 5) while a borrowed state is saved: a second borrow never overwrites his.
- `tools/dev/devstate.sh pin return --host omk-full` puts each of those files back byte-identical (sha256 of each checked against the saved copy), which also clears any lockout the agents caused, and checks that `omarkable pin status` says a PIN is set and nothing waits. A wait is accepted only when it comes from his own lockout counter saved at the borrow, back byte-identical (it says so). Refused (exit 5) when nothing is borrowed. A borrow and a return hold a lock (`pin/.lock`; exit 5 while another runs); `bundle.json` is replaced whole, never rewritten in place. The borrowed state then moves to `pin/returned-<time>`.
- `tools/dev/devstate.sh pin --check --host omk-full` says borrowed or returned, and whether the tablet holds his saved state; it changes nothing.

`logs/pin.log` on the tablet keeps the reset and the test PIN's lines (no secrets). Tested by `bash tests/host/test-devstate-all.sh` (a fake tablet with fake owners; the everything round trip, the cache exclusions, the refusals, the PIN byte identity and the double-borrow refusal).

## Keeping saved state out of the repository

- The store is `~/.config/omarkable/devstate/` (or `OMK_DEVSTATE_DIR`), outside any checkout; `devstate.sh` refuses to save into a folder inside a git work tree.
- `.gitignore` lists `devstate/` and `*.devstate`.
- `tools/check-no-keys.sh` (run by `tools/dev.sh test` and before every commit) fails on any saved tablet state in the tree, ignored or not: a path through a `devstate/` folder or ending in `.devstate`, a set's manifest (its first line is `omarkable-devstate-set`) under any name, or an archive holding a tablet's `/var/lib/bluetooth`, `/var/lib/iwd` or rmsync pairing.
