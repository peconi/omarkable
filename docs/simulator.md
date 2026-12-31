# Session simulator (`tools/sim/`)

The omarkable session without the tablet: the real full-mode root, booted on a native arm64 Linux machine, with sway at the tablet's exact mode and scale, the real session (Omarchy Shell, the app grid, Settings, gestures, themes), a simulated panel bridge that writes e-ink-like screenshots, and input devices named and shaped like the tablet's. It exists so development, tests and regression screenshots do not wait for the one physical tablet to be awake and free.

Status: built and run on 2026-12-25 (section "Verified"). Labels: VERIFIED means run in the simulator and checked as described; DESIGN means how it is meant to work, not run yet.

Rules that stay:

- Screenshots for the website and the user guides are real captures from a tablet. The simulator's are for development, tests and regressions only.
- Nothing of reMarkable's is in the simulator: no library, no waveform, no firmware. The bridge's display engine is our own simulation (`bridge/src/engine-sim.c`), and `tools/check-no-vendor-files.sh` applies as everywhere.

## 1. What runs where

```
your computer                  a Mac (Apple silicon) or an arm64 Linux machine
tools/sim/sim.sh  --ssh-->     Lima VM "omk-sim": Debian 13 arm64, Apple's Virtualization framework (vz),
                               4 CPUs, 3 GiB, 30 GiB disk, no shared folders
                                 omk-sim-input.service   uinput: Elan touch input, Elan marker input,
                                                         rM_Keyboard, the snvs power key, the Hall sensors
                                 omk-sim-root.service    systemd-nspawn --boot of the full-mode root
                                   systemd, sshd :46622 (key login as root)
                                   omarkable-session.service  ->  full/overlay/usr/lib/omarkable/full/session,
                                     unchanged: seatd, sway (headless + libinput, HEADLESS-1 2160x1620 scale 1.75),
                                     Omarchy Shell, the grid, gestures, display daemon, the bridge (simulated engine)
                                   /var/lib/omarkable/sim  =  the VM's /var/lib/omk-sim/out:
                                     panel.png, panel.json, updates.log, interrupts, input.ctl
```

- The root is built the way the tablet's install builds it (`tools/sim/vm/omk-sim-vm.sh build-root`): the Arch Linux ARM tarball (`ArchLinuxARM-aarch64-latest.tar.gz`, md5 checked; the copy in `~/.cache/omarkable/` when the computer has it, else downloaded in the VM), `rootfs/` with `VERSION`, the branding images and `apps/` laid out as `device/install-light.sh` lays them, `full/overlay/` plus the installer's own copies as `install-full.sh prepare` lays them, then `rootfs/setup-chroot.sh` and every `apps/*/install.sh` inside it, unbooted. So it is the light root with full mode's overlay: the same software the full-mode slot is cut from (the slot leaves out what `full/slim-*.txt` lists).
- After that the dev loop keeps it current: `sim.sh sync` runs `device/omk-sync.sh --host sim` unchanged, which detects full mode and applies the checkout as on a tablet.

What the simulator changes in its root, and only there (`omk-sim-vm.sh configure`, run at every `up`):

