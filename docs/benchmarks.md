# Benchmarks

How fast omarkable is on a real reMarkable Paper Pro: start-up, storage, network, app launch, pen and panel, memory. Every number is the median of its runs, measured on the tablet in full mode on the date shown; the method of each is below the tables. `docs/benchmarks.json` holds the same numbers with every run, unit, method and condition for the website; this page is rendered from it by `tools/bench/perf/perf-report.py` (never edit it by hand). The scripts are in `tools/bench/perf/`.

Device: reMarkable Paper Pro (i.MX 8M Mini QuadLite, 4x Cortex-A53, 2 GB LPDDR4, eMMC, NXP IW611 Wi-Fi 6, color e-ink 2160x1620 at 229 ppi). Software: full mode, kernel `6.12.49-omarkable-3.29.1.0`, panel bridge `omarkable-panel 0.4.0`.

Conditions that apply to almost every number: the tablet sat on its USB-C cable to a computer, because that cable is the measuring link. The cable holds the memory bus at its high set point (3000 MT/s; docs/hardware.md section 8.3), so on battery the idle bus scales down and a first key or tap after a pause can take longer (omarkable's kernel raises the bus on every input event). The settings were the owner's as found: power profile balanced, refresh level calm, interface scale 1.75, auto-sleep 10 minutes, renderer pixman (CPU). The color level was "all" until 14:05, when it was switched off on the tablet itself (with a theme change; not by the benchmark), so each method below says which level its runs had. The refresh and color levels change only the settled times (the gray or color pass after a change), not the first frame. Restarts and the panel waveform test closed the apps the owner had open; his settings were not changed.

## Start to OS

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Restart to the usable desktop (start to OS) (headline) | 32.94 s | 32.94, 33.71, 32.28 | [method](#method-start-to-os) |
| Restart to the first bar items on the panel | 28.73 s | 28.02, 29.43, 28.89, 29.48, 28.33, 28.58 | [method](#method-start-to-bar-first) |
| Power-on to the usable desktop (ESTIMATE) (headline) | 28.88 s | 28.95, 28.88, 28.61 | [method](#method-poweron-to-desktop) |
| Kernel start to the usable desktop | 24.71 s | 24.78, 24.71, 24.42 | [method](#method-kernel-to-desktop) |
| Firmware and kernel loading (ESTIMATE) | 4.17 s | 4.17, 4.17, 4.17, 4.17, 4.21, 4.19 | [method](#method-firmware) |
| Shutdown part of the restart | 3.88 s | 3.44, 4.6, 3.98, 4.83, 3.78, 3.67 | [method](#method-shutdown) |
| From the reMarkable software to the usable omarkable desktop (headline) | 57.68 s | 57.68, 57.37, 58.1 | [method](#method-start-to-os-from-remarkable) |
| Switch: the dry run (plan) | 12.87 s | 12.85, 12.92, 12.87 | [method](#method-switch-plan) |
| Switch: performing the plan until the reMarkable side goes down | 14.55 s | 14.55, 14.36, 14.7 | [method](#method-switch-execute) |
| Switch: kernel start to the usable desktop | 24.86 s | 24.86, 24.64, 25.06 | [method](#method-switch-kernel-to-desktop) |
| Restart into the reMarkable software (until xochitl runs) | 21.65 s | 21.9, 21.4 | [method](#method-to-remarkable) |
| systemd-analyze: kernel | 0.31 s | 0.31, 0.3, 0.33, 0.32, 0.31, 0.31 | [method](#method-systemd-kernel) |
| systemd-analyze: userspace | 19.53 s | 19.42, 19.55, 19.61, 19.43, 19.62, 19.51 | [method](#method-systemd-userspace) |
| systemd: the desktop service starts | 9.19 s | 9.14, 9.23, 9.29, 9.11, 9.29, 9.03 | [method](#method-sd-session-start) |
| systemd: opening the home (omarkable-storage) | 5.28 s | 5.27, 5.35, 5.29, 5.29, 5.23, 5.21 | [method](#method-sd-storage) |

## Storage

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Sequential read (home, encrypted) (headline) | 300.6 MB/s | 300.6, 301.4, 300.1 | [method](#method-disk-seq-read) |
| Sequential write (home, encrypted) (headline) | 189.8 MB/s | 190.9, 189.8, 181.6 | [method](#method-disk-seq-write) |
| Random 4K read, queue depth 32 (headline) | 9586 IOPS | 9588, 9586, 9417 | [method](#method-disk-rand-read-qd32) |
| Random 4K write, queue depth 32 (headline) | 4018 IOPS | 4018, 3812, 4018 | [method](#method-disk-rand-write-qd32) |
| Random 4K read, queue depth 1 | 3187 IOPS | 3187, 3260, 3157 | [method](#method-disk-rand-read-qd1) |
| Sequential read (raw eMMC) | 247.2 MB/s | 244, 274.9, 247.2 | [method](#method-disk-raw-read) |

## Network

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Wi-Fi download (LAN peer to tablet) (headline) | 300.3 Mbit/s | 330.9, 300.3, 238.7 | [method](#method-wifi-down) |
| Wi-Fi upload (tablet to LAN peer) (headline) | 177.3 Mbit/s | 169.4, 177.3, 209.5 | [method](#method-wifi-up) |
| Internet download (one file from a CDN) (headline) | 30.55 MB/s | 32.05, 30.55, 26.4 | [method](#method-internet-download) |
| Wi-Fi signal during the tests | -57 dBm | -55, -59 | [method](#method-wifi-signal) |
| USB cable: scp to the tablet (headline) | 30.4 MB/s | 24.9, 30.4, 31.1 | [method](#method-usb-to-tablet) |
| USB cable: scp from the tablet (headline) | 27.5 MB/s | 26.4, 27.5, 28 | [method](#method-usb-from-tablet) |

## App launch

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Terminal (foot): first frame on the panel (headline) | 0.51 s | 0.51, 0.51, 0.51 | [method](#method-launch-foot) |
| Terminal (foot): panel settled | 5.85 s | 5.43, 5.85, 8.41 | [method](#method-launch-foot-settled) |
| Brave: first frame on the panel (headline) | 2.7 s | 2.75, 2.7, 2.65 | [method](#method-launch-brave) |
| Xournal++: first frame on the panel (headline) | 2.03 s | 2.03, 2.04, 2.02 | [method](#method-launch-xournalpp) |
| Xournal++: panel settled | 7.81 s | 7.78, 7.81, 7.81 | [method](#method-launch-xournalpp-settled) |
| KOReader: first frame on the panel (headline) | 1.28 s | 1.29, 1.28, 1.24 | [method](#method-launch-koreader) |
| KOReader: panel settled | 8.35 s | 8.32, 8.35, 9.62 | [method](#method-launch-koreader-settled) |
| App grid: first frame on the panel (headline) | 0.43 s | 0.43, 0.43, 0.43 | [method](#method-launch-grid) |
| App grid: panel settled | 13.93 s | 17.5, 13.93, 5.86 | [method](#method-launch-grid-settled) |
| Settings: first frame on the panel (headline) | 0.94 s | 0.95, 0.94, 0.92 | [method](#method-launch-settings) |
| Settings: panel settled | 11.07 s | 11.07, 9.07, 13.94 | [method](#method-launch-settings-settled) |

## Pen and panel

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Pen to ink, median (p50) (headline) | 68.8 ms | 68.8, 68.8, 73.9 | [method](#method-pen-latency-p50) |
| Pen to ink, p90 (headline) | 89 ms | 88.9, 89, 103.9 | [method](#method-pen-latency-p90) |
| Panel update: pen (mode 0) | 0.36 s | 0.36, 0.36, 0.36 | [method](#method-refresh-pen) |
| Panel update: fast mono (mode 1) (headline) | 0.46 s | 0.46, 0.46, 0.46 | [method](#method-refresh-mono) |
| Panel update: fast, typing (mode 2) (headline) | 0.5 s | 0.5, 0.51, 0.48 | [method](#method-refresh-fast) |
| Panel update: gray (mode 3) (headline) | 0.62 s | 0.63, 0.62, 0.62 | [method](#method-refresh-gray) |
| Panel update: color (mode 4) (headline) | 1.07 s | 1.07, 1.07, 1.07 | [method](#method-refresh-color) |
| Panel update: full refresh (headline) | 1.1 s | 1.1, 1.1, 1.1 | [method](#method-refresh-full) |

## Memory and CPU

| Metric | Median | Runs | Method |
| --- | --- | --- | --- |
| Memory the kernel manages | 1962 MB | 1962, 1962, 1962 | [method](#method-mem-total) |
| Free memory at the idle desktop (headline) | 1288 MB | 1289, 1288, 1288 | [method](#method-mem-available-idle) |
| Free memory with Brave open (headline) | 918 MB | 911, 918, 918 | [method](#method-mem-available-brave) |
| Brave's memory (all processes, PSS) | 468 MB | 468, 468, 468 | [method](#method-brave-pss) |
| CPU idle at the desktop (headline) | 99% | 99, 99, 98.9 | [method](#method-cpu-idle) |

## Methods

<a id="method-start-to-os"></a>

**Restart to the usable desktop (start to OS)** (32.94 s, median of 3, 2026-12-25). A real restart from the omarkable desktop: `systemctl reboot` over SSH, timed on the computer from the command until the panel image (the bridge's `dump`, polled about 5 times a second from the moment SSH answers) shows the bar. Tablet times are put on the computer's clock with SYNC lines (CLOCK_BOOTTIME read on the tablet, stamped on arrival; the smallest offset wins). Includes the old system's shutdown and the firmware, so a start from power-off is shorter by the shutdown time. The usable desktop is the bar complete: the first panel image whose bar has at least 95 % of the dark pixels it settles at (the dump is polled until the bar has not changed for 3 s); the first bar items come about 4 s earlier. Conditions: on cable: True.

<a id="method-start-to-bar-first"></a>

**Restart to the first bar items on the panel** (28.73 s, median of 6, 2026-12-25). A real restart from the omarkable desktop: `systemctl reboot` over SSH, timed on the computer from the command until the panel image (the bridge's `dump`, polled about 5 times a second from the moment SSH answers) shows the bar. Tablet times are put on the computer's clock with SYNC lines (CLOCK_BOOTTIME read on the tablet, stamped on arrival; the smallest offset wins). Includes the old system's shutdown and the firmware, so a start from power-off is shorter by the shutdown time. Here the first panel image with any of the bar's items (more than 3000 dark pixels along its edge). Conditions: on cable: True.

<a id="method-poweron-to-desktop"></a>

**Power-on to the usable desktop (ESTIMATE)** (28.88 s, median of 3, 2026-12-25). Firmware and kernel loading plus the kernel start to the usable desktop, per restart: what a start from power-off takes once the power key is pressed (the key's own hold time not counted). An estimate because a cold start was not timed (nobody at the tablet to press the key). Conditions: on cable: True.

<a id="method-kernel-to-desktop"></a>

**Kernel start to the usable desktop** (24.71 s, median of 3, 2026-12-25). CLOCK_BOOTTIME on the tablet (0 = the kernel's clock starts) when the panel image first showed the bar, same runs as the restart. Firmware (SPL, Arm Trusted Firmware, OP-TEE, U-Boot) and loading the kernel come before it. Conditions: on cable: True.

<a id="method-firmware"></a>

**Firmware and kernel loading (ESTIMATE)** (4.17 s, median of 6, 2026-12-25). The time from the restart command to the kernel's clock starting (SYNC lines), minus the shutdown part below: SPL, Arm Trusted Firmware, OP-TEE, U-Boot, loading and unpacking the kernel (plus systemd's last shutdown steps after journald stops). Conditions: on cable: True.

<a id="method-shutdown"></a>

**Shutdown part of the restart** (3.88 s, median of 6, 2026-12-25). The previous boot's last journal entry (`journalctl -b -1`), on the computer's clock through SYNC lines taken before the restart, minus the restart command's time (systemd's last steps after journald stops are not in it). Conditions: on cable: True.

<a id="method-start-to-os-from-remarkable"></a>

**From the reMarkable software to the usable omarkable desktop** (57.68 s, median of 3, 2026-12-25). From the reMarkable software running (xochitl up for 30 s) to the omarkable bar on the panel: `install-full.sh switch` (the dry run), then exactly the command it prints (the plan id and the phrase), which is what the Type Folio chord launcher runs; then the restart, timed like the restart above. The usable desktop is the bar complete: the first panel image whose bar has at least 95 % of the dark pixels it settles at (the dump is polled until the bar has not changed for 3 s); the first bar items come about 4 s earlier. Conditions: on cable: True.

<a id="method-switch-plan"></a>

**Switch: the dry run (plan)** (12.87 s, median of 3, 2026-12-25). From the reMarkable software running (xochitl up for 30 s) to the omarkable bar on the panel: `install-full.sh switch` (the dry run), then exactly the command it prints (the plan id and the phrase), which is what the Type Folio chord launcher runs; then the restart, timed like the restart above. Conditions: on cable: True.

<a id="method-switch-execute"></a>

**Switch: performing the plan until the reMarkable side goes down** (14.55 s, median of 3, 2026-12-25). From the reMarkable software running (xochitl up for 30 s) to the omarkable bar on the panel: `install-full.sh switch` (the dry run), then exactly the command it prints (the plan id and the phrase), which is what the Type Folio chord launcher runs; then the restart, timed like the restart above. Conditions: on cable: True.

<a id="method-switch-kernel-to-desktop"></a>

**Switch: kernel start to the usable desktop** (24.86 s, median of 3, 2026-12-25). CLOCK_BOOTTIME on the tablet (0 = the kernel's clock starts) when the panel image first showed the bar, same runs as the restart. Firmware (SPL, Arm Trusted Firmware, OP-TEE, U-Boot) and loading the kernel come before it. Conditions: on cable: True.

<a id="method-to-remarkable"></a>

**Restart into the reMarkable software (until xochitl runs)** (21.65 s, median of 2, 2026-12-25). `omarkable-reboot-to-remarkable --yes` in full mode, timed on the computer until `systemctl is-active xochitl` answers active on the reMarkable side (polled once a second; xochitl then still draws its own first screen). Conditions: on cable: True.

<a id="method-systemd-kernel"></a>

**systemd-analyze: kernel** (0.31 s, median of 6, 2026-12-25). `systemd-analyze time` after each restart (kernel and userspace; no firmware figure on this board). Conditions: on cable: True.

<a id="method-systemd-userspace"></a>

**systemd-analyze: userspace** (19.53 s, median of 6, 2026-12-25). `systemd-analyze time` after each restart (kernel and userspace; no firmware figure on this board). Conditions: on cable: True.

<a id="method-sd-session-start"></a>

**systemd: the desktop service starts** (9.19 s, median of 6, 2026-12-25). `systemd-analyze critical-chain omarkable-session.service` and `blame` after each restart (raw output in `tools/bench/results/2026-12-25-perf/raw/systemd-analyze.txt`): the desktop service waits for omarkable-storage, which opens the home on the reMarkable's data partition with the reMarkable's own key (OP-TEE) and is the longest step before it; userspace times count from systemd's start. Conditions: on cable: True.

<a id="method-sd-storage"></a>

**systemd: opening the home (omarkable-storage)** (5.28 s, median of 6, 2026-12-25). `systemd-analyze critical-chain omarkable-session.service` and `blame` after each restart (raw output in `tools/bench/results/2026-12-25-perf/raw/systemd-analyze.txt`): the desktop service waits for omarkable-storage, which opens the home on the reMarkable's data partition with the reMarkable's own key (OP-TEE) and is the longest step before it; userspace times count from systemd's start. Conditions: on cable: True.

<a id="method-disk-seq-read"></a>

**Sequential read (home, encrypted)** (300.6 MB/s, median of 3, 2026-12-25). fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and folder are deleted after each run. Conditions: on cable: True.

<a id="method-disk-seq-write"></a>

**Sequential write (home, encrypted)** (189.8 MB/s, median of 3, 2026-12-25). fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and folder are deleted after each run. Conditions: on cable: True.

<a id="method-disk-rand-read-qd32"></a>

**Random 4K read, queue depth 32** (9586 IOPS, median of 3, 2026-12-25). fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and folder are deleted after each run. Conditions: on cable: True.

<a id="method-disk-rand-write-qd32"></a>

**Random 4K write, queue depth 32** (4018 IOPS, median of 3, 2026-12-25). fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and folder are deleted after each run. Conditions: on cable: True.

<a id="method-disk-rand-read-qd1"></a>

**Random 4K read, queue depth 1** (3187 IOPS, median of 3, 2026-12-25). fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and folder are deleted after each run. Conditions: on cable: True.

<a id="method-disk-raw-read"></a>

**Sequential read (raw eMMC)** (247.2 MB/s, median of 3, 2026-12-25). `dd if=/dev/mmcblk0 of=/dev/null bs=1M count=512 skip=2048 iflag=direct`: the eMMC itself, read only, with no file system and no encryption in between. Conditions: on cable: True.

<a id="method-wifi-down"></a>

**Wi-Fi download (LAN peer to tablet)** (300.3 Mbit/s, median of 3, 2026-12-25). iperf3 3 between the tablet (client) and a Mac mini on the same home network (server; the mini wired to the router), 10 s per direction, one TCP stream, default window; the receiver's figure. The tablet's signal and bit rate from `iw dev wlan0 link` around the runs. Conditions: on cable: True; wifi signal dbm: [-55.0, -59.0]; wifi freq mhz: 5180.0; wifi tx mode: HE-MCS 11; wifi width mhz: 80; wifi power save: off.

<a id="method-wifi-up"></a>

**Wi-Fi upload (tablet to LAN peer)** (177.3 Mbit/s, median of 3, 2026-12-25). iperf3 3 between the tablet (client) and a Mac mini on the same home network (server; the mini wired to the router), 10 s per direction, one TCP stream, default window; the receiver's figure. The tablet's signal and bit rate from `iw dev wlan0 link` around the runs. Conditions: on cable: True; wifi signal dbm: [-55.0, -59.0]; wifi freq mhz: 5180.0; wifi tx mode: HE-MCS 11; wifi width mhz: 80; wifi power save: off.

<a id="method-internet-download"></a>

**Internet download (one file from a CDN)** (30.55 MB/s, median of 3, 2026-12-25). One `curl` download of 99 MB from Cloudflare's speed test endpoint (`https://speed.cloudflare.com/__down?bytes=99000000`; it refuses 100 MB and more) over Wi-Fi to /dev/null, curl's own average speed, so it includes the connection setup and TCP's ramp-up. The home's own internet link, not only the tablet, sets this number. Conditions: on cable: True; wifi signal dbm: [-55.0, -59.0]; wifi freq mhz: 5180.0; wifi tx mode: HE-MCS 11; wifi width mhz: 80; wifi power save: off.

<a id="method-wifi-signal"></a>

**Wi-Fi signal during the tests** (-57 dBm, median of 2, 2026-12-25). `iw dev wlan0 link` signal before and after the iperf3 runs. Conditions: wifi signal dbm: [-55.0, -59.0]; wifi freq mhz: 5180.0; wifi tx mode: HE-MCS 11; wifi width mhz: 80; wifi power save: off.

<a id="method-usb-to-tablet"></a>

**USB cable: scp to the tablet** (30.4 MB/s, median of 3, 2026-12-25). `scp` of a 100 MB file of random bytes between the computer (a MacBook) and the tablet over the USB-C cable (the USB Ethernet gadget), to the tablet's RAM (`/tmp`) and back, timed on the computer; SSH's cipher in the conditions. Conditions: on cable: True; ssh cipher: chacha20-poly1305@openssh.com.

<a id="method-usb-from-tablet"></a>

**USB cable: scp from the tablet** (27.5 MB/s, median of 3, 2026-12-25). `scp` of a 100 MB file of random bytes between the computer (a MacBook) and the tablet over the USB-C cable (the USB Ethernet gadget), to the tablet's RAM (`/tmp`) and back, timed on the computer; SSH's cipher in the conditions. Conditions: on cable: True; ssh cipher: chacha20-poly1305@openssh.com.

<a id="method-launch-foot"></a>

**Terminal (foot): first frame on the panel** (0.51 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-foot-settled"></a>

**Terminal (foot): panel settled** (5.85 s, median of 3, 2026-12-25). Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's fast updates and its gray cleanup pass (1 s after the last change) are all done. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-brave"></a>

**Brave: first frame on the panel** (2.7 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-xournalpp"></a>

**Xournal++: first frame on the panel** (2.03 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-xournalpp-settled"></a>

**Xournal++: panel settled** (7.81 s, median of 3, 2026-12-25). Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's fast updates and its gray cleanup pass (1 s after the last change) are all done. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-koreader"></a>

**KOReader: first frame on the panel** (1.28 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-koreader-settled"></a>

**KOReader: panel settled** (8.35 s, median of 3, 2026-12-25). Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's fast updates and its gray cleanup pass (1 s after the last change) are all done. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-grid"></a>

**App grid: first frame on the panel** (0.43 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-grid-settled"></a>

**App grid: panel settled** (13.93 s, median of 3, 2026-12-25). Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's fast updates and its gray cleanup pass (1 s after the last change) are all done. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-settings"></a>

**Settings: first frame on the panel** (0.94 s, median of 3, 2026-12-25). The app started the way the session starts it (`swaymsg exec`, or the resident grid for the app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame after the start, which is when the panel starts to show the app (/proc/interrupts polled every 5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not count). One warm-up start first, so the files are in the page cache (a warm start). Brave with a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, killed without saving. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-launch-settings-settled"></a>

**Settings: panel settled** (11.07 s, median of 3, 2026-12-25). Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's fast updates and its gray cleanup pass (1 s after the last change) are all done. Conditions: on cable: True; page cache: warm (one start before the measured runs).

<a id="method-pen-latency-p50"></a>

**Pen to ink, median (p50)** (68.8 ms, median of 3, 2026-12-25). `apps/pen/tests/pen-panel.py write` (docs/pen.md): 4 handwriting-like strokes, 724 synthetic pen reports at 240 Hz written into the real pen node, so they take the real path (the bridge's pen reader, libinput, sway, Xournal++, screencopy). The bridge's own latency per report, evdev event to the swap that holds its ink; the panel starts driving about 70 to 130 ms after the swap (docs/pen.md). Higher than the 55.8 ms (p50) of docs/pen.md, which was measured at interface scale 2 and color off; which of the differences (scale 1.75 here, color all) costs the time was not isolated. Conditions: on cable: True.

<a id="method-pen-latency-p90"></a>

**Pen to ink, p90** (89 ms, median of 3, 2026-12-25). `apps/pen/tests/pen-panel.py write` (docs/pen.md): 4 handwriting-like strokes, 724 synthetic pen reports at 240 Hz written into the real pen node, so they take the real path (the bridge's pen reader, libinput, sway, Xournal++, screencopy). The bridge's own latency per report, evdev event to the swap that holds its ink; the panel starts driving about 70 to 130 ms after the swap (docs/pen.md). Higher than the 55.8 ms (p50) of docs/pen.md, which was measured at interface scale 2 and color off; which of the differences (scale 1.75 here, color all) costs the time was not isolated. Conditions: on cable: True.

<a id="method-refresh-pen"></a>

**Panel update: pen (mode 0)** (0.36 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-refresh-mono"></a>

**Panel update: fast mono (mode 1)** (0.46 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-refresh-fast"></a>

**Panel update: fast, typing (mode 2)** (0.5 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-refresh-gray"></a>

**Panel update: gray (mode 3)** (0.62 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-refresh-color"></a>

**Panel update: color (mode 4)** (1.07 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-refresh-full"></a>

**Panel update: full refresh** (1.1 s, median of 3, 2026-12-25). The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color). Conditions: on cable: True; session: stopped for the test (only one display engine may drive the panel).

<a id="method-mem-total"></a>

**Memory the kernel manages** (1962 MB, median of 3, 2026-12-25). `/proc/meminfo` MemTotal (2 GB fitted; the rest is reserved by firmware and the kernel).

<a id="method-mem-available-idle"></a>

**Free memory at the idle desktop** (1288 MB, median of 3, 2026-12-25). `/proc/meminfo` MemAvailable (memory programs can still get without swapping) at the idle desktop after a restart, 3 readings 20 s apart. Conditions: on cable: True.

<a id="method-mem-available-brave"></a>

**Free memory with Brave open** (918 MB, median of 3, 2026-12-25). MemAvailable 30 s after Brave was started with a Wikipedia article (the launch runs), and the proportional set size (PSS, shared pages split between the processes that use them) of all of Brave's processes from `/proc/PID/smaps_rollup`. With Brave open the panel did not settle within 30 s (about 80 display frames a second went on), so Brave has no settled time. Conditions: on cable: True.

<a id="method-brave-pss"></a>

**Brave's memory (all processes, PSS)** (468 MB, median of 3, 2026-12-25). MemAvailable 30 s after Brave was started with a Wikipedia article (the launch runs), and the proportional set size (PSS, shared pages split between the processes that use them) of all of Brave's processes from `/proc/PID/smaps_rollup`. With Brave open the panel did not settle within 30 s (about 80 display frames a second went on), so Brave has no settled time. Conditions: on cable: True.

<a id="method-cpu-idle"></a>

**CPU idle at the desktop** (99%, median of 3, 2026-12-25). `/proc/stat`: idle plus iowait share of all four cores over 60 s at the idle desktop (the minute clock and the SSH session that measured included). Conditions: on cable: True.
