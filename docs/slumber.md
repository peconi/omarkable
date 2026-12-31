# Slumber: suspend on a still reading page (full mode, off by default)

The reMarkable OS gets most of its battery life from "slumber": 30 s after boot it writes `mem` to
`/sys/power/autosleep`, and the kernel then suspends to RAM whenever no wake lock is held, also while you read.
The picture, the front light and the keys stay live; a touch, the pen, a key, the cover or Wi-Fi wakes it.
omarkable is also a small laptop, so its slumber is narrower: it engages only where nothing you care about is
running. The design record with the stock evidence is the research note DESIGN.md (stock-remarkable-tuning,
2026-12-30); this page is the product's contract.

Switch: `OMK_FEAT_SLUMBER=on|off` in `state/session.conf`, off by default, set with
`omarkable-display feature on slumber` (or `off`; `omarkable-display feature list` prints every switch).
The guard reads it again at every tick. With the switch off it writes nothing at all: not
`/sys/power/autosleep`, not a wake lock, a wake source, the RTC alarm or its status file.

## 1. Parts

| Part | What it does |
| --- | --- |
| `rootfs/bin/omarkable-slumber` (`omarkable-slumber.service`, root) | The guard: `decide()` (the table below), the facts, and `Guard` (the lock, autosleep, the wake sources, Wake-on-WLAN, the RTC). `status` prints `/run/omarkable/slumber.json`, `check` one decision |
| `omarkable-display feature` | The switch registry (`FEATURES`; `slumber` acts in its own guard, not the bridge); `omarkable-settings-root` accepts any `OMK_FEAT_<NAME>` with `on` or `off` |
| `omarkable-settings-root suspend` | Writes `off` to `/sys/power/autosleep` when it reads `mem` (the kernel refuses a deep sleep with EBUSY while autosleep is armed) |
| `omarkable-wakenet` | `OMK_WAKE_FILTER_FORCE=any` makes the filter list `magic,tcp-any` (plus `/etc/omarkable/wake.d/*.conf`) whatever Wake on LAN's choice is |
| `tools/bench/battery/runner.py` | Records every `OMK_FEAT_*` switch in a run's metadata (`features`) |

## 2. When it engages (all must hold)

| Condition | Rule |
| --- | --- |
| Switch | `OMK_FEAT_SLUMBER=on` |
| Mode | full mode (light mode: the reMarkable OS owns sleep) |
| Power | on battery (no USB or mains supply online): charging never slumbers, as stock's `udev.charger` lock |
| Profile | Saver or Balanced; never Performance |
| App | the focused window is a reading app (`READING_APPS`: KOReader, zathura, mupdf, Papers, Evince, Okular, Foliate, sioyek, MComix, the image viewers), or the PIN lock is up. Writing apps (Xournal++, rnote) are not on the list |
| Still | no input for N s and no panel update for N s: N = 30 in Saver, 60 in Balanced (`STILL_S`) |

## 3. Blockers

Any of these keeps the guard's lock (`omarkable-slumber`) held: an app's or service's kernel wake lock (all but
`omarkable`, `omarkable-panel`, `omarkable-slumber`), an agent's hold (`omk-agent*` or the stay-awake file), an
SSH session, network traffic above 2048 B/s (every interface but `lo`), a download, sync or update process
(`BUSY_PROCS`: pacman, omarkable-update, omarkable-rmsync, rsync, rclone, curl, wget, aria2c, yay, paru, makepkg,
localsend), audio playing (an ALSA playback substream RUNNING), a Bluetooth device connected (headphones, a
keyboard or mouse; the Type Folio is not Bluetooth), a print job (`lpstat -o`), a logind sleep inhibitor, a deep
sleep in progress (the display daemon's sleep mark), and the first 5 s after every resume (20 s after a poll
wake). The focused app, Bluetooth, printing and logind are read only once every cheaper fact allows slumber.

## 4. While slumbering

- Wake sources: as stock's runtime `all` (touch, pen, keys through the MCU, the cover, the power key, the RTC,
  the SDIO host) minus the motion sensor, the USB-C controller and Bluetooth (`WAKE_DENY`); put back after.
- Wi-Fi stays associated: `omarkable-wakenet arm` with its own state file (`/run/omarkable/wakenet-slumber.json`)
  and the filter forced to `any`, so Signal's push (data on its open connection) and an SSH attempt wake it. A
  failed arm keeps the tablet awake (Wi-Fi first). Disarmed whenever the guard holds its lock again.
- Apps that only poll outward: the RTC wakes it every 300 s (`POLL_S`) for a 20 s dark poll; nothing is drawn by
  the guard, a notification that arrives is drawn as usual. `polls` in the status file counts them.
- The bridge's own lock (`omarkable-panel`) is lent to the kernel while slumbering and given back at once; the
  e-paper power IC's own wakeup source still covers every update for its 30 s power-down.
- Resume: the guard reads every input device (evdev, never grabbed) and takes its lock on the first event. A
  CLOCK_BOOTTIME timer and, when present, reMarkable's suspend-event signal 100 ms before each attempt let it
  look again right after every resume.
- The deep sleep keeps priority: idle time is kept in CLOCK_BOOTTIME (sway's idle timers stop while suspended),
  and when auto-sleep (or the lock screen's 30 s) is due the guard asks the display daemon for `sleep` (or
  `lock-idle`), as swayidle would. During a deep sleep it disarms everything until the sleep mark goes.
- A stop (SIGTERM) undoes everything; a crash is caught by the unit's `ExecStopPost`, which writes only when it
  finds autosleep armed and the lock held.

## 5. Per mode

| Mode | Slumber (switch on) | N | Wi-Fi | RTC poll |
| --- | --- | --- | --- | --- |
| Saver | reading apps and the lock | 30 s | associated, `magic,tcp-any` | 300 s |
| Balanced | reading apps and the lock | 60 s | associated, `magic,tcp-any` | 300 s |
| Performance | never | | | |
| Charging | never | | | |
| Switch off (default) | never, nothing written | | | |

## 6. Measurement plan (before the switch's default changes)

1. KOReader at one page a minute, slumber off against on, Balanced then Saver, 30 min each, battery, light 0
   (the battery bench's EPUB phase; the run records `OMK_FEAT_SLUMBER`).
2. A still page for 30 min, off against on (expected about 1.2 W less).
3. Resume latency: key latency and the bridge's `pen_last` after 60 s still.
4. A Signal message sent from a phone while slumbering: delivered, and the time to its notification; an SSH
   login while slumbering.
5. Stray wakes per hour while slumbering, with the chatty apps running.

Hibernate after 4 h asleep (stock's `HibernateDelaySec=4h`) is designed in the research note (encrypted swap
keyed by a CAAM trusted key inside root_b, the A/B counter reset at resume, the shared home's superblock check);
nothing is built.