| Change | Why |
| --- | --- |
| A drop-in `ConditionVirtualization=!container` for `omarkable-boot-ok`, `omarkable-boot-deadline` (timer and service), `omarkable-usb-gadget`, `omarkable-storage`, `omarkable-frontlight`, `omarkable-marker`, `omarkable-slumber` (it arms `/sys/power/autosleep` and wake locks; a container cannot suspend), `omarkable-bluetooth-hw`, `bluetooth`, `iwd`, `systemd-networkd` (and its socket and wait-online), `systemd-timesyncd`, `systemd-zram-setup@zram0` | they need the tablet's hardware or would manage the VM's network; a `/dev/null` mask would not last, because the dev loop copies full/overlay's unit files over `/etc/systemd/system` and enables them (seen on the first sync) |
| The masks and masked generators `install-full.sh prepare` writes (`OMK_MASK_IN_FULL`, `OMK_MASK_GENERATORS`, read from the installer) | the same system configuration as a slot; `omk-apply.sh` expects `/etc/systemd/system-generators` |
| sshd on port 46622, the simulator's public key for root, root's password field `*` | the container shares the VM's network; key logins as in full mode |
| `/usr/lib/omarkable/bin/omarkable-panel` = the simulated bridge, `/usr/lib/omarkable/vendor/lib/ld-linux-aarch64.so.1` = a link to the root's own loader, an empty `/usr/share/remarkable` | the full-mode session script checks these paths and starts the bridge through that loader; it runs unchanged. `/etc/omarkable/sim.env` (`OMK_SIM=1`) marks the root as the simulator's: `device/omk-apply.sh` (so `sim.sh sync` and the updater) keeps the simulated bridge there instead of installing the tablet's, and restarts nothing for it (`tools/sim/tests/test_sim.py`, SimBridge) |
| `omk-sim-interrupts.service`: the simulated engine's counter bound over `/proc/interrupts` | the session's panel-ready check, the bridge's `lcdif_frames` and frame-counting tests read the `lcdif` line there |
| `SEATD_VTBOUND=0` for the session | a container has no virtual terminals |
| `state/firstrun.done` (unless `up --firstrun`) | start on the desktop; the wizard is one flag away |
| `/etc/omarkable/sim.env` (`OMK_SIM=1`) | so a tool can tell it runs in the simulator |

On the VM side: udev rules put the five simulated devices in the root's own `input` group (as the root's udev does on the tablet in full mode) and make libinput ignore the VM's own input devices; the root's palm-rejection rule (`91-omarkable-pen-touch.rules`) is installed there, as light mode puts it on the stock side.

## 2. Use it

One-time settings, on the computer that runs `sim.sh` (`~/.config/omarkable/sim.env`, or the same names in the environment):

```sh
OMK_SIM_VM_HOST=<ssh host of the Mac that runs the VM>   # empty: this machine
OMK_SIM_LIMA_HOME=<LIMA_HOME there>                      # default ~/.lima
OMK_SIM_DISK_IMAGE=<a sparse image to attach for it>     # optional
OMK_SIM_CPUS=4
OMK_SIM_MEMORY=3                                         # GiB
```

The VM host needs Lima (`brew install lima`); nothing else, and no GUI application. On an arm64 Linux machine the same VM script runs as root without Lima (DESIGN: not run that way yet).

