# Bluetooth: keyboards, mice and headphones

Owner: apps/bluetooth (this file and `apps/bluetooth/**`); Bluetooth audio: apps/audio. Light mode uses the stock kernel, the stock
firmware and the stock BlueZ; nothing is built and no stock file changes. Full mode runs upstream
Omarchy's own Bluetooth (BlueZ, the bar's Bluetooth panel, `omarchy-bluetooth`) on the same stock driver
and firmware; see "Full mode" below.

## Full mode (omarkable's kernel v6.12.49-omk4, measured 2026-12-26)

- **Bring-up**: `omarkable-bluetooth-hw.service` (`full/overlay`, enabled by the slot installer and the dev
  loop) runs `modprobe btnxpuart` at boot. reMarkable's `/etc/modprobe.d/btnxpuart.conf` (`blacklist
  btnxpuart`) is a vendor file copied into the slot and checked by its manifest, so it stays; a
  blacklist only stops alias loading, and `systemd-modules-load` honours it, so the unit loads the
  driver by name. On the tablet: `hci0` registered at once, the firmware download
  (`nxp/uartspi_n61x_v1.bin.se`, 412940 bytes) took 1.8 s.
- **BlueZ**: upstream's set, `bluez` and `bluez-utils` 5.88 (`full/install-full.sh` `OMK_FULL_PKGS`;
  `apps/bluetooth/install.sh` installs them in a booted root that lacks them), with upstream's
  `bluetooth.service` enabled.
- **On and off** is the rfkill soft block, as upstream does it: `omarchy-bluetooth-power` (the bar's
  panel, the Omarchy menu's Update > Hardware > Bluetooth, `omarkable-bt on|off` and Settings all move
  this one switch) and `systemd-rfkill` keeps it across restarts. The session user is in the `rfkill`
  group (`rootfs/setup-chroot.sh`): on Omarchy logind's `uaccess` gives a seat user `/dev/rfkill`, and
  omarkable's session has no logind seat. The group applies from the next session start.
- **Power profiles** (`omarkable-settings-root profile`, run at every session start): Saver switches
  Bluetooth off; Balanced switches it off only while nothing is paired or connected, so a paired
  keyboard can reconnect after a restart; Performance leaves it as the user set it. No profile switches
  it on.
- **Wi-Fi** (the same IW612): loading the driver and the firmware download left `wlan0` connected, 10 of
  10 gateway pings before and after, and a 20 MB download at 20.7 and 21.0 MB/s before, 25.6 and 21.5
  MB/s after; during a 15 s scan 20 of 20 pings and 28.9 MB/s; the USB link stayed configured throughout.
- **Measured on the tablet** (2026-12-26, nothing paired, nobody's device connected): the session user
  (with the `rfkill` group) switched it on and off with `omarchy-bluetooth-power` (`PowerState` on, then
  `off-blocked`); `omarkable-bt on|off` took the same path; a 15 s scan listed 23 named devices (3 audio,
  20 other; unnamed ones left out); a scan while off exits 3. Suspend with Bluetooth on (omarkable's own
  sleep, `omarkable-display sleep 60`: a deep suspend of 27 s): after the wake `hci0` was there,
  `PowerState` on, bluetoothd active, and an 8 s scan listed 23 devices again.
- **Pairing**: upstream's own pairing agent plus omarkable's pairing window, section "Pairing in full mode"
  below.
- **The bar**: `omarkable-shell-profile` shows upstream's `omarchy.bluetooth` panel once
  `bluetooth.service` is enabled (`shell-fallbacks.json`); Super+Ctrl+B toggles it, as upstream binds it.
- **Settings > Bluetooth**: On, Off, Scan, the nearby devices (a tap pairs; a keyboard's code shows in
  large digits), Connect, Disconnect, Forget (a second tap confirms), through `omarkable-bt --json`.
  Upstream's panel pairs through `bluetoothctl pair`, which prints a keyboard's passkey where nobody
  sees it, so a keyboard that asks for a code pairs from Settings; a mouse pairs from either.
- **Not in omk4**: the vendor HID drivers (`HID_APPLE`, `HID_LOGITECH_*`, `HID_MICROSOFT`,
  `HID_MULTITOUCH`, `HID_BATTERY_STRENGTH`): keyboards and mice work through the generic HID driver, but
  an Apple keyboard's function-key modes, Logitech HID++ extras and HID battery levels need them (a
  kernel change, below).

## A controller that stops answering (full mode, 2026-12-27)

The fault behind docs/hardware.md section 7, "Bluetooth controller wedged after an off and on", and how
omarkable-kernel `patches/0008` (release `v6.12.49-omk5`, the pinned kernel) handles it. Everything below was read or run on
the tablet the same day.

- **The off and on does not wedge a healthy controller**: on omk4, 14 of 14 cycles of upstream's
  `omarchy-bluetooth-power off` and `on` as the session user worked (Powered again 1.5 to 1.7 s after the
  on), each after a 4 s scan and a 3 s pause that let the controller drop into its power-save sleep.
- **What made the 15:23 wedge permanent** was a controller that had already stopped answering: the
  driver's return to 115200 baud at the power off got no answer, the controller stayed at 3000000 baud,
  and reMarkable's copy of `btnxpuart` talks only 115200 at the next setup (`nxp_setup()` sets
  `fw_init_baudrate` whenever the firmware is already running). Reproduced on purpose by moving only the
  controller to 3000000: vendor command `0xfc09` with a 5-byte parameter, which the driver passes
  through unchanged (status 0, then no answer at 115200). On omk4 a cruder variant (the 4-byte command
  plus a stray byte) gave the 15:24 messages at every power on until the chip was powered off.
- **The driver's own reset on a command timeout never ran** on omk4: it is set as `hdev->reset`, which
  6.12's `hci_cmd_timeout()` never calls (it calls `hdev->cmd_timeout`). NXP's in-band reset itself works
  on this chip: `0xfcfc` sent from userspace reset the controller, the firmware was downloaded again and
  the adapter came back powered.
- **`IND_RST_BT`** (GPIO4_IO5, the bluetooth node's `reset-gpios`, driven by the driver at probe and
  remove): unbinding the driver, 5 s, binding it again left a hung Bluetooth core hung (`FW already
  running`, HCI_Reset timed out).
- **Powering the whole IW612 off and on** brings a hung chip back without a restart: unbind `btnxpuart`
  (`serial1-0`) and the SDIO host (`30b50000.mmc`), which are the two users of the `WIFI_3V3` regulator
  (it then reads `disabled`), wait 3 s, bind the SDIO host, then `btnxpuart`. Wi-Fi reassociated by
  itself (iwd), Bluetooth downloaded its firmware (`ChipID: 7601`), and `bluetoothctl power on` brought
  it up. It drops Wi-Fi for about 15 s, so it is a recovery step, not a toggle (not wired to any
  command yet).
- **patches/0008**: (1) when the firmware is already running, setup asks the controller for its local
  version at 115200 and then at 3000000 and keeps the speed that answers (each attempt starts with
  `HCI_CMD_PENDING` clear: a command that timed out before leaves it set, and the core then drops the
  next answer); with neither it fails the power on cleanly; (2) `hdev->cmd_timeout` runs the driver's
  in-band reset, at most once per 30 s and not while setup looks for the speed. On the tablet (draft omk5 through `omarkable-kernel set omarkable`, one armed attempt,
  acknowledged): the induced 3000000-baud state came back at the next power on (`Controller answered at
  3000000 baud, not at 115200`) and both following off and on cycles came up Powered; the command that
  timed out started the in-band reset (`Command timeout, resetting the controller`); 20 of 20 off and on
  cycles with upstream's command (Powered 1.7 to 1.8 s after the on; a 4 s scan before each found 12 to
  52 new devices); after a deep suspend (59.3 s, RTC wake) Powered, a 6 s scan listed devices, and one
  more off and on worked. The first omk5 build, without the `HCI_CMD_PENDING` clear, failed the induced
  case (`answers at neither`), which is how that core behaviour showed up.
- **No shim**: omarkable keeps upstream's rfkill switch (`omarchy-bluetooth-power`) and its remembered
  state unchanged; the power profiles use the same switch. The fix is in the kernel.

## Pairing in full mode: upstream's agent and a pairing window

The operator's report (2026-12-27): headphones "connect, then disconnect". Read with btmon on the tablet:
the adapter was `Pairable: no` and no BlueZ agent was registered in the session. A headset that connects
starts Secure Simple Pairing itself (IO Capability Request, General Bonding); with no agent BlueZ is not
bondable, so the kernel refuses the bonding and the link drops. With an agent (NoInputNoOutput, default
agent, pairable on) the same headphones bonded and connected at once and became the default output.
VERIFIED (parent session, btmon and wpctl).

**How upstream Omarchy pairs** (4.6.3, the pin): the bar's Bluetooth panel runs `omarchy-bluetooth pair`
(`bluetoothctl pair`, `trust`, `connect`); the agent is bluez-tools' `bt-agent -c NoInputNoOutput`, run by
upstream's user unit `bt-agent.service` (`default/systemd/user/`, installed by the omarchy package),
which upstream's first run enables for `graphical-session.target` (`install/user/first-run/enable-user-units.sh`);
`bluez-tools` is in `omarchy-base.packages`. On omarkable the unit file was there, but `bluez-tools` was
not installed, the unit was not enabled, and omarkable's session never reaches `graphical-session.target`.
That was the bug.

**What omarkable does** (vanilla: upstream's agent and unit unchanged):

- `bluez-tools` joins the slot's packages (`full/install-full.sh` `OMK_FULL_PKGS`) and the installer's
  BlueZ step (`apps/bluetooth/install.sh`).
- The session starts omarkable's `omarkable-bt-pairwindow.service`
  (`/etc/omarkable/autostart.d/61-bluetooth-agent.conf`), and it runs upstream's `bt-agent.service`
  **whenever Bluetooth is on** (the owner's ruling, 2026-12-27): it follows the adapter's `Powered`, so
  the agent starts however Bluetooth comes on (the bar's panel, Settings, `omarchy-bluetooth-power`,
  `rfkill unblock`, at boot) and idles while it is off (nothing can pair then; a stop is avoided because
  bt-agent ignores SIGTERM: on the tablet the stop hung until the user manager killed it and left the unit
  failed); when bluetoothd restarts, the agent is restarted so it registers again (a registration dies
  with bluetoothd). Light mode runs no user manager, so the
  snippet does nothing there.
- **The pairing window** (`omarkable-bt-pairwindow`, a user service in Python with Gio). Upstream's unit
  says the adapter is pairable only while the user scans in the panel. BlueZ does not do that: a
  default agent registering makes the adapter bondable (BlueZ `src/adapter.c`,
  `adapter_set_io_capability`, with `AlwaysPairable` false) and it stays so, and the kernel accepts a
  Just Works pairing by itself while the capability is NoInputNoOutput. Any device in range could bond
  at any time. The guard enforces upstream's statement from outside upstream's files:
  - pairable while the adapter discovers (upstream's panel scans while it is open; bluetui,
    `omarchy-bluetooth scan` and `omarkable-bt scan` count too) and for 120 s after discovery stops, so
    a headset that finishes pairing after the panel closed still bonds; then off;
  - anything that turns it on outside that window (an agent registering, bt-agent restarting) is turned
    off at once; `omarkable-bt pair` (Settings) opens the window for its own pairing through
    `/run/omarkable/bt-pairable-until` (a time; only root writes the folder; more than 600 s ahead is
    not believed);
  - `PairableTimeout` 300 s, kept by BlueZ: should the guard die, BlueZ closes the window by itself;
  - a device that pairs inside the window is marked Trusted (it reconnects by itself, as upstream's
    `omarchy-bluetooth pair` trusts); one that pairs outside it is left untrusted and logged;
  - when the window closes, devices that are neither paired, trusted, connected nor blocked are removed
    from the adapter's list (scan results that a connect attempt made permanent; BlueZ drops plain
    temporary ones itself after `TemporaryTimeout`, 30 s by default, and omarkable leaves `main.conf` at
    BlueZ's defaults).
- **Security**: outside a window the adapter is not bondable, so no device the user did not start a
  pairing with can bond, and a nearby device cannot pair itself while nobody looks. Inside a window
  (the user is looking for devices) any device in range can still pair with Just Works, as on every
  Omarchy computer. Service connections: BlueZ asks the agent only for untrusted devices, and bt-agent
  authorizes only paired ones (bluez-tools `agent-helper.c`). Remote pairings that BlueZ hands to the
  agent for a yes or no (`RequestAuthorization`, `RequestConfirmation`) are refused by bt-agent under
  systemd (no terminal to answer); NoInputNoOutput makes headsets and mice Just Works, which the kernel
  accepts without asking.
- **Keyboards** that ask for a code pair from Settings > Bluetooth (`omarkable-bt pair`, KeyboardDisplay
  agent for that pairing, the code in large digits); with upstream's NoInputNoOutput agent the bar's
  panel pairs them with Just Works, without a code.
- **Upstream**: the claim in upstream's `bt-agent.service` comment is the generic fix to send upstream
  (keep `pairable` off outside the panel's scan, or a `PairableTimeout`); carried here as the guard
  until upstream ships one.
- **Seen on the tablet** (2026-12-27, v1.0.598): bt-agent registered as the default agent at the session's
  start, the guard switched Pairable off after it (`PairableTimeout` 300), a bt-agent restart left it off,
  `omarkable-bt pair`'s marker kept it on, and the agent started with Bluetooth on. The guard used 21.5 MB
  at its peak (systemd's accounting). Not seen yet: the window during a real scan of the panel, and a
  headset pairing through it; an off and on test then wedged the controller (docs/hardware.md, section 7,
  "Bluetooth controller wedged after an off and on"; cause and kernel fix: "A controller that stops
  answering" above), so those wait for a restart.
- Tests: `python3 apps/bluetooth/tests/test_omarkable_bt.py` (classes `PairingWindow` against a fake
  BlueZ with the rules above, `PairingWiring`); every case failed on main before the change, and each
  rule was seen red on a mutant of the guard.

## Light mode: what works (measured on the tablet, stock OS 3.29.1.0, kernel 6.12.49)

- `hci0` comes up from the stock modules in under 5 s: the stock `btnxpuart` driver binds the
  device tree's serdev node, reads chip id 0x7601 (IW612) from the bootloader, downloads
  `nxp/uartspi_n61x_v1.bin.se` (412940 bytes in about 2 s) and registers `hci0`.
- systemd starts the stock `bluetooth.service` (BlueZ 5.86) by itself when `hci0` appears
  (udev rule `99-systemd.rules`: `SYSTEMD_WANTS=bluetooth.target`).
- Wi-Fi is not disturbed: 5 of 5 gateway pings before and after bring-up, `wlan0` stays
  connected, the shared 3.3 V rail just gains a second user (see Wi-Fi below).
- Discovery: a 20 s scan listed about 60 devices in the house (LE lights, a chair, TVs, unnamed
  beacons), classic and LE.
- Pairing a real keyboard or mouse needs a device in pairing mode next to the tablet (see
  "Pairing test").

Not run on the tablet yet (it went to sleep before the app was installed there):
`omarkable-bt` itself (sudo path, agent registration), the installer, and the uhid hotplug test
against a headless sway (`apps/bluetooth/tests/omk-bt-hotplug-test.sh`). One command does all of
it and leaves Bluetooth off: `OMK_SSH='ssh <tablet>' apps/bluetooth/tests/run-on-tablet.sh`.
Offline tests: `python3 apps/bluetooth/tests/test_omarkable_bt.py` (bar and device
classification; each check seen red on a mutant).

## Kernel findings (stock kernel)

Read from `/lib/modules/$(uname -r)` and `modules.builtin` on the tablet (there is no
`/proc/config.gz`), the ferrari `.config` of reMarkable's GPL tree (`linux-imx-rm`, branch
`rmpp_6.12.49_v3.29.x`) and `/proc/kallsyms`.

| Option | Stock | Notes |
|---|---|---|
| `CONFIG_BT` | m | `bluetooth.ko` (L2CAP, SCO, MGMT, BR/EDR and LE: `BT_BREDR=y`, `BT_LE=y`) |
| `CONFIG_BT_NXPUART` | m | `btnxpuart.ko`, the serdev driver for the IW612 |
| `CONFIG_BT_HCIUART` | m | `hci_uart.ko` (`BT_HCIUART_SERDEV=y`); not needed, btnxpuart does it all |
| `CONFIG_BT_BNEP` | m | loaded by bluetoothd's network plugin (PAN) |
| `CONFIG_BT_HIDP` | y, but absent | see below |
| `CONFIG_BT_RFCOMM` | y, but absent | see below |
| `CONFIG_UHID` | m | `uhid.ko`: BlueZ's HID path (classic and LE) |
| `CONFIG_HID`, `CONFIG_HID_GENERIC` | y | no vendor HID drivers (no `HID_APPLE`, `HID_LOGITECH*`, `HID_MICROSOFT`) |
| `CONFIG_INPUT_UINPUT` | m | loaded |
| `CONFIG_INPUT_EVDEV` | y | |
| `CONFIG_SERIAL_DEV_BUS` | y | serdev |
| `CONFIG_RFKILL` | m | loaded; hci0 gets `rfkill2` (type bluetooth, unblocked) |
| `CRYPTO_ECDH`, `CMAC`, `AES` | y | LE Secure Connections pairing |
| `CONFIG_SOUND` | n | no ALSA; not needed for Bluetooth audio through PipeWire (below) |

**HIDP and RFCOMM are set `=y` under `CONFIG_BT=m`, so they are never built.** Kbuild reaches
`net/bluetooth/` through `obj-m`, and `obj-y` objects in a directory reached that way are not
linked into vmlinux; the vendor build tree has no object files in `net/bluetooth/hidp/` or
`rfcomm/`, and `/proc/kallsyms` on the tablet has no `hidp_` or `rfcomm_` symbol. This costs
nothing for keyboards and mice: BlueZ 5.86's input plugin defaults to `UserspaceHID=true`
(stock `/etc/bluetooth/input.conf`) and runs classic HID over plain L2CAP sockets with uhid, and
LE HID (HoG) always uses uhid. So no module has to be built for this feature; the out-of-tree
module route (`spikes/omarchy-native/README.md`, kcrc.py for MODVERSIONS) stays unused.

**Device tree** (`/proc/device-tree`, values decoded from the phandles):

- UART3, `serial@30880000` = `ttymxc2` (alias `serial2`), `uart-has-rtscts`, DMA; serdev
  controller `serial1`, device `serial1-0`.
- Child node `bluetooth`, `compatible = "nxp,88w8987-bt"` (the driver then detects the IW612 by
  chip id), `firmware-name` and `fw-init-baudrate` unset (driver defaults: 115200 for the
  bootloader, 3000000 after download).
- `reset-gpios = <&gpio4 5 GPIO_ACTIVE_LOW>`: Bluetooth's own reset line. Wi-Fi's
  `mmc-pwrseq-simple` uses `gpio2 19`, so loading or unloading the driver never resets Wi-Fi.
- `vcc-supply = <&reg_wifi>` (`WIFI_3V3`), the same rail as the SDIO slot's `vmmc-supply`: the
  driver takes a second reference and drops it on unload; the rail stays on for Wi-Fi.
- `device-wakeup-gpios = <&gpio1 9 0>` (host to controller), host-wakeup interrupt on gpio1 10
  (`wakeup-source`, `nxp,wakein-pin = 18`, `nxp,wakeout-pin = 19`): the driver enables its power
  save mode with GPIO wakeup and arms the interrupt as a system wake source while suspended.
- `local-bd-address` is set by the bootloader (the controller reports a public address).

**reMarkable blacklists the driver**: `/etc/modprobe.d/btnxpuart.conf` contains
`blacklist btnxpuart`, which only stops udev from autoloading it by alias at boot. `modprobe
btnxpuart` by name works. The stock OS is otherwise fully plumbed for Bluetooth: an enabled
`bluetooth.service` (with `ConditionPathIsDirectory=/sys/class/bluetooth`, so it never starts
today), `/etc/bluetooth/main.conf` (Name "My reMarkable", Class 0x00011C, reconnect for the PAN
profile) and `/var/lib/bluetooth` bind-mounted from the encrypted home, so pairings persist.

## How it runs

```
omarkable-bt (chroot, session user)  --sudo-->  omarkable-bt (root, chroot)
    |  hardware: chroot /proc/1/root /home/root/omarkable/bt/omarkable-bt-hw up|down
    |  everything else: org.bluez over the stock system bus (/run/dbus, bound read-only)
    v