| Command | What it does | Expected |
| --- | --- | --- |
| `tools/sim/sim.sh up` | creates or starts the VM, pushes this checkout, builds the root once, configures and boots it, pins its host key | first time about 15 minutes (section 4), then `sim: up in N s` with N about 5 to 20 |
| `tools/sim/sim.sh sync` | `device/omk-sync.sh --host sim` (any omk-sync option after it) | the dev loop's own output, `sim: sync finished in N s (exit 0)` |
| `tools/sim/sim.sh shot NAME [--out DIR]` | waits until the simulated panel is quiet for 3 s, then saves `NAME.png` (the simulated panel) and `NAME-screen.png` (grim, the compositor image) in DIR (default `$OMK_SIM_SHOTS`, else `./sim-shots`) | two PNGs, 2160 x 1620 in landscape |
| `tools/sim/sim.sh tap X Y` / `pen tap X Y` / `pen swipe X1 Y1 X2 Y2` | `device/tests/omk-touchtap.py`, unchanged, in the simulated tablet | `touch tap at output X,Y -> raw ...` |
| `tools/sim/sim.sh pen stroke X,Y X,Y ... [--pressure P] [--eraser]` | a pen stroke through the points at 240 reports per second, pressure ramped in and out | `pen stroke through N points, M reports` |
| `tools/sim/sim.sh swipe X1 Y1 X2 Y2`, `two-finger X Y`, `long-press X Y` | finger gestures (edge swipes, the Window menu, right-click) | one line each |
| `tools/sim/sim.sh key CHORD ...`, `type TEXT` | keys on the simulated Type Folio (`super` = the reMarkable key, Super in the default PC style; `cmd` = Left Alt) | `key super+Return` |
| `tools/sim/sim.sh power`, `folio attach\|detach`, `lid open\|close` | the power key, the Type Folio coming and going (the `rM_Keyboard` device is created and removed, as the driver does), the cover's Hall sensor | |
| `tools/sim/sim.sh exec CMD ...` | a command in the live session as `omk` (Wayland, sway IPC) | for example `exec swaymsg -t get_inputs` |
| `tools/sim/sim.sh ssh [CMD]` | a root shell in the simulated tablet | |
| `tools/sim/sim.sh with CMD ...` | any host tool with `ssh sim` and `scp` resolved (a wrapper on PATH; `~/.ssh/config` untouched) | `with device/tests/omarchy-menu-audit.sh --host sim` |
| `tools/sim/sim.sh status`, `logs [N]`, `logs build` | what runs; the session's and the bridge's logs; the build's | |
| `tools/sim/sim.sh down [--vm]` | stops the simulated tablet (and the VM) | |
| `tools/sim/smoke.sh [--out DIR]` | the regression walk of section 4: the grid, Settings' four tabs, the Omarchy menu, a theme switch, two gestures, pen strokes in Xournal++, the keyboard; a screenshot pair per step; puts the theme back | 14 screenshot pairs in about 2.5 minutes |
| `tools/sim/sim.sh ssh-config` | writes `~/.config/omarkable/sim/ssh_config` (`Host sim`) | add `Include ~/.config/omarkable/sim/ssh_config` to `~/.ssh/config` and plain `ssh sim` and `device/omk-sync.sh --host sim` work too |

Coordinates are output pixels of the 2160 x 1620 landscape output (logical 1234 x 925 at scale 1.75): the bar's Apps button is at about 156,36, the Omarchy menu's logo at 66,36, Settings' gear at 2096,36. The injector aims them through the bridge's rotation (`rotate` from its status file) exactly as `omk-touchtap.py` does; `tools/sim/tests/test_sim.py` checks both agree in all four rotations.

## 3. The simulated panel

`make -C bridge sim` builds the bridge with `bridge/src/engine-sim.c` instead of reMarkable's engine (the VM builds it at every `up`; never shipped, never in `bridge/dist/`). Everything in `bridge/src/main.c` runs as on the tablet: screencopy, damage, the refresh policy, the pen fast path, color zones, the control FIFO and the status file. Only the engine's side is simulated, from what docs/bridge.md records about the real one:

- Pen, Mono and Animation updates (modes 0, 1, 2): black and white. Each change from dark to white leaves a little ghost; a quality pass clears most of it, a full refresh all of it.
- UI and Content (modes 3, 4) and the full flag: per 16 x 16 tile, four gray levels with ordered dithering, or, where a tile holds a color pixel, the panel's color states (black, white, blue, red, green, yellow) with ordered dithering. The real engine's 33 x 33 x 33 color table is reMarkable's and is not used; the result is an approximation of the look, not of the exact colors on the glass.
- The image shows paper white as a light warm gray and black as a soft black (`DIR/engine.conf`: `glass=raw` for pure values, `ghost=0` for no ghosting).
- Timing: each update logs a waveform time and LCDIF frame count from the measured numbers (Animation 0.51 s / 44 frames, UI 0.62 s / 54, Content 1.07 s / 93, a full refresh 1.10 s / 252; full-screen Animation and Content 1.62 s / 138 and 2.07 s / 177; the Pen mode is an estimate); updates that overlap in time share frames. `updates.log` has one line per update, `panel.json` the totals, and the `interrupts` file the running count.

## 4. Verified (2026-12-25)

On a Mac mini (Apple M4) on the LAN, the VM at 4 CPUs and 3 GiB, its disk on an external SSD; the computer running `sim.sh` was a MacBook. Screenshots: `sim-2026-12-25/` in the private project.

| Check | How | Result |
| --- | --- | --- |
| Root build | `sim.sh up` on an empty VM: tarball, `setup-chroot.sh`, all nine `apps/*/install.sh` | 410 to 425 s for the root (two builds; 5.4 GB), no app failed |
| From nothing to a booted, synced tablet | `limactl delete`, then `sim.sh up` and `sim.sh sync` | 660 s (below) |
| The real session | `/var/log/omarkable/session.log` | `session start (output 2160x1620 scale 1.75 rotate 90)`, `renderer pixman`, `sway up on /run/user/1000/wayland-1`, `panel ready: 297 display interrupts since the bridge started` (simulated frames through the unchanged panel-ready check) |
| Output | `swaymsg -t get_outputs` | `HEADLESS-1` 2160 x 1620, scale 1.75, logical 1234 x 925 |
| Input devices | `swaymsg -t get_inputs` | `11997:1:rM_Keyboard`, `0:0:Elan_touch_input` (touch) and `0:0:Elan_marker_input` (tablet_tool) with calibration matrix `0 1 0 -1 0 1`, the power key, the Hall sensors (switch); the VM's own devices ignored |
| Dev loop | `sim.sh sync` | `omk-sync: ... full mode`, overlay, units, `restart: none`; a second run lists only the sync stamp; 2 to 14 s |
| App grid | a finger tap on the bar's Apps button; a bottom-edge swipe | the full-screen grid with every tile (`02-app-grid`, `10-gesture-bottom-swipe-grid`) |
| Settings, all four tabs | a pen tap on the Settings tile, finger taps on the tabs | Display & power, Network (Wi-Fi shows iwd's absence: the simulator has no Wi-Fi), USB, General (`03`, `04`, `05a`, `05b`) |
| Omarchy menu | a finger tap on the logo; Appearance; Theme | the menu with the accent underline in color through the overlay zone, Appearance's rows, the eight e-ink themes with a check mark (`06`, `07`, `08`) |
| Theme switch | a tap on Kanagawa in that menu | `omarkable-theme`'s state says `kanagawa-ink`, background `1-great-wave`; the Great Wave in dithered gray, the bar strip in color (`09`) |
| Gestures | `swipe` from the bottom edge, `two-finger` | `omarkable-gestures` logged `edge bottom touch ... run` and `twotap ... run`; the grid and the Window menu opened (`10`, `11`) |
| Pen in Xournal++ | Xournal++ from the grid by pen, three `pen stroke`s at pressure 2600, 1200, 3800 | the strokes where aimed, widths following the pressure (`13`); the bridge's pen fast path took 951 Pen-mode updates |
| Keyboard | `key super+Return`, `type`, `key Return` | a foot window opened and ran the typed line (`14`) |
| Folio | `folio detach`, `folio attach` | `rM_Keyboard` gone from sway's inputs, then back |
| A device test by host name | `sim.sh with device/tests/omarchy-menu-audit.sh --host sim` | 230 rows shown, one `MISSING` (Appearance > Icons runs `icons`) |
| Memory | `ps`, `free -m` in the root | quickshell 148 MB, sway 85 MB, the grid 73 MB, the bridge 68 MB RSS; 770 MiB of 2911 used |

Timing, `sim.sh up` from a deleted VM, then `sim.sh sync` (19:06:54 to 19:17:54): 660 s in all. Creating and starting the VM (with Debian's image download), copying the cached tarball in and the VM setup 3 min 45 s, extracting the tarball 77 s, `setup-chroot.sh` 105 s, the apps 233 s (Omarchy, Omarchy Shell, Brave and the rest of `apps/defaults` 213 s of it), configuring and booting the root 5 s, the first sync 3 s. With the VM and the root in place: `sim.sh up` 5 to 20 s (it restarts a running root), `sim.sh sync` 2 to 14 s, `tools/sim/smoke.sh` (every check above, 14 screenshot pairs) 2 min 28 s. Disk: the VM's image 12 GB on the external SSD; the Mac's internal disk unchanged once Lima's image cache was pruned (`limactl prune`, 1.6 GB).

Found by the simulator on its first day, in the product (reported, not changed here): Settings > General highlights "Mac" under Shortcuts while `OMK_CMD_STYLE` is unset and the line under it describes PC (`omarkable-grid`'s `seg()` falls back to the first choice, "mac", while the default is "pc"); `rootfs/setup-chroot.sh` stops with exit 2 when `state/session.conf` does not exist (its time-zone `sed` fails under `pipefail`; every tablet has the file, a new root did not).

## 5. What still needs the tablet

| Area | Why the simulator cannot show it | Where it is tested instead |
| --- | --- | --- |
| The panel itself: waveforms, real ghosting, flashing, color on glass | reMarkable's engine and waveforms exist only on a tablet; the simulator's look is an approximation | `bridge/device/panel-test.sh`, LCDIF counts and the operator's eyes (docs/bridge.md) |
| Real pen and touch latency, the digitizer's own noise and report rate | the simulated pen reports at a scripted 240 per second on a fast VM (ink latency p50 18.5 ms in the simulator against 56 ms on the panel) | `apps/pen/tests/pen-panel.py` on the tablet |
| Suspend and wake, auto-sleep, the e-paper power IC | a container cannot suspend; `/sys` is read-only; slumber's guard (`omarkable-slumber`) is skipped | docs/rootfs.md "Display and power settings", docs/hardware.md 8.2 |
| CAAM, OP-TEE and the home on the reMarkable's data partition | no secure world, no CAAM, no eMMC; `omarkable-storage` is skipped and the home is the root's own | docs/storage.md on the tablet |
| Wi-Fi, Bluetooth, the USB gadget (network, Drive, reMarkable files), Wake on LAN | no IW61x, no UDC; the VM's NAT gives the root its network | docs/usb.md, docs/hardware.md 7 |
| Battery, front light, the accelerometer (auto-rotation from the sensor), busfreq, cpufreq profiles | no such devices; the bar shows no battery or front light, Wi-Fi shows off; `omarkable-display orient NAME` stands in for the sensor | the tablet |
| omarkable's kernel and its drivers, the boot chain, A/B slots and counters, the boot acknowledgement | the VM runs Debian's kernel; nothing boots from a slot | the kernel's boot and initramfs under QEMU's `imx8mm-evk` machine (omarkable-kernel `docs/testing.md`, "The real Image under QEMU", section 8.1), then the tablet |
| GPU (etnaviv, Graphics acceleration) | no GC600 | docs/hardware.md 2.3 |
| The full-mode slot's size budget | the simulator runs the whole light root (5.4 GB), not the slimmed slot | `install-full.sh prepare` |

## 6. Files

| Path | What |
| --- | --- |
| `tools/sim/sim.sh` | the CLI (host side; bash 3.2 and newer) |
| `tools/sim/smoke.sh` | the regression walk (section 4) |
| `tools/sim/lima/omk-sim.yaml` | the VM: Debian 13's generic arm64 image (the template's genericcloud kernel has no uinput), vz, 4 CPUs, 3 GiB, 30 GiB, no mounts |
| `tools/sim/vm/omk-sim-vm.sh` | the VM side: `setup`, `build-root`, `configure`, `start`, `stop`, `status`, `build` |
| `tools/sim/vm/omk-sim-input.py` | the uinput devices (`serve`) and the injector |
| `tools/sim/vm/omk-sim-input.service`, `omk-sim-root.service` | the VM's two units |
| `tools/sim/tests/test_sim.py` | host tests: device facts against docs/pen.md and docs/hardware.md, the aim against `omk-touchtap.py`, the unit lists against full mode's, the VM cap, sim.sh's quoting |
| `bridge/src/engine-sim.c`, `bridge/tests/test-engine-sim.c` | the simulated engine and its host test (in `bridge/tests/run.sh`) |