stock side: modprobe btnxpuart -> hci0 -> udev -> systemd starts the stock bluetoothd
paired keyboard/mouse -> bluetoothd -> /dev/uhid -> input nodes -> stock udevd -> netlink
    -> libinput in sway (chroot; /run/udev is bound read-only) adds the device live
```

- **Which bluetoothd**: the stock one on the stock bus. It ships with the stock D-Bus policy
  (`/usr/share/dbus-1/system.d/bluetooth.conf`), the systemd unit and persistent storage on the
  encrypted home, and systemd starts it for `hci0` without help. A BlueZ inside the chroot would
  need its own bus, policy and storage, and must never run next to the stock one.
- **Why sudo**: the stock bus refuses connections from the session user's uid ("Transport
  endpoint is not connected" for uid 1000, while the BlueZ policy itself allows any user), and
  module loading needs root anyway. `omarkable-bt` re-runs itself through
  `sudo -n /usr/local/bin/omarkable-bt` (rule `/etc/sudoers.d/40-omarkable-bluetooth`) and
  accepts only its fixed commands and well-formed addresses. `omarkable-bt bar` needs neither
  root nor D-Bus (it reads sysfs).
- **Pairing agent**: `omarkable-bt pair` registers a `KeyboardDisplay` agent for the length of
  the pairing. A keyboard gets a 6-digit passkey (SSP passkey entry, `DisplayPasskey`) or, on an
  old keyboard, a random 6-digit PIN (`RequestPinCode`); both are printed for the screen. Numeric
  comparison is accepted for the device being paired only (the user asked for that device); every
  request from any other device is rejected. The device is then marked trusted (reconnects need
  no agent) and connected, and the command waits until its input nodes exist.
  The adapter's `Pairable` is switched on for the pairing and back off afterwards.
- **Lifetime**: off by default. `omarkable-bt on` brings it up and records `OMK_BT_ENABLED=1` in
  `state/bluetooth.conf`; the session's autostart (`/etc/omarkable/autostart.d/60-bluetooth.conf`)
  then brings it up in every session. Inside a session the helper creates a transient stock unit
  `omarkable-bluetooth.service` with `BindsTo=omarkable-session.service`, whose `ExecStop` runs
  `omarkable-bt-hw down`: Bluetooth goes down with the session however it ends, and xochitl never
  runs with our radio on. The unit is created only while the session is active (BindsTo would
  otherwise start the session). `down` stops bluetoothd and unloads only the modules `up` loaded
  (`state/before` records what was there).

## CLI (contract for the Settings page and the bar)

`omarkable-bt [--json] COMMAND`; with `--json` every command prints one JSON value, except `pair`,
which prints JSON lines (events). Exit codes: 0 ok, 1 failed, 2 usage, 3 Bluetooth is off.

| Command | JSON |
|---|---|
| `status` | `{"enabled", "hardware": "up"/"down", "powered", "discovering", "paired": N, "connected": [device], "input": [{"address", "name", "kinds"}]}` |
| `on`, `off` | `{"ok": true, "powered": bool}` |
| `scan [SECONDS] [--all]` | `{"seconds", "devices": [device]}`, keyboards first, then mice, gamepads, audio, by signal; `--all` adds unnamed devices |
| `list` | `[device]` (paired ones) |
| `pair ADDR` | lines: `searching`, `pairing`, `passkey {"passkey": "123456", "entered": n}` or `pin {"pin"}` or `confirm {"passkey"}`, `paired`, `connected {"input": [...]}`; `{"error"}` and exit 1 on failure |
| `connect ADDR`, `disconnect ADDR`, `forget ADDR` | `{"ok": true, "address"}` (`connect` adds `"input"`) |
| `bar` | waybar JSON `{"text", "tooltip", "class", "alt"}`, class and alt one of `off`, `on`, `connected`; `--text` prints `BT off` / `BT on` / `BT <name>`; `--follow` prints a new line on each change (polls sysfs every 3 s) |
| `autostart` | (session) brings Bluetooth up when it was left on; silent |

A device is `{"address", "name", "kind", "paired", "trusted", "connected", "rssi", "battery"}`;
`kind` is keyboard, mouse, gamepad, audio, phone, computer or other; `name` is empty for devices
that never sent one (BlueZ's alias would be the address).

The passkey must be shown large on the Settings page while `pair` runs: the user types it on the
Bluetooth keyboard and presses Enter. For a mouse nothing is shown (Just Works).

## Pairing test (needs the operator)

1. On the tablet: `omarkable-bt on` in a session terminal, or over SSH
   `/home/root/omarkable/bin/omk-chroot user omarkable-bt on` (the same for every command below).
2. Put a Bluetooth keyboard in pairing mode (usually hold the Bluetooth or channel key until its
   light blinks fast) within a meter of the tablet.
3. `omarkable-bt scan 15`, find the keyboard's line, then `omarkable-bt pair <address>`.
4. Type the 6 digits it prints on the Bluetooth keyboard, then Enter. It prints `connected` with
   the keyboard's input node; typing then reaches sway's focused window.
5. A mouse: pairing mode, `scan`, `pair <address>`; no passkey. The cursor shows while it is connected and goes when it disconnects (docs/pen.md, "The mouse cursor").

## Wi-Fi coexistence

The IW612 has internal Wi-Fi/Bluetooth/802.15.4 coexistence (NXP datasheet). Bring-up and unload
touch only Bluetooth's reset line and add or drop one reference on `WIFI_3V3`.

Measured at the first bring-up (2026-12-24 23:44 UTC): 5 of 5 gateway pings before (average
8.2 ms) and after (average 5.8 ms) loading the driver and downloading the firmware, `wlan0`
connected throughout, `WIFI_3V3` users 1 then 2. Not measured yet: Wi-Fi while a scan runs and
while a keyboard or mouse is connected; `apps/bluetooth/tests/run-on-tablet.sh` pings right after
a 15 s scan, and `omarkable-bt-hw wifi-check` repeats the ping test at any time.

## Power cost

Not measured yet. During the bring-up the tablet ran on USB power with a full battery, so the
fuel gauge (`max1726x_battery/current_now`) could not show a difference. To measure: on battery,
average `current_now` over a minute per state (off, on and idle, scanning, keyboard connected and
idle, typing), alternating the states two or three times.

What limits the cost by design: Bluetooth is off unless the user turns it on, and inside a session
it goes down with the session; the driver runs the controller in its power-save mode with GPIO
wakeup (`DEFAULT_PS_MODE` on, `device-wakeup-gpios` set); scans stop after their seconds. While the
tablet sleeps with Bluetooth on, the host-wakeup line is armed as a wake source (a paired
keyboard can wake it; the kernel's suspend handling keeps only wake-capable devices allowed).

## What full mode's own kernel should enable

- Done in omarkable's kernel (`config/omarkable.config`, in omk4): `CONFIG_BT_HIDP=m` and `CONFIG_BT_RFCOMM=m` (not `=y` under
  `BT=m`, which silently drops them); `BT`, `BT_BNEP`, `BT_LE`, `BT_NXPUART` and `UHID` as stock.
- Still to add: HID drivers for common keyboards and mice: `CONFIG_HID_APPLE` (Magic Keyboard function keys),
  `CONFIG_HID_LOGITECH`, `CONFIG_HID_LOGITECH_DJ`, `CONFIG_HID_LOGITECH_HIDPP` (MX keyboards and
  mice, battery), `CONFIG_HID_MICROSOFT`, `CONFIG_HID_MULTITOUCH` (touchpads such as the Magic
  Trackpad), `CONFIG_HID_BATTERY_STRENGTH` (battery levels to upower), `CONFIG_HID_PLAYSTATION`,
  `CONFIG_HID_NINTENDO` for gamepads if wanted.
- Keep the stock firmware path `nxp/uartspi_n61x_v1.bin.se`.

## Bluetooth audio: headphones and AirPods (full mode, measured 2026-12-26)

Owner: apps/audio (`apps/audio/**`). The Paper Pro has no speaker, no jack and no sound card (no
`CONFIG_SOUND`, no `/dev/snd`), so Bluetooth headphones are its only sound output. Full mode runs
upstream Omarchy's audio stack unchanged: PipeWire, WirePlumber and pipewire-pulse, with PipeWire's
Bluetooth plugin, which needs no sound card: the headset is the sink.

- **Packages** (`apps/audio/install.sh` `OMK_AUDIO_PKGS`, and the slot build's `OMK_FULL_PKGS`):
  `pipewire` and `wireplumber` (upstream's base set; already in every root, quickshell links
  libpipewire), `pipewire-audio` (the Bluetooth and ALSA plugins: A2DP with SBC, AAC through
  libfdk-aac, aptX, aptX HD, LDAC, Opus, as bluetoothd logged them; HFP), `pipewire-pulse` (PulseAudio clients: Brave, `pactl`),
  `pipewire-alsa`, `pamixer`. On the tablet: 5.4 MB downloaded, 17.6 MB more on the slot (2.94 to 2.96
  GB used of the 3.2 GB budget). VERIFIED.
- **WirePlumber's seat check**: WirePlumber starts its Bluetooth monitor only while the user's logind
  seat is active. omarkable's session is a lingering user without a seat session (`loginctl
  show-user omk`: `State=lingering`), so the monitor would never start. The drop-in
  `/etc/wireplumber/wireplumber.conf.d/50-omarkable-bluez-seat.conf` sets WirePlumber's own switch
  `monitor.bluez.seat-monitoring = disabled` (its system-wide profiles do the same). After it,
  bluetoothd logged PipeWire's media endpoints (`Endpoint registered: ... /MediaEndpoint/A2DPSource/sbc`
  and the other codecs) and the adapter advertises Audio Source, Audio Sink, Handsfree Audio Gateway
  and Handsfree. VERIFIED.
- **Headset battery**: BlueZ 5.88 has `org.bluez.BatteryProviderManager1` without `Experimental`
  (read on the tablet: `busctl introspect org.bluez /org/bluez/hci0`; in BlueZ's source only
  per-part batteries, left and right bud and case, need Experimental). An LE headset reports through
  its Battery Service; a classic headset such as AirPods reports over HFP (`AT+IPHONEACCEV`), which
  PipeWire's HFP gateway hands to that provider API; both end up on `org.bluez.Battery1`, which
  upstream's Bluetooth panel shows as a percentage on the device's row (quickshell's
  `batteryAvailable`). Upstream Omarchy sets no `Experimental` either; neither do we. HFP needs
  `rfcomm.ko`, in omarkable's kernel (omk4) and loaded. Not seen with a real headset yet (pairing is
  the owner's step). DESIGN, the parts VERIFIED.
- **The bar**: upstream's audio panel (`omarchy.audio`, volume slider, output picker, per-app mixer)
  right after the Bluetooth panel, as upstream orders them; `omarkable-shell-profile` adds it once
  `/usr/lib/spa-0.2/bluez5` and WirePlumber are installed (`shell-fallbacks.json`, service
  `pipewire`). With nothing connected it shows the muted speaker (PipeWire's Dummy Output). When a
  headset connects, upstream's Bluetooth panel makes it the default output
  (`omarchy-audio-output-set-default`: `wpctl set-default`, `pactl set-default-sink`, playing streams
  moved). VERIFIED (the bar, on the tablet); the switch DESIGN (upstream's code at the pin).
- **Apps**: Brave links libpulse and plays through pipewire-pulse (`pactl info`: `PulseAudio (on
  PipeWire 1.6.12)`). No terminal music or podcast player ships. KOReader has no text-to-speech
  (none built in on any platform; KOReader issue 14906). VERIFIED.
- **Memory** (PSS, `smaps_rollup`, idle, nothing connected): before, PipeWire 5.9 MB and WirePlumber
  21.0 MB already ran (upstream's base set); after, PipeWire 8.5, WirePlumber 28.1, pipewire-pulse
  5.2 MB: 41.8 MB in all, 14.9 MB more. VERIFIED.
- **CPU and battery**: the three processes used 3 ticks (0.03 CPU seconds) in 120 s idle with
  Bluetooth off, 14 ticks (0.14 s) in 60 s with Bluetooth on and nothing connected, and 98 ticks
  (about 8 % of one core) during a 12 s scan that listed 49 devices. The tablet was charging, so the
  fuel gauge could not show a difference; at these CPU times the idle cost is too small to measure.
  Playing audio is not measured yet (SBC or AAC encoding; on a Raspberry Pi 3, also Cortex-A53, A2DP
  SBC is reported at 5 to 10 % of the CPU). VERIFIED, playback UNKNOWN.
- **Wi-Fi during a scan with the audio stack**: 12 of 12 gateway pings (average 7 ms), `wlan0`
  connected, the USB link configured throughout. VERIFIED.
- **Not tried yet**: a real headset (pairing, A2DP playback, the battery in the panel, volume from the
  bar), HFP calls with the microphone (needs SCO over HCI on the IW612), LE Audio. Light mode has no
  audio: the reMarkable's system bus refuses the session user and no user manager runs there
  (`apps/audio/install.sh` installs only the drop-in in its root, which full mode's slot is copied from).
- **Tests**: `python3 apps/audio/tests/test_audio.py` (each check seen red on a mutant of the
  installer or before the change).
