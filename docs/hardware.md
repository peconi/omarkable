# reMarkable Paper Pro hardware: what is inside, and what omarkable can use

This page describes the hardware of the reMarkable Paper Pro (codename `ferrari`) block by block: the NXP i.MX 8M Mini system on chip, every chip on the board that Linux can see, the storage layout and boot slots, the display path, what the stock reMarkable kernel turns on, and how omarkable can use each part. It is written for users, contributors and coding agents, so that nobody has to rediscover the tablet. Every claim carries a label and a source, and claims borrowed from other projects are checked against the tablet or a primary source before we repeat them.

This is a living document (AGENTS.md): any change that learns, measures or corrects a hardware fact updates this page in the same commit, with its label, how it was read and the date.

Facts as of 2026-12-25: stock OS 3.29.1.0 (Codex Linux 6.0.112) on reMarkable's kernel `6.12.49+git-imx8mm-ferrari-geadc2c7b4701`, and omarkable's full mode on either that kernel or omarkable's own (`6.12.49-omarkable-3.29.1.0`, built from reMarkable's published source, releases `v6.12.49-omk1` to `omk3`), read on one tablet in Developer Mode with read-only commands unless a row says otherwise. [Readings behind this page](#11-readings-behind-this-page) says which OS and kernel each reading came from. No serial numbers, MAC addresses, Bluetooth addresses or keys appear on this page.

Labels:

- **VERIFIED**: read or measured on the tablet (the command or file is named), or read in a primary source: reMarkable's published kernel or U-Boot source for 3.29.1.0, NXP's data sheet, the vendor driver, the vendor's own scripts on the tablet.
- **SOURCE CLAIM**: stated by a maker (reMarkable, NXP, a chip vendor) and not measured by us.
- **ESTIMATE**: arithmetic on measured numbers, with the assumptions stated.
- **CONFIRMS / CONTRADICTS / UNVERIFIED `<source>`**: a claim another project published, after we checked it (see [Prior work](#9-prior-work-and-how-their-claims-held-up)).
- **UNKNOWN**: not established yet; the page says what would settle it. [Section 12](#12-still-unknown) collects them.

Run the same inventory on your own tablet: `sh tools/hw-probe/probe.sh` (read-only, BusyBox compatible, prints no identifiers). Battery drain: `sh tools/hw-probe/power-sample.sh 60 label`.

## Quick facts

| Topic | Fact | Status |
| --- | --- | --- |
| SoC | NXP i.MX 8M Mini **QuadLite** (`MIMX8MM5`): 4 x Cortex-A53 up to 1.8 GHz, video engine fused off; Vivante GC600 GPU (OpenGL ES 2.0 through etnaviv), off in reMarkable's device tree and slower than the CPU path for this panel ([2.1](#21-which-imx-8m-mini-this-is), [2.3](#23-can-we-use-the-graphics-hardware)) | VERIFIED (fuse read, booted GPU kernel), 2026-12-25 |
| Memory | 2 GiB LPDDR4, 1962 MB for Linux; the bus runs 3000 MT/s or 100 MT/s, and only the USB controller holds it high while idle, for as long as a cable is in ([8.3](#83-the-knobs-a-power-profile-can-turn)) | VERIFIED 2026-12-25 |
| Storage | 58.3 GiB Kingston eMMC (HS400): `data` 100 MiB, `root_a` 4 GiB, `root_b` 4 GiB, encrypted `swap` 1.6 GiB, encrypted `home` 48.7 GiB, plus one 4 MiB boot partition per slot ([4.9](#49-the-emmc-layout-and-the-ab-slots)) | VERIFIED |
| Boot slots | the eMMC `PARTITION_CONFIG` picks the slot; SPL counts failed starts per slot in battery-backed SNVS registers and switches slots at 3, so a counter armed at 2 gives a new system exactly one attempt ([4.9](#49-the-emmc-layout-and-the-ab-slots)) | VERIFIED (U-Boot source, every armed full-mode start) |
| Home encryption | dm-crypt AES-128-XTS on the CPU with a CAAM "trusted" key that reMarkable's OP-TEE PKCS#11 token releases at every start without user input; the token locks after 7 failed logins ([5.6](#56-the-home-partitions-key-how-it-is-opened)) | VERIFIED 2026-12-25; the 7-try lock SOURCE CLAIM (OP-TEE source) |
| Display | 1620 x 2160 color e-ink driven by reMarkable's closed userspace engine (`libqsgepaper`); its modes 3 and 4 colorize every 16 x 16 tile that holds a color pixel, modes 1 and 2 never show color; the e-paper power IC blocks a suspend for 30 s after each update ([4.10](#410-the-display-path)) | VERIFIED (engine code, panel-state image, a person at a test card) |
| Input | Elan SPI digitizer for touch (10 fingers) and the Marker (pressure, tilt, eraser); Type Folio over the pogo pins through a microcontroller on a UART (not USB); Hall sensors for the folio cover and the pen holder; LIS2DW12 accelerometer with orientation events ([4.11](#411-the-type-folio-and-the-marker), [4.8](#48-orientation-sensing-and-auto-rotation)) | VERIFIED |
| Radios | NXP IW611: Wi-Fi 6 1x1 on 2.4 and 5 GHz up to 80 MHz, WPA3 (SAE), Wake-on-WLAN, power save on by default; Bluetooth through the stock driver once loaded; a separate NXP CTN730 NFC charger for the Marker ([7](#7-wi-fi-and-bluetooth)) | VERIFIED (`iw phy`, DT, driver) |
| USB | one USB-C port, USB 2.0 High Speed, no Power Delivery; dual role in the driver (host mode not yet tried with a device); the tablet is a USB network card by default and a USB drive with omarkable's kernel `v6.12.49-omk3` ([6](#6-usb-both-ways)) | VERIFIED 2026-12-25 |
| Power | 2-cell Li-ion, about 21.6 Wh; awake and idle about 0.85 to 1.4 W with the memory bus free to scale (ESTIMATE, 15 to 25 h); suspend to RAM (`deep`), woken by the RTC in every test, with the power key and the folio cover enabled as wake sources; every drain figure so far was measured on the USB cable ([8](#8-power-battery-drain-profiles-refresh-levels)) | VERIFIED / ESTIMATE |
| Start time | 15.6 s from the kernel's start to the lock screen; with the home on the data partition, 24.7 s from the kernel's start to the complete bar and 32.9 s for a whole restart ([5.4](#54-boot-chain)) | VERIFIED 2026-12-25 |
| Developer Mode | Settings > General > Paper tablet > Software > Advanced > Developer mode (erases the tablet once); root SSH at `10.11.99.1` over USB-C; the early boot chain stays under secure boot, an unsigned kernel starts ([5.4](#54-boot-chain)) | VERIFIED / SOURCE CLAIM (reMarkable) |

## Contents

1. [At a glance](#1-at-a-glance)
2. [The chip, block by block](#2-the-chip-nxp-imx-8m-mini-block-by-block) (graphics: [2.3](#23-can-we-use-the-graphics-hardware))
3. [What reMarkable bought but does not use](#3-what-remarkable-bought-but-does-not-use)
4. [Every chip on the board](#4-every-chip-on-the-board) (auto-rotation: [4.8](#48-orientation-sensing-and-auto-rotation); storage and slots: [4.9](#49-the-emmc-layout-and-the-ab-slots); display path and color: [4.10](#410-the-display-path); Type Folio and Marker: [4.11](#411-the-type-folio-and-the-marker))
5. [Security hardware](#5-security-hardware-caam-op-tee-snvs-fuses) (boot chain and start time: [5.4](#54-boot-chain); the home partition's key: [5.6](#56-the-home-partitions-key-how-it-is-opened))
6. [USB both ways](#6-usb-both-ways)
7. [Wi-Fi and Bluetooth](#7-wi-fi-and-bluetooth)
8. [Power: battery, drain, profiles, refresh levels](#8-power-battery-drain-profiles-refresh-levels) (suspend and wake: [8.6](#86-suspend-and-wake))
9. [Prior work, and how their claims held up](#9-prior-work-and-how-their-claims-held-up)
10. [Sources](#10-sources)
11. [Readings behind this page](#11-readings-behind-this-page)
12. [Still unknown](#12-still-unknown)

## 1. At a glance

The most useful things we found. Rows 1 to 10 come from the first survey (2026-12-24), ordered by value to omarkable; rows 11 to 13 from the work since. Value and effort are our estimates.

| # | Finding | Value | Effort | Status |
| --- | --- | --- | --- | --- |
| 1 | The CAAM crypto engine is on and usable from Linux: a hardware RNG feeding `/dev/hwrng`, AES/RSA in hardware, CAAM-sealed kernel "trusted" keys (`trusted.source=caam`) and black keys through `/dev/caam-keygen`. A key sealed by CAAM opens only on this one chip, so a PIN-protected key for omarkable's own encryption cannot be brute-forced on a copied disk. | high | low to medium | VERIFIED (driver bound, `/proc/crypto`, `/dev/caam-keygen`, kernel command line) |
| 2 | USB-C host mode is already wired in the stock kernel: the Type-C port reports dual-role, switches the charger into a 5 V boost (500 mA limit) and the USB controller into host. The stock kernel lacks the class drivers (no `usb-storage`, no FAT or exFAT, no USB network adapters, no `hidraw`), and USB storage, FAT and `hidraw` cannot be added to it as plain modules (they need code in the kernel image). omarkable's own kernel has them all since `v6.12.49-omk3`; each module loaded on the tablet (section 6.3). | high | done in omarkable's kernel; untested with a device | VERIFIED (fusb303b driver source, DT, `ferrari_defconfig`, omarkable-kernel test log 2026-12-25); not yet tried with a device plugged in |
| 3 | The tablet can appear to a computer as more than a network card: the kernel's USB gadget layer offers NCM, ECM, RNDIS, EEM and FunctionFS. A real USB drive needs the configfs mass-storage function, a bool that selects code into the kernel image: omarkable's kernel `v6.12.49-omk3` builds it in, and Settings > USB > Drive was verified with a Mac (macOS first asks "Allow accessory to connect?"). MTP through FunctionFS is left out on purpose (macOS has no MTP support of its own). | high | done in omarkable's kernel | VERIFIED (`ferrari_defconfig`, configfs, Drive mounted on a Mac 2026-12-25) |
| 4 | Sleep is the biggest power lever: the stock kernel has autosleep with wake locks, suspend to RAM (`deep`) and hibernation, and reMarkable logs battery percent around every sleep. omarkable's full mode now sleeps after an idle time, on the power key and on closing the folio; the display engine survives the resume, and the e-paper power IC blocks a suspend for 30 s after each panel update (section 8.2). | high | done in full mode | VERIFIED (`/sys/power`, `sleep_monitor` source, a 64 s suspend woken by the RTC, 2026-12-25) |
| 5 | The memory bus scales between 3000 MT/s (DRAM rail 0.95 V) and 100 MT/s (0.80 V), and only one driver holds it up while the tablet is idle: the USB controller, for as long as a cable to a computer or a charger is in. So every reading over the cable showed "High" only, while on battery the bus already sits at 100 MT/s whenever the panel is still; a forced-High against a scaling idle desktop (USB data off, same minute) drew 2058 against 1592 mW at the charger input. At 100 MT/s memory is about 17 times slower, which on omarkable's kernel `v6.12.49-omk1` made a key typed after a pause reach the screen in a median 318 ms instead of 26 ms; `v6.12.49-omk2` raises the bus on every input event (a median 75.5 ms), shows who holds the bus (`busfreq/holders`) and has a switch to let the USB controller stop holding it (section 8.3). | high | done (kernel `v6.12.49-omk2`) | VERIFIED (`busfreq` `time_in_mode` and `holders`, DRAM rail, driver source, measurements in full mode, 2026-12-25) |
| 6 | The stock UI's auto-rotation comes from an ST LIS2DW12 accelerometer whose own orientation detector raises an event only on a change (plus double tap and wake-on-motion events); two Hall sensors report the folio cover and the pen holder. Auto-rotation with a lock, keyboard-locks-landscape and cover-closed sleep are cheap to build (section 4.8). | medium | low | VERIFIED (DT, IIO device names, input devices, `xochitl`'s open files) |
| 7 | The GPU (GCNanoUltra 3D, which etnaviv calls GC600, and a 2D core) exists but is switched off in reMarkable's device tree. Full mode's `omarkable-gpu` kernel switches the 3D core on: etnaviv binds it and Mesa gives OpenGL ES 2.0. On this panel path it makes things slower, not faster (every frame is read back to the CPU for the bridge), so Graphics acceleration is an off-by-default Settings row that Performance does not turn on; turned on, it is the measured configuration: the GPU kernel with sway drawing on GLES2 (section 2.3). | low (measured) | done (kernel choice, Settings row) | VERIFIED 2026-12-25 (booted, measured) |
| 8 | Wi-Fi 6 radio (NXP IW611, dual-band, one stream, up to 80 MHz channels, WPA3 SAE, 5 GHz DFS and U-NII-4 channels listed by the driver) with firmware power save on by default, host-sleep features (ARP offload in firmware) and Wake-on-WLAN triggers (magic packet, patterns, disconnect, GTK rekey failure). | medium | low | VERIFIED (DT, driver, `iw phy` and `iw dev wlan0 get power_save` on the stock OS 2026-12-25); Bluetooth 5.4 SOURCE CLAIM (NXP) |
| 9 | The video engine (Hantro decode and H.264 encode) is off in the device tree and has no driver; on e-ink it would only help video thumbnails. | low | high | VERIFIED off |
| 10 | The Cortex-M4 coprocessor has no device-tree node, no remoteproc driver and no firmware; reMarkable uses a separate microcontroller ("HWMON", on a UART) for the keyboard, wakeups and sensors instead. | low | high | VERIFIED (DT, `ferrari_defconfig`) |
| 11 | The panel shows color without any flag: reMarkable's display engine colorizes every 16 x 16 tile that holds a color pixel in its UI and Content modes (3 and 4) through a 33 x 33 x 33 lookup table, and never in its fast modes (1 and 2). A color pass takes longer (177 display frames in 2.07 s against 138 in 1.62 s for the fast pass of the same card), so omarkable keeps color in zones (section 4.10). | high | done (panel bridge) | VERIFIED (engine disassembly, the engine's panel-state image, the operator at a test card, 2026-12-25) |
| 12 | The stock encrypted home (48.7 GiB, 34 GB free) can be opened from a second OS with reMarkable's own key: the stock `tee-supplicant` and `homekey load` from a read-only mount of the stock slot, then the stock dm table, never `keystore init` or `homecryptor`. Full mode keeps its home there (section 5.6). | high | done (full mode) | VERIFIED (read-only probe, then in use at every full-mode start, 2026-12-25) |
| 13 | A second OS on the spare slot is safe to try: with its failed-start counter armed at 2, SPL gives it exactly one start, and anything short of a working system falls back to the reMarkable OS (section 4.9). | high | done (installer, kernel choice, launcher) | VERIFIED (U-Boot source; every armed start into full mode logged `part-b-errcnt 3` and was then acknowledged) |

## 2. The chip: NXP i.MX 8M Mini, block by block

### 2.1 Which i.MX 8M Mini this is

| Property | Value | Status |
| --- | --- | --- |
| SoC | NXP i.MX 8M Mini, `soc_id` `i.MX8MM`, silicon revision 1.0 | VERIFIED (`/sys/devices/soc0`) |
| Cores | 4 x Cortex-A53 (r0p4, part 0xd03) | VERIFIED (`/proc/cpuinfo`) |
| Speed grade | 1.8 GHz: the 1.8 GHz operating point is enabled, which NXP's cpufreq driver allows only when the speed-grade fuse permits it (`opp-supported-hw <0x8 0x3>`) | VERIFIED (cpufreq, `drivers/cpufreq/imx-cpufreq-dt.c`, `imx8mm.dtsi`) |
| Speed and temperature fuses | the kernel's cpufreq driver reads `speed grade 3 mkt segment 0`: the 1.8 GHz grade, market segment 0 = consumer, junction 0 to 95 °C; the CPU thermal zone trips at 85 °C (passive) and 95 °C (critical); idle reading 40 °C | VERIFIED (kernel log `imx-cpufreq-dt`, `/sys/class/thermal`, full mode 2026-12-25); grade name SOURCE CLAIM (NXP IMX8MMCEC, Table 2) |
| Quad or QuadLite | **QuadLite** (`MIMX8MM5`): four Cortex-A53 cores, video engine fused off. Read on 2026-12-25 from the variant fuse U-Boot itself decodes (OCOTP `TESTER4`, `get_cpu_variant_type()` in `arch/arm/mach-imx/imx8m/soc.c`): `0x001e0000`, bits 1:0 = 0 (four cores), bits 20:18 = 7 (Lite). Read-only, never written: omarkable's own kernel exposes the fuse map as `/sys/bus/nvmem/devices/imx-ocotp0/nvmem` with the OCOTP registered read-only and without a write operation (omarkable-kernel `patches/0003`, `tools/ocotp-variant.sh`); the offset mapping was checked against `soc0/serial_number` and against the speed grade the kernel logs (`TESTER3` `0x60000300`: grade 3, segment 0). The stock kernel has no nvmem sysfs, and a device-tree probe cannot answer: reMarkable's U-Boot replaces NXP's `ft_system_setup()` (the code that would disable the video-engine nodes on a Lite part) with one that only adds the OP-TEE node (`board/reMarkable/ferrari/ferrari.c`). Details and output: omarkable-kernel `docs/testing.md`, "Results 2026-12-25". | VERIFIED (fuse read, full mode on omarkable's kernel, 2026-12-25) |
| Package | 14 x 14 mm FCBGA, 0.5 mm pitch | SOURCE CLAIM (NXP IMX8MMCEC) |
| Board revision | PCB revision E or later: the running device tree has the I2C multiplexer (`/i2cmux`), which reMarkable's rev C and D trees delete (`ferrari-legacy-i2c.dtsi`); the rev E and F trees are identical. The kernel image carries trees for rev C to F and U-Boot picks one by PCB revision. | VERIFIED (`/proc/device-tree`, `ferrari.its`, the rev DTS files) |

### 2.2 Blocks

"In this tablet" is the device-tree status in reMarkable's `ferrari.dtsi` plus what the running kernel bound (`/sys/bus/platform/drivers`). "Stock kernel" is reMarkable's `ferrari_defconfig` for 3.29.1.0.

| Block (NXP data sheet IMX8MMCEC) | In this tablet | Stock kernel | How omarkable can use it | Value / effort |
| --- | --- | --- | --- | --- |
| 4 x Cortex-A53 up to 1.8 GHz, 32 + 32 KB L1 each, 512 KB L2, NEON, Armv8 crypto extensions (AES, PMULL, SHA1, SHA2) | on; operating points 600 MHz at 0.70 V, 1200 MHz at 0.85 V, 1800 MHz at 1.00 V; governor `schedutil`; 246 µs switch latency | `cpufreq-dt` + `imx-cpufreq-dt`; governors conservative, ondemand, userspace, powersave, performance, schedutil | power profiles cap the top frequency and pick the governor (section 8); dm-crypt and TLS already use the AES instructions | high / low |
| CPU idle states | `WFI` (1 µs) and `cpu-pd-wait` (core power-down, 1.7 ms exit, 2.7 ms residency) | `psci_idle`, `menu` governor | already used; nothing to do | n/a |
| Cortex-M4F 400 MHz, 16 + 16 KB cache, 256 KB TCM | no device-tree node; the messaging unit `mailbox@30aa0000` is `okay` but no driver is bound; no `/sys/class/remoteproc` | no `CONFIG_IMX_REMOTEPROC`, no RPMsg | could run a sensor or wake-up loop while the A53 cores sleep, but needs our own kernel, a DT node and M4 firmware; reMarkable already has an external microcontroller doing that job | low / high |
| DRAM controller: LPDDR4 up to 1.5 GHz (3000 MT/s) | LPDDR4 at 3000 MT/s; U-Boot trains set points 3000, 400 and 100 MT/s, and reMarkable's `busfreq` uses two of them: High (3000 MT/s, rail 0.95 V) and Low (100 MT/s with the DRAM PLL bypassed, rail 0.80 V; its "Audio" mode is the same point). Low one second after the last high request is released: at idle on battery, never while a USB cable is in (the USB controller holds High) | `busfreq-imx8mq` built in; omarkable's kernel adds `busfreq/holders` and an input boost | done: section 8.3 | high / done |
| DDR performance counters (`ddr-pmu@3d800000`) | `okay` | built in (perf PMU) | measure memory bandwidth per mode with `perf` | low / low |
| GPU 3D: Vivante GCNanoUltra (etnaviv reads it as GC600, revision 4653) | `gpu@38000000` `disabled`, no driver bound, no `/dev/dri/renderD*` | no `CONFIG_DRM_ETNAVIV`, no galcore | full mode, `omarkable-gpu` kernel: etnaviv, `/dev/dri/renderD128`, Mesa `Vivante GC600 rev 4653`, OpenGL ES 2.0; measured slower than the CPU path for the panel (section 2.3) | low / done |
| GPU 2D: Vivante GC320 per NXP (etnaviv reads it as GC520, revision 5341) | same node, `disabled` | none | left off in the `omarkable-gpu` device trees: Mesa and wlroots use only the 3D core, and the bridge's own work per update is a median 0.4 ms (section 2.3), so there is nothing to give it | none / not done |
| VPU: Hantro G1 (H.264, VP8 decode), G2 (HEVC, VP9 decode), H1 (H.264, VP8 encode), 1080p60 | `vpu_g1`, `vpu_g2`, `vpu_h1`, `vpu_v4l2` and `blk-ctrl@38330000` all `disabled`; fused off on this unit (a QuadLite, section 2.1) | `# CONFIG_MXC_HANTRO is not set` | video thumbnails at most; an e-ink panel cannot show video | low / high |
| LCDIF display controller + 4-lane MIPI DSI | in use: LCDIF at 54 MHz pixel clock into the DSI, then a Lattice CrossLink-NX FPGA bridge into the panel; the LCDIF interrupt count in `/proc/interrupts` counts panel frames (0 while idle) | `imx8mm-lcdif`, `imx_sec_dsim_drv`, `remarkable-cumulus-panel`, `rm-cumulus-bridge` | only through reMarkable's display engine (the panel bridge, `docs/bridge.md`; section 4.10) | in use |
| MIPI CSI-2 camera input (4 lanes) | `csi@32e20000`, `mipi-csi@32e30000` `disabled`; no camera on the board | none | none | n/a |
| CAAM (crypto engine: AES, DES/3DES, RSA, ECC, hashing, true RNG, blobs, black keys) | `okay`, driver bound; job ring 2 for Linux, rings 1 and 3 `disabled` (left to the secure world) | `CONFIG_CRYPTO_DEV_FSL_CAAM=y`, CAAM trusted keys, `caam-keygen` | section 5 | high / low |
| SNVS (secure RTC, power key, battery-backed general purpose registers) | `okay`: `snvs_rtc`, `snvs_pwrkey`, `snvs_lpgpr` bound | built in | RTC wake alarms for scheduled jobs; reMarkable keeps boot state in the LPGPR registers | medium / low |
| OCOTP eFuses | `okay`, `imx_ocotp` bound | read by drivers only (no nvmem sysfs); omarkable's own kernel shows the fuse map read-only (`imx-ocotp0/nvmem`, no write operation) | read-only facts through reMarkable's `lpgpr` driver (section 5) | low / low |
| Arm TrustZone with OP-TEE | `okay`, `optee` bound, `/dev/tee0`; `tee-supplicant` runs on the stock OS, and in full mode only for the seconds the home unlock takes | `CONFIG_OPTEE=y` | sections 5.2 and 5.6 | high / done (the home key) |
| High Assurance Boot, secure JTAG, RDC | present; Developer Mode keeps the early boot chain under secure boot | n/a | nothing to use | n/a |
| Temperature sensor (TMU) | `okay`, `i.mx8mm_thermal` bound | built in | thermal readout for the bar; throttling already wired | low / low |
| 3 x watchdog | `wdog1` `okay` (resets the board through the PMIC), `wdog2` and `wdog3` `disabled` | `imx2-wdt` | systemd can feed it in full mode (`RuntimeWatchdogSec`) | low / low |
| 2 x USB 2.0 OTG with PHY | both `okay` and registered as gadget controllers; the first sits behind the USB-C port and carries the USB Ethernet gadget (RNDIS `usb0` + ECM `usb1`), or in full mode on omarkable's kernel the USB drive gadget; the second reads `not attached` | ChipIdea UDC and host, EHCI module | section 6 | high / done (device side) |
| 3 x uSDHC (eMMC 5.1 HS400, SDIO 3.0) | uSDHC1: eMMC, 8-bit; uSDHC2: Wi-Fi, 4-bit SDIO; uSDHC3 `disabled` | `sdhci-esdhc-imx` | in use | in use |
| PCIe Gen2 x1 (root complex or endpoint) | `pcie`, `pcie-ep`, `pcie-phy` `disabled`; no connector | none | none without new hardware | n/a |
| Gigabit Ethernet MAC (EEE, AVB, IEEE 1588) | `ethernet@30be0000` `disabled`; no Ethernet PHY on the board | `# CONFIG_ETHERNET is not set` | none; use a USB Ethernet adapter instead (section 6) | n/a |
| Audio: 5 x SAI, S/PDIF, 8-channel PDM microphone input | all `disabled`; no codec, speaker or microphone on the board | no sound support configured | none (Bluetooth audio needs no SAI; see section 7) | n/a |
| FlexSPI, NAND controller | `disabled` | none | none | n/a |
| 4 x UART | UART1: reMarkable's HWMON microcontroller; UART2: the kernel console (`ttymxc1`; where it is wired is UNKNOWN: test points, or the USB-C sideband pins, which GPIO names `USB_C_LOCAL_SBU1/2` and the Type-C driver's debug-accessory support hint at); UART3: Bluetooth; UART4 `disabled` | `imx-uart` | n/a | n/a |
| 4 x I2C, 3 x ECSPI | all four I2C buses in use (section 4); ECSPI2 carries the FPGA configuration port and the Elan touch and pen controller | `imx-i2c`, `spi_imx` | n/a | n/a |
| 4 x PWM | all `disabled` | none | none | n/a |
| On-chip RAM | a 128 KB `mmio-sram` region at 0x920000 is reserved | `sram` | none | n/a |

### 2.3 Can we use the graphics hardware?

| Question | Answer | Status |
| --- | --- | --- |
| Which cores | 3D: Vivante **GCNanoUltra** in NXP's words, which Mesa/etnaviv identifies from its ID register as **GC600, revision 4653**. 2D: **GC320** in NXP's data sheet, while etnaviv reads the 2D core's ID register as **GC520, revision 5341** on i.MX 8M Mini boards. | NXP names SOURCE CLAIM (IMX8MMCEC); etnaviv ids SOURCE CLAIM (etnaviv mailing list, 2024-05, and Mesa issue 10535, other i.MX 8M Mini boards) |
| State on the stock system | one NXP-style node `gpu@38000000` (`fsl,imx8mm-gpu`, written for NXP's closed galcore driver) with status `disabled`; no galcore and no etnaviv in the kernel (`CONFIG_DRM_ETNAVIV` unset, its GPU scheduler not built); no `/dev/dri/renderD*` | VERIFIED (`/proc/device-tree`, bound drivers, `ferrari_defconfig`) |
| What turning it on takes | device-tree nodes in etnaviv's form (`gpu_3d` at 0x38000000 and `gpu_2d` at 0x38008000, `vivante,gc`, with their clocks and the GPU power domains, which reMarkable's tree already describes) plus etnaviv and the DRM GPU scheduler in the kernel | VERIFIED (DT, Kconfig); the recipe was first published by android-on-remarkable-paper-pro (`kernel/gpu-etnaviv-dt.patch`); omarkable-kernel's `dts/omarkable-gpu.dtsi` (3D core only) booted on this tablet, VERIFIED 2026-12-25 |
| Full mode | yes: `omarkable-kernel set omarkable-gpu` (or Settings > Graphics acceleration) starts omarkable's kernel with the release's `fitImage-gpu`, whose device trees turn `gpu@38000000` into an etnaviv `vivante,gc` node (3D core only, GPU PLL 800 MHz, the GPU power domain); the stock slot is untouched (docs/full-mode.md section 14) | VERIFIED 2026-12-25: `etnaviv-gpu 38000000.gpu: model: GC600, revision: 4653`, `/dev/dri/renderD128`, boot acknowledged; runtime PM keeps the core suspended while nothing uses it |
| Light mode | not without changing reMarkable's kernel or device tree on the stock slot, which light mode never does. One untested middle path: the stock kernel has device-tree overlays built in (`CONFIG_OF_OVERLAY=y`), so a small out-of-tree module could apply an overlay at run time and load etnaviv and the scheduler built for the stock kernel, the way the native-Omarchy spike loaded `vkms`. Clock and power-domain setup make it risky; not planned. | UNKNOWN |
| What Mesa etnaviv gives on this core | OpenGL ES 2.0 (no ES 3.0, no Vulkan): `eglinfo -B` on the GBM, surfaceless and device platforms reports `Vivante GC600 rev 4653`, `OpenGL ES 2.0 Mesa 26.3.3`, GLSL ES 1.0.16, with `EGL_EXT_image_dma_buf_import`, `GL_OES_EGL_image` and `GL_EXT_read_format_bgra` (`es2_info` from mesa-utils is an X11 program and does not run under sway) | VERIFIED 2026-12-25 |
| What ES 2.0 unlocks | wlroots' GLES2 renderer (sway, labwc compositing on the GPU); Qt Quick's OpenGL backend, which accepts ES 2.0, so Omarchy Shell (Quickshell) could leave `QT_QUICK_BACKEND=software`; mpv's GPU output | SOURCE CLAIM (wlroots, Qt documentation) |
| What it does NOT unlock | Hyprland (needs ES 3.0, `spikes/omarchy-native/README.md`); GTK 4's current renderers (GL 3.3 or GLES 3.0, GTK blog 2024-01-28), so GTK keeps its Cairo path; Firefox WebRender (GL 3.2 or GLES 3.0, Mozilla bug 1684090), so Firefox keeps software WebRender; Brave: its GPU process loads no Mesa driver at all (no `libgallium` or etnaviv mapping), with `--ignore-gpu-blocklist` and on a GLES2 sway too, so Brave renders in software whatever the kernel | SOURCE CLAIM as cited; Brave VERIFIED 2026-12-25 (1.101.68) |
| Measured: sway on GLES2 against pixman (2026-12-25) | Same boot of the `omarkable-gpu` kernel, same desktop, battery full on the charger, `tools/bench/gpu/` (the probe is a second screencopy client like the bridge, so the trigger's own start-up is in every latency). **GLES2 is slower everywhere:** one key typed into foot reaches screencopy in a median 78.9 ms (p90 111) against 30.6 to 30.8 ms (p90 35 to 45) on pixman; a whole-output redraw (workspace switch) in 110.9 ms against 39.8 to 40.7 ms; sway spends 26.8 ms of CPU per key against 18.2 to 18.6 ms (+44 %). The bridge's own work per update is the same (median 0.4 ms) and so is its CPU (142 to 156 ms per key, almost all in reMarkable's engine). Why: the bridge takes frames as `wl_shm` buffers, so every frame is read back from GPU memory (`glReadPixels`) and that costs more than pixman's whole redraw. With GLES2 sway also offers the shm frame as `XBGR8888`, which bridge 0.2.0 refuses ("compositor offers no XRGB8888/ARGB8888 shm buffer", the session never starts), so these runs used a test build of the bridge that swaps red and blue; bridge 0.5.2 (2026-12-29) ships that change (`bridge/src/pixfmt.c`: `XBGR8888`/`ABGR8888` taken, red and blue swapped in every damaged row). | VERIFIED (two pixman runs, one GLES2 run, 30 keys and 20 redraws each) |
| Measured: power and CPU (2026-12-25) | USB input with the battery full and its current within plus or minus 15 mA (so the input is the system's draw plus the charger's loss), front light 39 %, 120 s windows: idle 1.80 W on pixman and 2.08 W on GLES2 (the plain kernel on pixman read 2.08 W in the same hour, so idle differences are inside the noise); typing one key every 0.25 s 3.12 W on pixman and 3.48 W on GLES2 (+12 %), CPU busy 22.5 % and 23.6 %. The GPU idles in runtime suspend (`power/runtime_status` `suspended`) whenever nothing renders, so the `omarkable-gpu` kernel with sway on pixman costs nothing measurable. | VERIFIED (`tools/hw-probe/power-sample.sh`) |
| Measured: Omarchy Shell (Quickshell) | Opening and closing the Omarchy menu six times: software Qt Quick on pixman sway 558 ms median to open, 2.39 s of shell CPU, 144 MB; on GLES2 sway, software 723 ms and 2.40 s, Qt Quick's OpenGL backend (`QSG_RHI_BACKEND=opengl`, the render node open) 735 ms, 3.12 s and 185 MB (+50 MB). A GL client needs GLES2 sway (pixman takes no GPU buffers), so the shell cannot win back what the compositor loses. | VERIFIED |
| Suspend with the GPU on | One deep suspend with sway rendering on GLES2 (`omarkable-display sleep 60`): woke on the RTC alarm (IRQ 21), no etnaviv message in the kernel log, Mesa still renders afterwards and sway's updates flow as before (114 ms median). The only refusal was the known panel power IC timer (`g2194-regulator ... error -11`, retried). | VERIFIED (one cycle) |

Decision for omarkable (operator, 2026-12-24): the GPU becomes a Settings toggle, **full mode only**, and the Performance profile turns it on. Light mode keeps the CPU path.

What the numbers changed (2026-12-25): Settings > Display & power > **Graphics acceleration** (Off, On) exists in full mode and switches the kernel (since 2026-12-29 through a confirm card in Settings that shows these numbers, then `omarkable-gpu switch on|off --yes`: the kernel's dry run, that plan, one armed attempt, a restart; `omarkable-gpu on|off` in a terminal with the typed phrase `KERNEL root_b`). The Performance profile does **not** turn it on, because the GPU made every measured case slower. Since 2026-12-29 (the owner: "If they can tinker via CLI, why can't the button in settings just still work?") On is exactly the measured configuration, from Settings and from `omarkable-gpu on` alike: the `omarkable-gpu` kernel, sway on GLES2 (`OMK_RENDERER=auto`, the default, is `gles2` while etnaviv's render node is there and `pixman` on the plain kernel), bridge 0.5.2 taking the `XBGR8888` frames, Omarchy Shell on Qt Quick's software renderer. Off is the plain kernel and pixman. A hand-set `OMK_RENDERER=pixman` makes On refuse with that reason; a start that fails on GLES2 leaves `/run/omarkable/gpu-renderer-failed` and the next start (until the next boot) is pixman. The tablet was left on the plain omarkable kernel. What would change the verdict: a bridge that takes frames as dmabufs and lets the GPU do the dithering, or an app that renders much more than it reads back.

## 3. What reMarkable bought but does not use

Every Paper Pro carries the whole i.MX 8M Mini. This is what is fused off, what is present but switched off, and what simply has no wiring on this board.

| Block | Paid for? | Why it is idle | Could omarkable get it? |
| --- | --- | --- | --- |
| GPU (3D + 2D) | yes: every i.MX 8M Mini variant has the GPU (NXP IMX8MMCEC, Table 2) | disabled in reMarkable's device tree | done for the 3D core: omarkable's `omarkable-gpu` kernel choice turns it on (etnaviv, OpenGL ES 2.0), measured slower than the CPU for this panel path (section 2.3) |
| Video engine | no: this unit is a QuadLite, the engine is fused off (section 2.1) | fused off, and disabled in the device tree | no on this unit; a Quad could, with our own kernel, little use on e-ink |
| Cortex-M4 | yes | no DT node, no firmware | yes in principle, high effort |
| Gigabit Ethernet MAC | yes | no PHY and no connector on the board | no; a USB Ethernet adapter is the way |
| PCIe | yes | no slot or connector | no |
| Camera input, audio interfaces, PDM microphones | yes | no camera, codec or microphones on the board | no |
| A 10 Gb Ethernet or USB 3 block | no: the i.MX 8M Mini has neither (NXP IMX8MMCEC: Gigabit MAC, two USB 2.0 controllers) | n/a | n/a |
| USB speed | USB 2.0 High Speed: 480 Mbit/s on the wire, about 300 Mbit/s for a USB network adapter in practice (SOURCE CLAIM, typical for USB 2.0 Ethernet) | n/a | the ceiling for any USB adapter |

## 4. Every chip on the board

Identified from the device tree, the bound drivers, `/sys/bus/{i2c,spi,sdio}/devices` and the kernel log (names only; no bus scanning, no writes). Readings were taken on the stock OS (2026-12-24) and in omarkable's full mode (2026-12-25); both run the same kernel and device tree.

### 4.1 Power

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| PCA9450A | NXP | main PMIC (I2C4 0x25) | 6 bucks, 5 LDOs; BUCK2 is the CPU rail (0.70 to 1.00 V with the operating point), BUCK3 the DRAM rail (0.95 V for 3000 MT/s, switched off in suspend), BUCK1 the SoC rail (0.85 V, 0.80 V in standby) | `nxp-pca9450` | VERIFIED (DT `pca9450@25`, `/sys/bus/i2c/devices/3-0025`; U-Boot `board/reMarkable/ferrari/spl.c`) |
| MAX77963 (chip id 0x55, rev 1) | Maxim (Analog Devices) | battery charger (I2C2 0x69) | buck-boost charger for the 2-cell pack: fast charge up to 2.5 A, constant voltage 8.8 V, input limit 900 mA in the DT, raised to 1,525 mA once the USB-C chip reads a 1.5 A source; JEITA temperature steps, battery NTC, reverse "OTG" boost to supply USB devices (500 mA limit), an ADC that reports the USB input voltage and current | `max77963-charger` (module) | VERIFIED (DT `max77963@69`, driver source, kernel log, `/sys/class/power_supply`) |
| MAX17261 | Maxim (Analog Devices) | fuel gauge (I2C2 0x36) | ModelGauge m5, configured for 2 cells, 2 mΩ sense resistor, external thermistor; reports current, voltage, power, capacity, cycles, time to empty; a reMarkable kernel driver logs battery percent around every sleep (`sleep_monitor`) | `max1726x` | VERIFIED (DT `max17261@36`, `/sys/class/power_supply/max1726x_battery`) |
| MAX77932 | Maxim (Analog Devices) | dual-phase switched-capacitor converter (I2C2 0x68), always on: halves the 2-cell pack voltage into the system rail | pack 8.82 V in, system rail 4.34 V measured by the HWMON microcontroller; over-current thresholds 9.6 A and 240 mV in the DT | `max77932` (module) | VERIFIED (DT, driver header; `rm_hwmon_vsys` and `max1726x_battery` readings, full mode 2026-12-25) |
| G2194 | GMT | e-paper power IC (I2C2 0x48) | generates the panel's high voltages: VGH up to 38 V, VPOS/VNEG rails up to 30 V, VCOM; turns on only while the panel updates, then stays on for a power-down delay that reMarkable's display engine sets to 30 s (`vpdd_length` 30000); its driver refuses a system suspend while that timer runs (-EAGAIN, "Can't suspend, vpdd timer running"); `vpdd_timeout_ms` under `/sys/bus/i2c/devices/` reads the time left | `g2194-regulator` | VERIFIED (DT `g2194@48`; driver messages and sysfs in full mode, 2026-12-25) |
| Battery | n/a | 2 cells in series (2S) Li-ion, about 21.6 Wh | design capacity 2,615 mAh per the gauge configuration (pack); the gauge's learned full charge reads 5,675 mAh 1S-equivalent (2,837 mAh pack); charged to 8.8 V; 25 °C at rest; gauge cycle counter 0 | n/a | VERIFIED (DT `cell-count = <2>`, `designcap`; `max1726x_battery`, full mode 2026-12-25); reMarkable's 5,030 mAh at 4 V is the same 1S-equivalent way of counting (section 9) |

### 4.2 Display and light

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| "cumulus" panel (Canvas Color, built on E Ink Gallery 3) | reMarkable / E Ink | the display | 1620 x 2160 (portrait), the DT says 228 dpi (reMarkable says 229), 24 bpp framebuffer; waveforms computed in userspace by reMarkable's closed engine, which also decides where color appears (section 4.10) | `remarkable-cumulus-panel` | VERIFIED (DT `display-info`, `cumulus-panel`); panel technology SOURCE CLAIM (reMarkable) |
| CrossLink-NX FPGA | Lattice | MIPI DSI to panel bridge (`cumulus_bridge`, I2C3 0x22 + SPI configuration port) | bitstream `cumulus_bridge.bit` loaded at boot through the Linux FPGA manager over SPI at 34 MHz | `lattice_sysconfig_spi_fpga_mgr`, `rm-cumulus-bridge` | VERIFIED (DT `fpga-mgr@0`, `/sys/class/fpga_manager/fpga0`) |
| AW99703 | Awinic | front light LED driver (I2C mux 0x36) | boost LED driver, 12 mA full scale per string, 640 ms ramps; Linux `rm_frontlight`, levels 0 to 2047 | `aw99703-bl` (module) | VERIFIED (DT `backlight@36`, `/sys/class/backlight`) |
| keyboard backlight | reMarkable | Type Folio backlight | `rm_keyboard_backlight`, 0 to 255, set through the HWMON microcontroller | `rm_hwmon_keyboard` | VERIFIED (`/sys/class/backlight`) |

### 4.3 Input and sensors

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| Elan eKTF-family controller (the driver's sysfs group is `elants_ktf`; exact part number UNKNOWN), firmware 0x6712, firmware id 0x4100 | Elan | touch and Marker (pen) digitizer on SPI2 at 10 MHz | touch 2832 x 2064 with 10 slots, pen 15340 x 11180 with pressure (0 to 4096), tilt, hover distance and the eraser end; reports the Marker's battery as `elants-marker-battery` (section 4.11); firmware `elants_spi.bin` | `elants_spi` (module) | VERIFIED (DT `elants_spi@1`, `/proc/bus/input/devices`, EVIOCGABS, kernel log) |
| Hall sensors | n/a | folio cover (`SW_LID`) and pen holder (`SW_PEN_INSERTED`), both wake sources | GPIO inputs, one input device `Hall effect sensors` | `gpio-keys` | VERIFIED (DT `gpio-hall-sensors`, `power/wakeup` enabled) |
| LIS2DW12 | ST | 3-axis accelerometer (I2C mux 0x19), the stock UI's rotation sensor | ±2 to ±16 g, low-power modes, built-in orientation detection (reMarkable's driver runs it in 4D mode), tap, double-tap and wake-up detection, temperature sensor; wake source | `st_lis2dw12` (ST's IIO driver, module) | VERIFIED (DT `accelerometer@19`, six IIO devices, section 4.8) |
| power key | NXP (in the SoC) | power button | SNVS ON/OFF | `snvs_pwrkey` | VERIFIED |
| HWMON microcontroller (part UNKNOWN) | reMarkable firmware | on UART1: Type Folio keyboard over the pogo pins (keyboard firmware 1.2 reported at registration), temperature and system-voltage sensing, wake-up control | own protocol, firmware updatable by the driver | `rm_hwmon`, `rm_hwmon_keyboard`, `rm_hwmon_temp`, `rm_hwmon_vsys` (modules) | VERIFIED (DT `rm-hwmon`, driver source, kernel log) |

### 4.4 Wireless

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| IW611 (the DT node is `iw611`; a DT comment names IW612, its sibling with an extra 802.15.4 radio, which is not wired here) | NXP | Wi-Fi 6 and Bluetooth combo: Wi-Fi on SDIO (uSDHC2), Bluetooth on UART3 with flow control | 1x1, 2.4 and 5 GHz, Wi-Fi 6, Bluetooth 5.4 per NXP; Wi-Fi link at SDR104 (SDIO 3.0, up to 208 MHz); firmware `sd_w61x_v1.bin.se`, Bluetooth `uartspi_n61x_v1.bin.se` | `iw61x_sdw61x` + `iw61x_mlan` (NXP's out-of-tree driver), `btnxpuart` | VERIFIED (DT, SDIO id `0471:0205`, loaded modules) |
| CTN730 (firmware 11.04) | NXP | NFC wireless charging controller for the Marker in its holder (I2C mux 0x28) | NFC Forum wireless charging; reads the Marker's identity for pairing; reports `nfc-marker-battery` ("Charging" while the pen sits in the holder); an `nfc` rfkill switch | `ctn730_rm` (module) | VERIFIED (DT `ctn730@28`, driver source, kernel log, rfkill) |

### 4.5 Storage and memory

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| eMMC `TY2964` (Kingston, manufacturer id 0x70, OEM id 0x0100, product revision 0x8, firmware 0x5b) | Kingston | system and user storage (layout: section 4.9) | 58.3 GiB (62.6 GB, sold as 64 GB), 8-bit bus in **HS400 Enhanced Strobe** mode (eMMC 5.1, up to 400 MB/s bus rate); RPMB partition present (4 MiB); wear estimate `life_time` 0x01/0x01 (0 to 10 % of rated life used), pre-EOL normal. Measured with fio (`direct=1`, 2026-12-24): 255 MiB/s sequential read from a root slot, 281 MiB/s read and 167 MiB/s write through the encrypted home, 4 KiB random reads at queue depth 1 about 3,700 IOPS either way | `mmcblk` | VERIFIED (`/sys/bus/mmc/devices/mmc0:0001`, kernel log; full mode 2026-12-25; fio numbers `docs/encryption.md` section 3.2) |
| LPDDR4 | UNKNOWN maker | main memory | 2 GiB in the DT memory node, 3000 MT/s (bus width not read); `MemTotal` 1962 MB (the rest is reserved by firmware and the kernel), 1288 MB available at omarkable's idle desktop; memset bandwidth 5.5 GB/s at 3000 MT/s and 0.3 GB/s at 100 MT/s | n/a | VERIFIED (DT memory node; U-Boot `board/reMarkable/common/imx8m/lpddr4_timing.c`; `/proc/meminfo` and `dd`, full mode 2026-12-25) |

### 4.6 USB

| Part | Maker | Role | Key specs | Driver | Identified by |
| --- | --- | --- | --- | --- | --- |
| 2 x ChipIdea USB 2.0 OTG controllers | NXP (in the SoC) | USB device and host | High Speed; role switch from the Type-C chip | `ci_hdrc_imx`, `ehci_hcd` (modules) | VERIFIED |
| FUSB303B (device id 0x10) | onsemi | USB-C port controller (I2C mux 0x21) | CC detection and orientation, dual-role with Try.SNK (`/sys/class/typec/port0/port_type` reads `[dual]`), reads the charger's advertised current (default, 1.5 A, 3 A); no USB Power Delivery | `fusb303b` (module) | VERIFIED (DT `tcpc@21`, driver source, kernel log, typec sysfs) |

### 4.7 Audio

None: no codec, speaker or microphone on the board, every audio interface of the SoC is disabled. VERIFIED (DT).

Sound output is Bluetooth only: in full mode PipeWire's Bluetooth plugin registers its A2DP endpoints (source and sink) and HFP gateway with BlueZ 5.88 and the adapter advertises Audio Source, Audio Sink, Handsfree Audio Gateway and Handsfree, with no sound card (`/dev/snd` absent). VERIFIED (full mode, omk4, 2026-12-26; docs/bluetooth.md "Bluetooth audio"). Playback with a real headset not tried yet.

### 4.8 Orientation sensing and auto-rotation

The stock UI turns with the tablet, and the sensor behind it is the ST **LIS2DW12** accelerometer. There is no gyroscope, compass or sensor hub.

| Item | Value | Status |
| --- | --- | --- |
| Part and bus | ST LIS2DW12, 3-axis accelerometer, I2C mux channel 0 at 0x19, interrupt on GPIO3 line 2, a wake source | VERIFIED (DT `/i2cmux/i2c@0/accelerometer@19`, `compatible = "st,lis2dw12"`) |
| Driver | ST's own IIO driver (`st_lis2dw12` + `st_lis2dw12_i2c`, from `3rdparty/st-mems-android-linux-drivers-iio` in reMarkable's kernel), modules loaded | VERIFIED (`lsmod`, kernel source) |
| What Linux sees | six IIO devices: `lis2dw12_accel` (`in_accel_{x,y,z}_raw`, `_scale`, `in_accel_mount_matrix`, 12 Hz by default), `lis2dw12_temp` (a temperature sensor in the chip), and event-only devices from the chip's built-in functions: `lis2dw12_tap_tap` (double tap), `lis2dw12_tap`, `lis2dw12_wk` (wake-up on motion) and `lis2dw12_orientation` (6D orientation change) | VERIFIED (`/sys/bus/iio/devices/*/name`, stock OS 2026-12-25 01:15 UTC, again in full mode) |
| Mounting | DT `mount-matrix` swaps X and Y and inverts Z relative to the panel | VERIFIED (DT) |
| How the stock UI reads it | `xochitl` holds one IIO event descriptor (`anon_inode:iio:event`) and no IIO buffer is enabled, so it most likely waits for the chip's orientation (6D) events instead of polling (which IIO device the descriptor belongs to is not visible); its code has orientation-sensor rules including a rotation lock ("addLockOrientationRule") | VERIFIED (`/proc/<xochitl>/fd`, `buffer/enable` = 0, `strings /usr/bin/xochitl`) |
| Not an accelerometer: Hall sensors | `Hall effect sensors` input device reports `SW_LID` (folio cover) and `SW_PEN_INSERTED` (pen holder) only | VERIFIED (`/proc/bus/input/devices`, `B: SW=8001`) |
| Keyboard | the Type Folio is an input device (`rM_Keyboard`, vendor 0x2edd, through the HWMON microcontroller); reMarkable's driver registers it when the folio is attached and unregisters it on detach (`rm_hwmon_keyboard.c`: `rm_hwmon_keyboard_unregister()` on the accessory-detached event), so its presence in the input list means attached | VERIFIED attached (`/proc/bus/input/devices`, sway's input list, full mode 2026-12-25) and in the driver source; a physical detach not yet watched |
| The orientation events | reMarkable's driver runs the chip's 6D detector in **4D mode** (screen-plane axes only, 60 degree threshold) and reports the result in the IIO event's direction field, after its mount matrix: XH "Normal" = `either` (0), XL "Bottom up" = `rising` (1), YH "Right up" = `falling` (2), YL "Left up" = `none` (3) (`st_lis2dw12_embfunc.c`, `st_lis2dw12_emb_event()`). Device X points to the panel's right edge, which is the top of the Type Folio landscape: the tablet propped up in that landscape read raw `x 268, y 8028, z -6296`, through the mount matrix `x 8028, y 268, z 6296`, X up and Z leaning back. omarkable maps XH to its landscape (the folio's), XL to landscape flipped, YH to portrait (the panel's top edge up), YL to portrait flipped | VERIFIED (driver source, a raw reading, full mode 2026-12-25); the three other physical orientations not yet seen by turning the tablet |

Auto-rotation for omarkable (operator rules, 2026-12-24; built 2026-12-25 as `omarkable-display`, docs/rootfs.md "Display and power settings"):

- **On by default**, with a **Lock rotation** toggle in Settings and in the system menu.
- **Keyboard attached locks landscape** (Settings > Folio keyboard, Keeps landscape; default off, Rotates too): when on, while `rM_Keyboard` is present the screen stays in the folio's landscape orientation whatever the sensor says.
- Sensor input: the `lis2dw12_orientation` event device, like the stock UI. The chip computes orientation itself and raises an interrupt only on a change, so the CPU stays asleep; polling the raw axes at 12 Hz would cost wake-ups. Only one process can hold a device's IIO event descriptor (the kernel answers EBUSY to a second one, `drivers/iio/industrialio-event.c`); it is free in light mode because `xochitl` is stopped. Fallback: read `in_accel_*_raw` once a second and apply `in_accel_mount_matrix`.
- Applying a rotation (as built): debounce 1 s; the bridge holds drawing, sway switches the headless output between 2160x1620 and 1620x2160 (rather than a `transform`, so the compositor image always comes upright and the color zones stay in plain output pixels), the touch and pen calibration matrices change with it, the bridge's rotation changes through its control FIFO (`rotate N`), and the release gives one full refresh (177 to 255 LCDIF frames measured). Verified in all four orientations by forcing the orientation in software and injecting finger and pen taps into the digitizers: every tap landed within 1 pixel of its aim (full mode, 2026-12-25). Not yet done: holding off while the pen touches.
- Cover closed (`SW_LID`): sleep, not rotation (section 8.3).
- Extras the chip offers for free: double tap and wake-on-motion events (for example tap to refresh, or lift to wake) and a second temperature reading.

### 4.9 The eMMC layout and the A/B slots

The eMMC carries a GPT with five partitions plus the two eMMC boot partitions. U-Boot and the kernel find partitions by number; the stock scripts use the GPT names. VERIFIED (`/proc/partitions`, `lsblk`, `dumpe2fs -h`, `mmc extcsd read`, the boot partitions' version strings, the stock units; stock 3.29.1.0 and full mode, 2026-12-24/25; omarkable `docs/full-mode.md` section 1).

| Device | GPT name | Size | Content |
| --- | --- | --- | --- |
| `mmcblk0boot0` | none | 4 MiB | imx-boot for slot a: SPL, Arm Trusted Firmware, OP-TEE and U-Boot 2025.04-gcaca3f2591c5 (the 3.29.1.0 build; OP-TEE 4.8 build `0f992e96`) |
| `mmcblk0boot1` | none | 4 MiB | imx-boot for slot b: an older U-Boot (2025.04-ga8ec0b6d5d53, OP-TEE 4.8 build `cb1f9310`); also the `persist` area mounted read-only at `/var/lib/remarkable` |
| `mmcblk0p1` | `data` | 100 MiB | ext4 mounted at `/data` (`rw,sync,data=journal,journal_checksum`): boot-reason files and OP-TEE's secure storage (`/data/tee`, served by `tee-supplicant`) |
| `mmcblk0p2` | `root_a` | 4 GiB | the stock root: ext4 of about 570 MB at the start of the partition, mounted read-only |
| `mmcblk0p3` | `root_b` | 4 GiB | the other root slot: the previous stock release until a second OS (omarkable's full mode) replaces it |
| `mmcblk0p4` | `swap` | 1.6 GiB | dm-crypt `swap-encrypted-disk` (`aes-xts-plain64`, key `logon:lpgpr:bootkey`), created by the kernel from U-Boot's `dm-mod.create=`; the stock hibernation target (`resume=/dev/dm-1`) |
| `mmcblk0p5` | `home` | 48.7 GiB | dm-crypt `home-encrypted-disk` (section 5.6), ext4 labeled `home` with 12,756,983 blocks of 4 KiB: every notebook and setting; 34 GB free on this tablet |
| `mmcblk0rpmb` | none | 4 MiB | replay-protected block; whether OP-TEE uses it is UNKNOWN (section 5.2) |

Each slot is a pair: an eMMC boot partition with its own bootloader copy and a root partition. The two boot partitions can hold different bootloader builds; on this tablet slot b's is older, and it starts the 3.29.1.0 kernel and serves the 3.29.1.0 home key (section 5.6). reMarkable's updater writes both halves of the spare slot; omarkable's full mode writes only `root_b` and keeps the bootloader in `mmcblk0boot1`.

How reMarkable's updater writes a slot (VERIFIED 2026-12-27: the stock 3.29.1.0 files read-only, and the scripts inside the 3.29.1.0 update image `remarkable-production-image-3.29.1.0-ferrari-public.swu`; docs/recovery.md section 13.3): `swupdate` checks a 384-byte RSA-3072 signature over the image's `sw-description` with `/usr/share/swupdate/swupdate-payload-key-pub.pem` and the hardware `ferrari:1.0`; the image's `preinstall.sh` refuses an image whose signing-key hash differs from the chip's (`/sys/devices/platform/lpgpr/srk_hash`) and writing over the running root; the root filesystem goes to `/dev/disk/by-partlabel/root_a` or `root_b`; `update-bootloader.sh` writes `imx-boot` into the other slot's eMMC boot partition at a 33 KiB offset (`force_ro` set to 0 for the write and back to 1, the copy read back and compared; skipped when identical); `swu_status` 1 marks the install and `rm-apply-ota.service` (at `reboot.target`) then switches the boot partition and sets `swu_applied`. `lpgpr` also exposes `arb_index`, `bootrom_usb_vidpid`, `device_type`, `facmode`, `lock_dirty`, `shutdown_state`, `srk_hash`, `swu_recovery` and `wake_splash` (names read 2026-12-27; meanings UNKNOWN). The stock SSH host key is `/home/root/.dropbear/dropbear_ed25519_host_key` bound to `/etc/dropbear` (`etc-dropbear.mount`), so both stock slots answer with the same identity.

How a slot is chosen and how failures are counted (VERIFIED: U-Boot 3.29.1.0 `board/reMarkable/ferrari/spl.c` `abpart_check`, the stock scripts `rootdev`, `rm-sanity.sh`, `rm-apply-ota.sh`, `rm-emergency.sh`, `rm-reset-boot-count.sh`, and every full-mode start on 2026-12-25):

| Item | Fact |
| --- | --- |
| Slot selector | the eMMC EXT_CSD `PARTITION_CONFIG` boot-partition-enable field (bits 5..3): 1 starts boot0 and `root_a` (`0x08`), 2 starts boot1 and `root_b` (`0x10`); `mmc extcsd read /dev/mmcblk0` shows it, `/sys/class/block/mmcblk0/device/boot_part` mirrors it; the stock switch is `mmc bootpart enable 2 0 /dev/mmcblk0boot1` (or `1 0 /dev/mmcblk0boot0`) |
| Boot state | battery-backed SNVS LPGPR registers, shown by reMarkable's `lpgpr` driver in `/sys/devices/platform/lpgpr/`: `root_part` (read-only, written by SPL), `roota_errcnt`, `rootb_errcnt`, `swu_applied`, `swu_status`, `boot_flow`, `secboot`; the fallback bit (LPGPR0 bit 23) has no attribute |
| Counting | before every start SPL adds one to the selected slot's counter; a counter already at 3 makes it select the other boot partition and reset; both at 3 (or a `recovery` reboot mode) enters USB serial download mode. The kernel logs the state at start (`lpgpr: root partition b, part-a-errcnt 0, part-b-errcnt 3`) |
| One armed attempt | a counter written as 2 before a restart gives that slot exactly one start: if nothing resets it, the next start is the other slot. omarkable arms every switch and kernel change this way and resets the counter only when the start is usable (USB network, SSH and the panel up); every such start on 2026-12-25 was acknowledged 20 to 29 s after the restart command, none fell back |
| `swu_applied` | with it set, a fallback only clears it; without it, a fallback toggles the fallback bit and U-Boot adds `systemd.setenv=RESCUE=1` to every later stock start. A second OS must keep it set |
| The stock acknowledgement | `rm-sanity.timer` clears `swu_applied` and the running slot's counter 60 s after a stock start, so a switch from the stock side waits about 2 minutes after the stock start; `rm-reset-boot-count.service` clears the counter at a clean shutdown |
| Kernel command line | built by U-Boot, unchangeable from Linux in Developer Mode: `console=ttymxc1,115200 root=/dev/mmcblk0p2 rootwait=5 quiet ro rootfstype=ext4 panic=2 trusted.source=caam resume=/dev/dm-1 systemd.gpt_auto=no fsck.repair=yes dm-mod.waitfor="PARTLABEL=root_a" dm-mod.create="swap-encrypted-disk,..."`; `root=/dev/mmcblk0p3` for slot b |
| `boot_flow` | `regular` on every start read; a `falcon` start would reuse the device tree U-Boot stored at the previous start |

The stock root and its traps (VERIFIED, stock 3.29.1.0, 2026-12-25):

- The root is mounted read-only, and `/etc` and `/var/lib` are overlays whose upper layer is RAM (`var-volatile-etc.service`, `var-volatile-lib.service`, `/var/volatile` a tmpfs), so nothing written there survives a restart, and nothing under `/home` starts by itself at boot. Anything that must start at every stock boot is a file on the stock root (omarkable's launcher unit, `docs/stock-launcher.md`, the operator's one exception).
- A read-write remount of the stock root is counted in its ext4 superblock (`Mount count` rose from 0 to 5 over five windows), so the root stays file-identical but not byte-identical to the vendor image afterwards.
- After deleting a unit file from the stock root, `mount -o remount,ro` fails with "mount point is busy" until `echo 2 > /proc/sys/vm/drop_caches`: the `/etc` overlay pins the deleted lower files that systemd looked up.
- From a second OS, never leave a stock root mounted after reading from it: a read-only mount of `root_a` left at `/tmp` in full mode made `omarkable-reboot-to-remarkable` (Reboot into reMarkable) refuse with "is in use", twice on 2026-12-25. Copy what you need and unmount in the same command.
- The stock kernel has no loop device and no FUSE (`/dev/loop-control` and `/dev/fuse` absent, no `loop` in `modules.builtin`); dm-mod, dm-linear and dm-crypt are built in. Build images with `mke2fs -d` and write them with `dd`.

### 4.10 The display path

There is no e-paper controller in the SoC. The chain is LCDIF (54 MHz pixel clock) into 4-lane MIPI DSI, into a Lattice CrossLink-NX FPGA (bitstream loaded at boot) that drives the panel, with the G2194 making the panel's high voltages. The waveforms, the gray and color conversion and the update scheduling all happen in reMarkable's closed userspace engine. A program that opens the DRM device directly shows nothing; omarkable runs reMarkable's own engine from the user's tablet (never shipped) and feeds it from a headless compositor (`docs/bridge.md`). VERIFIED (DT, bound drivers, the engine on 3.29.1.0).

| Item | Fact | Status |
| --- | --- | --- |
| Engine | `/usr/lib/plugins/scenegraph/libqsgepaper.so`, class `EPFramebuffer` (Codex 6.0, Qt 6.10.3); application framebuffer 1620 x 2160, stride 6528, `QImage::Format_RGB32`; on 3.29 `swapBuffers(QRect, EPScreenMode, QFlags<UpdateFlag>)` (OS 3.27's content-type argument is gone, and the call returns no token); flag 0x01 makes an update a full-panel refresh; disjoint regions drive concurrently. xochitl carries its own, newer copy of the engine and does not use this plugin | VERIFIED (symbols, disassembly, running it, 2026-12-24/25) |
| Screen modes | 0 Pen, 1 Mono, 2 Animation (fast), 3 UI, 4 Content, 5 Sleep. Animation goes to waveform 7 with pixel mode 7 (black and white), Mono to waveform 3, Pen to the pen path, UI and Content to automatic waveforms (5 and 2 with `EPFB_NO_AUTO_WF=1`, or above the engine's high-temperature threshold) with pixel mode 16 | VERIFIED (disassembly, 2026-12-25) |
| Color | pixel mode 16 is the engine's own content detection: pure black-and-white and text-only 16 x 16 tiles get a 4-level gray conversion (panel states 8 to 11), and every 16 x 16 tile holding a color pixel (red, green and blue not all equal) goes through a 33 x 33 x 33 RGB lookup table from the waveform file, with ordered dithering, to the panel's color states: 0 black, 1 blue, 2 red, 4 green, 6 yellow, 7 white (bit 0x80 marks pure white). There is no color flag: a color pixel in mode 3 or 4 is drawn in color, in mode 1 or 2 never | VERIFIED (disassembly; a full-screen red, green, blue and yellow test card in mode 4 left 100 % state 2, 4, 1 and 6 in the four blocks of the engine's panel-state image; the operator saw the colors on the panel, 2026-12-25 12:12 EST) |
| How to prove color | read the engine's panel-state image (byte states) from the running process's memory (`/proc/PID/mem`, read-only), or have a person look at a test card. The RGB framebuffer handed to the engine, a dump of it, and the bridge's own color counters only show what was requested: omarkable's color looked "verified" in the framebuffer for a day while the glass showed none (a bridge fault since fixed) | VERIFIED (2026-12-25) |
| Proof that an update ran | count LCDIF frame interrupts (`grep lcdif /proc/interrupts`): 0 while idle, tens to hundreds per update; the engine's `sync()` wait matches the waveform time. The swap's return value proves nothing | VERIFIED |
| Waveform file | the engine finds its waveform file in `/usr/share/remarkable` through the panel serial it asks `devconfig serial_number_epd` for (omarkable's full mode supplies it from a 0600 file that never leaves the tablet) | VERIFIED (2026-12-24) |
| Lock and restarts | the engine's lock file is `/tmp/epframebuffer.lock`; two engines on one panel crash the tablet. `xochitl.service` has `StartLimitBurst=4` in 600 s and `OnFailure=emergency.target`, and `rm-emergency.sh` reboots: a fifth start within ten minutes rebooted the tablet on 2026-12-24 (run `systemctl reset-failed xochitl` before every start) | VERIFIED |
| Suspend | the engine survives a system suspend in-process, but after every update it sets the G2194's power-down delay to 30 s (`vpdd_length` 30000; the log says "pmic: setting PDD duration to 30000ms"), and the G2194 driver refuses a suspend until `vpdd_timeout_ms` reads 0 (section 8.6) | VERIFIED (full mode, 2026-12-25) |

Frames and times per update, measured on this panel (LCDIF interrupts and the engine's `sync()` wait; VERIFIED, 2026-12-24/25, `docs/bridge.md` status log and `docs/pen.md`):

| Update | LCDIF frames | Time |
| --- | --- | --- |
| idle | 0 | n/a |
| full refresh (flag 0x01), test pattern, gray or with color bars | 252 | 1.10 to 1.12 s |
| full refresh forced through the bridge in a running session | 177 to 178 (235 once, 351 after a wake) | not timed |
| 300 x 300 fast (mode 2, black and white) | 38 to 44 | 0.44 to 0.51 s |
| 300 x 300 quality (mode 3, gray) | 54 | 0.62 to 0.63 s |
| 1047 x 200 color bars or gray box in mode 4 (Content) | 93 | 1.07 to 1.08 s |
| full-screen color test card, color pass in mode 4 | 177 | 2.07 s |
| the same card, fast pass (mode 2) | 138 | 1.62 s |
| one pen dot in mode 0 (Pen) or mode 2 | 116 to 121 | about 1.5 s; first frame 124 to 182 ms after the pen report |
| one pen dot in mode 1 (Mono) | 162 | 2.0 s |
| rotation (hold, rotate, release: one full refresh) | 177 to 255 | n/a |

While updates keep arriving (writing, typing) the engine drives the panel continuously at about 85 frames a second. Mode 3 alone has not been looked at on the glass with color content (by the engine's code it colorizes like mode 4): UNKNOWN by eye.

### 4.11 The Type Folio and the Marker

The Type Folio (VERIFIED: DT, `rm_hwmon_keyboard.c`, `/proc/bus/input/devices`, the key bitmap through EVIOCGBIT, sway's input list, kernel log; 2026-12-24/25):

- It is not USB: the pogo pins reach reMarkable's HWMON microcontroller, which talks to the SoC over UART1. Linux sees an input device `rM_Keyboard` (vendor 0x2edd; sway lists it as `11997:1:rM_Keyboard`); the driver logs `Device rM_Keyboard registered. FW: 1.2` and controls the keyboard backlight `rm_keyboard_backlight` (0 to 255).
- Attached means present: the driver registers `rM_Keyboard` when the folio is attached and unregisters it on detach (`rm_hwmon_keyboard_unregister()` on the accessory-detached event), so its presence in the input list is the attached state. A suspend removes it and adds it again during the resume. A physical detach has not been watched live (UNKNOWN by observation).
- Keys: no Left Meta and no F keys. `KEY_RIGHTMETA` (126) is the reMarkable key; there are `KEY_LEFTCTRL`, `KEY_LEFTALT`, `KEY_RIGHTALT`, `KEY_CAPSLOCK`, `KEY_ESC`, the arrows and `KEY_END`.
- Reading it from BusyBox sh: an aarch64 `input_event` is 24 bytes; hold the node open on a file descriptor and read batches with `dd bs=480 count=1`. Writes of whole events into the node go through the input core like real key presses (used for tests; evdev rejects partial writes and restamps the time).
- omarkable's kernel logged once, 3.6 s into a start, `rm_hwmon serial0-0: Command 0x40 in endpoint 0x1 is not supported. Discarding message`; keyboard, sensors and charger worked, and the stock kernel did not log it that night.

The Marker and touch (VERIFIED: EVIOCGABS and EVIOCGBIT through `apps/pen/tests/`, libinput 1.33.1 source, injected input on the panel; 2026-12-24/25):

| | Pen `Elan marker input` | Touch `Elan touch input` |
| --- | --- | --- |
| Axes | X 0..11180, Y 0..15340, pressure 0..4096, distance 0..65535, tilt X and Y -9000..9000 | multitouch X 0..2064, Y 0..2832, 10 slots |
| Keys | `BTN_TOOL_PEN`, `BTN_TOOL_RUBBER` (the eraser end), `BTN_TOUCH`, `BTN_STYLUS`, `BTN_STYLUS2` | |
| Properties | no `INPUT_PROP_DIRECT`; udev `ID_INPUT_TABLET`; libinput still applies a calibration matrix, because a tablet unknown to libwacom counts as a display tablet | `INPUT_PROP_DIRECT`; `ID_INPUT_TOUCHSCREEN` |

- Orientation: both digitizers report in the panel's portrait orientation, origin top left, unmirrored. For a landscape output turned 90 degrees clockwise onto the panel the libinput matrix is `0 1 0 -1 0 1` for both; the other orientations' matrices are in `docs/rootfs.md`. Every injected tap landed within 1 pixel in all four orientations.
- Palm rejection needs both devices in one `LIBINPUT_DEVICE_GROUP`; reMarkable's udev database has none. With omarkable's rule (numbered after libinput's own `80-libinput-device-groups.rules`) a finger tap while the pen hovered 2 cm away reached nothing.
- The kernel drops an event whose value equals the slot's last one, so a reader that starts while the digitizer has state must seed itself with `EVIOCGMTSLOTS` and `EVIOCGABS`, or the first finger after a restart reads x = 0.
- SDL3 sends every pen contact twice, as pen events and as a synthetic touch (`SDL_HINT_PEN_TOUCH_EVENTS`): one pen tap turned two pages in KOReader until `SDL_PEN_TOUCH_EVENTS=0`.
- Ink latency from the pen report to the bridge's swap: p50 55.8 ms, p90 72.5 ms, none of 724 reports missed (Xournal++, synthetic reports at 240 a second). The real Marker's report rate is UNKNOWN.
- Battery: the Marker reports through two power supplies of type `Wireless`, `elants-marker-battery` (the digitizer) and `nfc-marker-battery` (the CTN730 charger in the holder). On a fresh stock start both read `present` 0, `capacity` 0 and `status` Unknown (stock 3.29.1.0, 2 minutes of uptime, 2026-12-25), while earlier `nfc-marker-battery` read 99 % and Charging with the pen in its holder. A capacity of 0 therefore means "not known yet", not an empty pen: show it only while `present` is 1. A reading of the real Marker's charge through `elants-marker-battery` once it is connected has not been recorded (UNKNOWN).
- What the shell makes of them (2026-12-26, full mode, unplugged): `nfc-marker-battery` read `online` 1 with `present` 0 and `capacity` 0 while the pen was out of its holder, and `elants-marker-battery` `present` 0 with `capacity` 100. UPower 1.91.6 does not know the type `Wireless`, so it takes any power supply with an `online` file for line power, with a system scope (the drivers report no `scope`; UPower reads `type`, `scope` and `online` from sysfs only, so no udev rule or hwdb entry changes that): `upower -d` listed the holder as line power online and said `on-battery: no` on battery, and upstream's battery panel said CHARGING. `omarchy-battery-status --shell` (apps/barpanels) adds `charger offline` when no Mains or USB supply is online, and the bar's battery panel reads on battery from it (`rootfs/config/omarchy/bar/PowerFull.js`: header, rows and glyphs). A fix for every UPower client would be the drivers reporting `scope` Device. The bar's pen item (`omarkable.pen`, `PenState.js`) shows the digitizer's value while `present` is 1, else the holder's while the pen charges, else the last value it saw (`~/.local/state/omarkable/pen.json`), so it no longer vanishes when the pen leaves its holder.
- The NFC charger refused one I2C message during one resume (`ctn730-rm 5-0028: failed sending (-6)`, omk2, 2026-12-25); the next run did not repeat it. The touch controller logged once `elants_spi spi1.1: unknown packet: 0 0` 43 s after a start (omk3).
- The pen protocol (USI 2.0 per one project) is not visible from Linux: UNVERIFIED.

## 5. Security hardware: CAAM, OP-TEE, SNVS, fuses

### 5.1 CAAM, the crypto engine

The i.MX 8M Mini's CAAM ("Cryptographic Acceleration and Assurance Module", era 9) is on and serves Linux through one job ring (ring 2; rings 1 and 3 are `disabled` in the device tree, left to the secure world) with 52 algorithms registered. VERIFIED (kernel log `caam ... (Era 9)`, `/sys/bus/platform/drivers/caam_jr`, DT, `/proc/crypto`).

| Capability | State on the stock kernel | Status |
| --- | --- | --- |
| Hardware random numbers | `rng-caam` is the current `/dev/hwrng` source (quality 1024) and feeds the kernel pool; a CAAM DRBG is also registered (`prng-caam`) | VERIFIED (`/sys/class/misc/hw_random`, `/proc/crypto`) |
| AES in hardware | `cbc(aes)`, `ctr(aes)`, `ecb(aes)`, `gcm(aes)`, `rfc4106`/`rfc4543` (IPsec GCM) and AES with HMAC (`authenc`) at priority 3000, above the CPU's own AES instructions (priority 300) | VERIFIED (`/proc/crypto`) |
| AES-XTS (disk encryption) | not offered by CAAM here; `xts(aes)` is served by the CPU's Armv8 crypto extensions (`xts-aes-ce`). The stock encrypted home (`capi:xts(aes)-plain64`) therefore runs on the CPU, not on CAAM. | VERIFIED (`/proc/crypto`; `docs/full-mode.md` for the home's cipher) |
| RSA | `rsa-caam` and `pkcs1pad(rsa,sha256)` | VERIFIED (`/proc/crypto`) |
| Hashes and ECC | not exposed: `CONFIG_CRYPTO_DEV_FSL_CAAM_AHASH_API` is off, and no CAAM ECDH/ECDSA is registered (ECDH runs in software) | VERIFIED (`ferrari_defconfig`, `/proc/crypto`) |
| Userspace access | AF_ALG modules (`algif_hash`, `algif_skcipher`, `algif_aead`, `algif_rng`) and `cryptodev.ko` (for OpenSSL's devcrypto engine) ship as modules | VERIFIED (`/lib/modules`) |
| Kernel "trusted" keys sealed by CAAM | `trusted.source=caam` on the kernel command line; the stock home key is `:32:trusted:homekey` | VERIFIED (`/proc/cmdline`, `docs/full-mode.md`) |
| Black keys and black blobs | `/dev/caam-keygen` (NXP's key generator) plus tagged-key ciphers `tk(cbc(aes))` and `tk(ecb(aes))`: the AES key never exists in clear in Linux memory. NXP documents dm-crypt on top of it (`capi:tk(cbc(aes))-plain` with a `logon` key). No tagged XTS. | VERIFIED (`/dev`, `/proc/crypto`); dm-crypt recipe SOURCE CLAIM (NXP i.MX Linux User's Guide, "dm-crypt with CAAM's tagged key") |
| Swap encryption key | `logon:lpgpr:bootkey`, a 32-byte logon key used by the swap's dm-crypt table on the kernel command line | VERIFIED (`/proc/cmdline`, `/proc/keys` type count) |

What omarkable can do with it:

- **A PIN-released key without OP-TEE.** Generate a random data key as a kernel trusted key (`keyctl add trusted omk "new 32" @u`), store only its CAAM blob (`keyctl pipe`), and wrap that blob once more with a key derived from the user's PIN or passphrase (Argon2id). Unlock = derive, unwrap, `keyctl add trusted omk "load <blob>"`, then open a LUKS2 keyslot or dm-crypt table with it. A copied disk image is useless anywhere else, because only this chip's CAAM opens the blob. The weak point is rate limiting: it lives in omarkable's software, so someone with root on the unlocked tablet could try PINs through CAAM at Argon2 speed. A 6-digit PIN therefore protects against a stolen disk image, a long passphrase against a stolen tablet. Value high, effort medium.
- **Which key CAAM seals with.** CAAM derives blob keys from the one-time-programmable master key only while the chip's secure state machine is "trusted", which needs a closed (secure-boot fused) part; otherwise it uses a fixed test key. reMarkable states that Developer Mode keeps the early boot chain under secure boot (developer.remarkable.com, Developer Mode), which fits a closed part, and its own home encryption relies on the same mechanism. The secure state CAN be read without writing anything: the CAAM driver prints 'using insecure test key, enable HAB to use unique device key!' on every blob operation when the CAAM is not in secure or trusted mode (drivers/crypto/caam/blob_gen.c lines 108-111), and reMarkable's homekey load does a blob operation at every boot, so any boot's kernel log answers it (SOURCE CLAIM from the source; the tablet read is pending). Separately, trusted_caam seals every blob with the fixed key modifier 'SECURE_KEY' (security/keys/trusted-keys/trusted_caam.c), so any root kernel on this chip can unseal any trusted-key blob made on it. A two-tablet test (a blob made on one must fail to load on another) remains the end-to-end proof. UNKNOWN until read.
- **Hardware randomness** is already used by the kernel; no `rngd` needed.
- **Faster TLS or AF_ALG with CAAM?** No for small requests: measured on 2026-12-24, CAAM's `cbc(aes)` through AF_ALG ran at 37.7 MiB/s against 426 to 455 MiB/s for AES-XTS on the CPU's AES instructions (`cryptsetup benchmark`, `docs/encryption.md` section 3.1), because every request is a round trip through the job ring. CAAM also offers no XTS. VERIFIED.

### 5.2 TrustZone and OP-TEE

| Item | State | Status |
| --- | --- | --- |
| OP-TEE driver | OP-TEE OS revision 4.8, 30 MiB of reserved secure memory plus 2 MiB shared; `optee` bound to `firmware:optee`, `/dev/tee0` and `/dev/teepriv0`; on the stock OS `tee-supplicant` runs with its storage on `/data` (`mmcblk0p1`); in full mode it runs only for the seconds the home unlock takes (section 5.6). Each slot's bootloader copy carries its own OP-TEE build: `0f992e96` from `mmcblk0boot0` (slot a), `cb1f9310` from `mmcblk0boot1` (slot b) | VERIFIED (kernel log on both slots, drivers, `/dev`, process lists; `docs/storage.md`, 2026-12-25) |
| Enumerated trusted applications | one on the TEE bus: `d96a5b40-c3e5-21e3-8794-1002a5d5c61b`, OP-TEE's built-in "invoke tests" pseudo-TA, which is present when OP-TEE is built with embedded tests. The PKCS#11 TA that holds the home key is not a bus device; it is reached through `libckteec` | VERIFIED (`/sys/bus/tee/devices`, `pkcs11-tool --list-slots`); the pseudo-TA's identity SOURCE CLAIM (OP-TEE maintainers on LKML, 2021-10-11, "[PATCH v6 5/5] optee: add FF-A support") |
| reMarkable's use | OP-TEE's standard PKCS#11 TA (manufacturer "Linaro", model "OP-TEE TA") with three slots: `device-token` holds the wrapped home key, `user-token` is initialized ("user PIN to be changed"), slot 2 is uninitialized. `homekey load` logs in to `device-token` at every start and loads the key as a CAAM trusted key (section 5.6) | VERIFIED (stock `pkcs11-tool --module /usr/lib/libckteec.so.0.1.0 --list-slots`, read-only, no login; units and strings of `homekey` and `keystore` on 3.29.1.0) |
| PIN retry limit | the PKCS#11 TA saves its failure counter before it checks a PIN and locks the token after 7 failures; a successful login resets it | SOURCE CLAIM (OP-TEE `ta/pkcs11/src/pkcs11_token.c`, `PKCS11_TOKEN_USER_PIN_COUNT_MAX` 7); token flags read unchanged after omarkable's logins (VERIFIED) |
| eMMC RPMB (replay-protected storage) | `/dev/mmcblk0rpmb` present (4 MiB) and `tee-supplicant` supports it; whether OP-TEE anchors `/data/tee` in it (rollback protection for the retry counter) is UNKNOWN | VERIFIED (`/dev`); anchoring UNKNOWN |
| OP-TEE RNG, firmware TRNG | `optee-rng.ko` and `arm_smccc_trng.ko` ship as modules, not loaded; no OP-TEE RNG device is enumerated | VERIFIED (`/lib/modules`, `lsmod`) |

Can omarkable use OP-TEE for its own PIN-released key? Probably, without a custom TA: the keystore is OP-TEE's standard PKCS#11 TA, slot 2 is free, and the stock `libckteec` and `pkcs11-tool` reach it. A PIN as the token's user PIN would get the hardware-enforced 7-try limit that a PIN alone cannot have. Not tried: it needs a full backup of `/data` first (the store is shared with the stock home key), and two answers first, whether `/data/tee` is anchored in RPMB (otherwise restoring an old copy resets the counter) and whether a reMarkable update re-initializes tokens. OP-TEE runs only trusted applications signed with the key built into reMarkable's OP-TEE (SOURCE CLAIM, OP-TEE documentation), so a TA of our own is not an option. Details: `docs/encryption.md` section 4.2.

### 5.3 SNVS, watchdog and reMarkable's boot state

| Item | State | Status |
| --- | --- | --- |
| Secure RTC | `snvs_rtc` (`rtc0`); usable for wake alarms (`rtcwake`, systemd timers with `WakeSystem=`) | VERIFIED (bound driver) |
| Power key | `snvs_pwrkey` | VERIFIED |
| LPGPR registers | battery-backed SNVS registers where reMarkable keeps reboot mode, active slot and per-slot error counters, factory mode, the Developer Mode `secboot` bit, shutdown state, update status and a boot id | VERIFIED (DT `snvs_lpgpr` cells, `drivers/platform/remarkable/lpgpr.c`) |
| Hardware watchdog | `imx2-wdt` on `wdog1`, resets the board through the PMIC (`fsl,ext-reset-output`) | VERIFIED (DT, bound driver) |
| Tamper detection | the CAAM security-violation node (`caam_secvio`) is in the device tree but no driver is built | VERIFIED (DT, `ferrari_defconfig`) |

### 5.4 Boot chain

| Stage | What it does | Still protected in Developer Mode |
| --- | --- | --- |
| Boot ROM (in the SoC) | checks the first loader with High Assurance Boot against the SRK hash in the fuses | yes |
| SPL (eMMC boot partition of the active slot) | brings up the PMIC and LPDDR4 at 3000 MT/s, raises the slot's error counter and switches slots after three failed starts, loads Arm Trusted Firmware, OP-TEE and U-Boot | yes |
| U-Boot | shows the Developer Mode warning, loads `/boot/fitImage` from the active root (hash check only in Developer Mode), picks the device tree for the PCB revision | yes (the warning cannot be removed) |
| Linux kernel and device tree | reMarkable's `fitImage`; in Developer Mode an unsigned one of our own also starts | no |

Sources: reMarkable's Developer Mode documentation for what stays protected; `board/reMarkable/ferrari/spl.c` (U-Boot 3.29.1.0) and `docs/full-mode.md` for the slot logic (section 4.9). A tablet that starts neither slot is restored over USB with reMarkable's recovery tool, which also turns Developer Mode off: SPL enters USB recovery by itself when both counters are at 3, or by hand (on and charging over USB, hold power 25 to 30 s, release, press once for 1 to 2 s; it enumerates as USB `1fc9:0134`).

Developer Mode, as omarkable's installer documents it (`docs/install.md`; VERIFIED on this tablet unless marked):

- Where: Settings > General > Paper tablet > Software > Advanced > Developer mode. Turning it on erases the tablet once (SOURCE CLAIM, reMarkable; sync the notebooks to the reMarkable cloud first).
- Access: root over SSH at `10.11.99.1` on the USB-C cable, the address the tablet always has there. The root password is shown on the tablet under Settings > General > Help > About > Copyrights and licenses (General Information).
- Identity: `/proc/device-tree/model` reads `reMarkable Ferrari`; `secboot` reads `unlocked` and the `lock_dirty` fuse reads `dirty` for good once the tablet was ever unlocked (section 5.5).
- What it allows: U-Boot shows a warning that cannot be removed and loads `/boot/fitImage` with a hash check only, so a kernel built from reMarkable's source starts (omarkable's own kernel, every start on 2026-12-25); the boot ROM, SPL and U-Boot stay under secure boot (SOURCE CLAIM, reMarkable).

Start time (VERIFIED, full mode, 2026-12-25; the restart figures were measured on the USB cable):

| Measure | Value | How |
| --- | --- | --- |
| Kernel start to the lock screen on the panel | 15.6 s | full mode's journal of one start (morning of 2026-12-25); the bootloader is not counted |
| First full-mode start (stock kernel, home in the slot) | `systemd-analyze`: 334 ms kernel + 10.8 s userspace, `graphical.target` at 5.5 s | 2026-12-25 01:19 UTC |
| Later starts (omarkable kernel `omk3`, home on the data partition) | `systemd-analyze`: 0.31 s kernel + 19.55 s userspace (median of 5); opening the home with reMarkable's key (`omarkable-storage`) 5.29 s; the desktop service starts at 9.23 s | 2026-12-25 13:12 EST onward; the userspace figure ends with the boot acknowledgement, which waits for the panel |
| Kernel start to the complete bar on the panel | 24.71 s (median of 3) | the bridge's panel image polled from the computer, tablet clock synchronized |
| Restart command to the usable desktop | 32.94 s (median of 3), of which the shutdown is 3.98 s and SPL, ATF, OP-TEE, U-Boot and kernel loading about 4.2 s (ESTIMATE) | the same runs; power-on to desktop is about 28.9 s (ESTIMATE, a cold start was not timed) |
| Restart command to the boot acknowledgement | 20 to 29 s | every armed full-mode start (section 4.9) |
| Restart command to the lock screen (a PIN set) | 24.79 s (median of 3: 24.88, 24.79, 24.63), was 28.50 s with v1.0.5's code; issued from the lock screen 27.06 s (1 run; was 30.8 and 31.3 s) | 2026-12-29, build v1.0.830-f224ed9 (the code of v1.0.6), on the USB cable: `systemctl reboot` over SSH from the unlocked desktop, timed on the computer's clock (SYNC lines) until the lock screen is in sway's frame (grim on the tablet, CLOCK_BOOTTIME); restart to kernel start 8.01 s, kernel start to the lock screen 16.78 s |
| Opening the home (`omarkable-storage`, unit start to done) | 3.02 s (median of 3), was 6.09 s | the same runs; [storage.md](storage.md) section 3.1 |

The later figures include the home unlock (5.3 s; 3.0 s since v1.0.6), which the first start did not have. Scripts and the full benchmark set: `tools/bench/perf/` and `docs/benchmarks.md` (being merged as of this writing).

### 5.5 Fuses (read only)

reMarkable's `lpgpr` driver exposes a few OTP fuse fields read-only under `/sys/devices/platform/lpgpr/`. omarkable never writes fuses, and nothing on this page needs a write. Values VERIFIED on this tablet (full mode, 2026-12-25; `root_part` read `b`, the slot full mode runs from).

| Attribute | Source | Meaning | Value on this tablet |
| --- | --- | --- | --- |
| `secboot` | SNVS LPGPR bit (not a fuse) | `unlocked` in Developer Mode | `unlocked` |
| `lock_dirty` | OTP fuse GP2 bit 32 | `dirty` once the tablet has ever been unlocked; a fuse cannot be cleared, so this marks the unit permanently | `dirty` |
| `device_type` | OTP fuse GP2 bit 34 | `public` (retail) or `engineering` | `public` |
| `srk1` to `srk4` | OTP SRK revoke bits | which of reMarkable's four secure-boot signing keys are revoked | `srk1` revoked, `srk2` to `srk4` active |
| `arb_index` | OTP GP5 (384 bits) | anti-rollback index: the oldest software generation the bootloader accepts | `0` |
| SoC unique id, MAC seed | OCOTP 0x410 to 0x420 | unique per chip; U-Boot derives the Wi-Fi MAC address from it | deliberately not printed |

### 5.6 The home partition's key: how it is opened

The 48.7 GiB `home` partition (`mmcblk0p5`) is dm-crypt with a key that needs no user input and that only this chip's CAAM can unseal. VERIFIED (stock units and scripts on 3.29.1.0, `dmsetup table` with the key elided, `/proc/crypto`, a read-only probe and then every full-mode start on 2026-12-25; `docs/storage.md`, `docs/encryption.md`).

| Item | Fact |
| --- | --- |
| Mapping | `home-encrypted-disk`, table `capi:xts(aes)-plain64 :32:trusted:homekey`: a 32-byte XTS key (AES-128-XTS), 512-byte sectors; inside, ext4 labeled `home` |
| Cipher engine | the CPU's Armv8 AES instructions (`xts-aes-ce`, about 445 MiB/s per core): CAAM has no XTS. The layer cost 23 % of random 4 KiB read throughput at queue depth 16 and nothing visible at depth 1 |
| Key | a CAAM trusted key (`trusted.source=caam` on the command line) named `homekey`, made from a blob that only this chip's CAAM unseals |
| Where the blob lives | as a private object in the `device-token` slot of OP-TEE's PKCS#11 TA, whose storage is `/data/tee` on `mmcblk0p1` |
| Stock order at every start | `data.mount` (p1 at `/data`, `rw,sync,data=journal,journal_checksum`), `tee-supplicant.service`, `keystore.service` (`keystore init`), `homecryptor.service` (`homecryptor start`, which runs `homekey load`: log in to `device-token`, read the wrapped key, `add_key("trusted", "homekey", "load <blob>")`, map p5, then `homekey unload`), then `home.mount` |
| PIN plumbing | `homekey` carries a `systemd-ask-password --keyname=userpin` path and handles the token's low-count, final-try and locked flags, but 3.29.1.0 starts without asking anything; reMarkable's passcode locks the UI, not the data. `homecryptor suspend` can wipe the key from the mapping (`dmsetup message ... key wipe`) |
| What it protects | the eMMC taken out of the tablet (chip-off, or a copy of p5) is unreadable; anyone with a root shell on the running tablet reads everything |

Opening it from a second OS (what omarkable's full mode does at every start, VERIFIED 2026-12-25):

1. Mount the stock slot `ro,noload` inside a private mount namespace (`unshare -m`), with fresh `proc`, `sys` and `devtmpfs`.
2. Mount p1 there exactly as the stock fstab does. It must be read-write: `tee-supplicant` opens its storage files `O_RDWR`, so a read-only `/data` fails every PKCS#11 call.
3. Start the stock `tee-supplicant` in a chroot of that slot; then in one session keyring (`keyctl session`) the stock `homekey load`, `dmsetup create` with reMarkable's own table, and `homekey unload`.
4. Stop the supplicant and leave the namespace, so p1 and the slot are mounted nowhere afterwards. Close the mapping at shutdown, so the stock side's `fsck` finds the home clean.

Never run `keystore init` (it can initialize a token) or `homecryptor` (it encrypts a plain ext4 partition in place and can provision a new key), and refuse to touch p5 when `blkid` sees a plain filesystem there. Each failed login counts toward the 7-try lock and the counter is saved before the check, so log in once per start, record a failure and retry only on request; every successful stock start resets the counter. Image p1 to a computer before the first attempt (omarkable did).

Results on this tablet: the token list before and after the login unchanged (no "user PIN count low"); `dmsetup create --readonly` first, then `blkid` `LABEL=home TYPE=ext4` and `dumpe2fs -h` state clean before anything was written; it worked from slot b with that slot's older OP-TEE build (`cb1f9310`) and the 3.29.1.0 `homekey`; at every start it takes about 5.3 s (`omarkable-storage.service`); back on the stock side `systemd-fsck` reported `home: clean` and the notebooks were unchanged. After a reMarkable update changes both bootloader copies, the unlock must be checked again (UNKNOWN until then).

The `swap` partition (`mmcblk0p4`) uses a different key: `logon:lpgpr:bootkey`, a 32-byte logon key that U-Boot hands to the kernel for the swap's dm-crypt table (`/proc/cmdline`, `/proc/keys`). omarkable's full mode never swaps on it and masks hibernation.

## 6. USB both ways

### 6.1 The port

The USB-C port is a FUSB303B Type-C controller in front of the first ChipIdea USB 2.0 controller. The device tree describes the connector as a power sink only (`power-role = "sink"`), but reMarkable's `fusb303b` driver ignores that and registers a **dual-role** port with Try.SNK (`cap.type = TYPEC_PORT_DRP`, `cap.data = TYPEC_PORT_DRD`, `drivers/usb/typec/fusb303b.c`). On attach it reads what the other side is:

- a charger or computer (the other side pulls the line up): the tablet is a power sink and a USB device; this is today's behaviour;
- a device or an OTG adapter (the other side pulls the line down): the driver switches the MAX77963 charger into its reverse boost (`charger_mode` = "OTG Supply", 5 V on VBUS) and tells the ChipIdea controller to become a USB **host** (`usb_role_switch_set_role(..., USB_ROLE_HOST)`).

VERIFIED in the driver source and DT (`otg-current-limit = <0x0>; /* 500mA */`, `usb-role-switch` on `usbotg1`) and on the tablet: `/sys/class/typec/port0/port_type` reads `[dual] source sink`, with `power_role` sink, `data_role` device and `power_operation_mode` 1.5A while a computer is connected (full mode, 2026-12-25). Host mode itself is not yet tried with a device plugged in. The port has no USB Power Delivery (the FUSB303B reads only the 1.5 A / 3 A current advertisement), so it can neither negotiate higher voltages nor take power and be host at the same time.

The USB Ethernet link is one gadget on the first controller with two functions, RNDIS (`usb0`) and ECM (`usb1`), each with its own DHCP server on the stock OS, so Windows and macOS each find a driver they know; the tablet is `10.11.99.1` on both. The second controller is registered but reads `not attached`; where it is wired is UNKNOWN. VERIFIED (full mode `/sys/kernel/config/usb_gadget`, `/sys/class/udc`; stock `udhcpd-usb0`/`usb1` processes).

While a cable to a computer or a charger is in, the USB controller holds the memory bus at its high set point, which costs about 0.46 W and hides the idle state a battery user has (section 8.3). Measure idle power and memory-bound latency with the USB data role off (`echo none > /sys/class/usb_role/ci_hdrc.0-role-switch/role`, the tablet reached over Wi-Fi), never only over the cable. VERIFIED (2026-12-25).

### 6.2 Device mode: what the tablet can look like to a computer

The stock kernel builds the configfs gadget layer in (`CONFIG_USB_CONFIGFS=y`) with these functions (`ferrari_defconfig`; omarkable's kernel from omarkable-kernel `config/omarkable.config`):

| Function | Stock kernel | omarkable's kernel | What it gives | Status in omarkable |
| --- | --- | --- | --- | --- |
| RNDIS, CDC ECM (+ subset), EEM | built in | built in | network over USB: the `10.11.99.1` link | in use, the default (Settings > USB > Network) |
| CDC NCM | built in | built in | faster USB networking than RNDIS/ECM; native on macOS, Linux and Windows 11 | not used yet |
| FunctionFS | built in | built in | any function implemented in userspace (MTP with `umtp-responder`, adb with `adbd`) | MTP left out on purpose: macOS has no MTP support of its own, and the tablet cannot tell which computer is on the other end (`docs/usb.md`) |
| Loopback and source/sink | built in | built in | USB test functions | n/a |
| Mass storage (a real USB drive that Finder and Explorer mount) | not built; `USB_CONFIGFS_MASS_STORAGE` is a bool under `USB_CONFIGFS=y` that selects `USB_F_MASS_STORAGE` into the kernel image, so it cannot be added to the stock kernel as a plain module | built in since `v6.12.49-omk3` (`CONFIG_USB_CONFIGFS_MASS_STORAGE=y`; `usb_f_mass_storage.ko` listed in `modules.builtin`) | export a dedicated image file, never a mounted filesystem | Settings > USB > Drive and reMarkable files, with a 120 s automatic return to Network |
| Serial (CDC ACM) | not built | not built (`CONFIG_USB_CONFIGFS_ACM` would add it) | a login console over the cable | DESIGN |
| HID (keyboard, mouse, pen tablet) | not built | not built (`CONFIG_USB_CONFIGFS_F_HID` would add it) | the Paper Pro as a USB drawing tablet for a computer, forwarding the Marker | DESIGN |
| UVC, MIDI, printer, audio | not built | not built | not useful here | n/a |

On the stock kernel the built-in functions are exactly `usb_f_ecm`, `usb_f_ecm_subset`, `usb_f_eem`, `usb_f_fs`, `usb_f_ncm`, `usb_f_rndis` and `usb_f_ss_lb`, and no `usb_f_*` module ships. omarkable's full mode runs a configfs gadget named `omarkable` with RNDIS and ECM on the first controller (`configured`, high speed); the second controller is idle there. VERIFIED (`modules.builtin`, `/lib/modules`, `/sys/kernel/config/usb_gadget`, `/sys/class/udc`, full mode 2026-12-25).

The drive mode on the tablet (VERIFIED 2026-12-25, full mode on `v6.12.49-omk3`, a MacBook with Apple silicon on the cable; `docs/usb.md` section 5):

- The drive is a second configfs gadget, `omarkable-drive`: Linux Foundation `1d6b:0104`, one mass-storage function, LUN 0 removable, a FAT image; the network gadget is stopped while it is bound, so a timer brings the network back after 120 s unless someone taps Keep on the tablet.
- A Mac leaves a new USB device enumerated but unconfigured until someone at the Mac answers "Allow accessory to connect? Do you want to connect omarkable Paper Pro Drive to this Mac?": until then the tablet's controller reads `addressed`, not `configured`, and `diskutil list` shows nothing. After Allow the 64 MB drive mounted read-write 2 s later (FAT16, 480 Mb/s, 500 mA requested), macOS wrote to it, and the writes reached the tablet. Read `/sys/class/udc/*/state` before blaming the gadget.
- Before omk3 the same mode was proven with a `usb_f_mass_storage.ko` built from the same tree and loaded from `/tmp` (not shipped). Decide whether the function exists from the running kernel's own `modules.builtin` or `modprobe` by name, never from `/sys/module`, which also lists a hand-loaded module.

### 6.3 Host mode: what can be plugged in

Nothing has been plugged in yet: every row is read from the kernel configuration, the module lists and loading each module on the tablet with no device attached (omarkable-kernel `docs/testing.md`, 2026-12-25). The stock-modules column is what omarkable-kernel can build for reMarkable's own kernel as plain modules (with the stock kernel's symbol CRCs, refused unless the stock kernel image stays byte-identical); options that need code in the kernel image fail that gate.

| Device | Needs in the kernel | reMarkable's kernel (plus the stock-modules set) | omarkable's kernel (`v6.12.49-omk3`) | Power (500 mA budget from the tablet) | Verdict |
| --- | --- | --- | --- | --- | --- |
| USB keyboard, mouse | `usbhid`, `hid-generic` | `hid-generic` built in, `usbhid.ko` ships as a module | the same | tens of mA | should work on both (not tried) |
| YubiKey OTP (types like a keyboard) | `usbhid` | as above | as above | under 100 mA | should work on both |
| YubiKey PIV, OpenPGP, OATH (CCID smart card) | only usbcore; `pcscd` + `ccid` talk to it from userspace through libusb | yes | yes | under 100 mA | should work with the `pcsclite` and `ccid` packages in the root (not tried) |
| YubiKey FIDO2 / U2F (passkeys, `ssh -sk` keys) | `hidraw` | no: `HIDRAW` is a bool inside the built-in HID core | `HIDRAW=y`, `USB_HIDDEV=y` | under 100 mA | omarkable's kernel only |
| USB thumb drive, SD card reader | SCSI core, `sd_mod`, `usb-storage` (`uas`), plus `vfat`/`exfat` for typical drives | no: SCSI (selects `SG_POOL`) and FAT/exFAT (select `LEGACY_DIRECT_IO`) need code in the image; no `/dev/fuse` for exfat-fuse either | all as modules, plus `ntfs3`; `usb-storage`, `uas`, `vfat` and `exfat` loaded, vfat and exFAT images mounted read-write over loop and read back | 100 to 300 mA typical, fine | omarkable's kernel only |
| Bus-powered hard disk or SSD enclosure | as above | as above | as above | 500 to 900 mA, spin-up above 1 A | needs a powered hub |
| USB Ethernet (RTL8152/8153, AX88179, CDC ECM/NCM adapters) | `usbnet`, `cdc_ether`, `cdc_ncm`, `r8152`, `ax88179_178a` | `cdc_ether`, `cdc_ncm` and `r8153_ecm` in the stock-modules set (loaded on the stock kernel without a CRC refusal); `r8152` and AX88179 need `PHYLIB` in the image | all as modules, each loaded | 150 to 350 mA | about 300 Mbit/s at most over USB 2.0 |
| Phone tethering | `rndis_host` (older Android), `cdc_ncm` (newer), `ipheth` plus `usbmuxd` (iPhone) | NCM only | all, since `v6.12.49-omk3` | n/a (the phone powers itself) | omarkable's kernel |
| USB serial adapters, microcontroller boards | `cdc-acm`, `usbserial` with `ftdi_sio`, `cp210x`, `ch341` | none | all as modules since `v6.12.49-omk3`, each loaded | tens of mA | omarkable's kernel only |
| USB Wi-Fi or Bluetooth dongle | per chip, plus firmware | none | none | varies | pointless: both radios are built in |
| Webcam (UVC) | media core, `videodev`, `uvcvideo` | no media support | no media support | 150 to 500 mA | low value on e-ink |
| Several devices, or anything over 500 mA | a hub | hub support is in usbcore | the same | a self-powered hub carries the load | a self-powered USB-A hub on a USB-C OTG adapter should work (not tried); a USB-C hub with Power Delivery pass-through may instead offer power to the tablet, which then turns into a device: UNKNOWN per hub |

Everything drawn from the port comes out of the tablet's battery through the charger's boost converter, which stops at 500 mA; the tablet cannot charge while it is host. Modules built for the stock kernel load unsigned (taint flag E) and must be rebuilt for every reMarkable kernel release, with the stock kernel's CRCs fitted (omarkable-kernel `build.sh stock-modules`, `tools/modcrc.py`).

## 7. Wi-Fi and Bluetooth

| Item | Value | Status |
| --- | --- | --- |
| Chip | NXP IW611: 2.4 and 5 GHz, 1x1 Wi-Fi 6 (802.11ax), Bluetooth 5.4 with LE | chip VERIFIED (DT node `iw611`, SDIO `0471:0205`, driver `iw61x`); Wi-Fi features VERIFIED below; Bluetooth 5.4 SOURCE CLAIM (NXP IW611 product page and data sheet) |
| Radios certified | the FCC filing for the Paper Pro (FCC ID `2AMK2-RM02AA`, model RM02A) has test reports for Bluetooth classic, Bluetooth LE, Wi-Fi 2.4 GHz, Wi-Fi 5 GHz in U-NII-1 to 3, U-NII-4 (5.85 to 5.895 GHz) and DFS channels, plus a low-power transmitter report (FCC class DXX, the usual class for 13.56 MHz NFC such as the pen charger) | SOURCE CLAIM (FCC exhibit list for `2AMK2-RM02AA`) |
| Wi-Fi link | SDIO 3.0, 4-bit, on uSDHC2; the card keeps power in suspend (`keep-power-in-suspend`) and may wake the system (`wakeup-source`); Wi-Fi was associated after every deep suspend tested (by the kernel source it is disconnected during a suspend without a WoWLAN trigger and iwd reconnects at the wake: next rows) | VERIFIED (DT; full mode 2026-12-25); the disconnect while asleep from source only |
| Wi-Fi driver settings from the DT | station mode at start (`drv_mode = <0x1>`); IEEE power save on (`ps_mode = <1>`); ARP answered by the firmware while the host sleeps (`hs_auto_arp = <1>`); follows the access point's country (`country_ie_ignore = <0>`); MAC address generated by U-Boot from the SoC unique id | VERIFIED (DT `sdxxx-wlan@1`) |
| What the driver reports (`iw phy`, wiphy `mwiphy0`) | HT20/40, VHT and HE (802.11ax) on both bands, channel widths up to 80 MHz (no 160 MHz), one spatial stream (HE MCS 0 to 11), SU and MU beamformee; interface modes managed, AP, AP/VLAN, monitor, P2P client and P2P GO (the driver offers them although the DT starts station mode only); ciphers CCMP-128/256, GCMP-128/256, TKIP, WEP, CMAC, GMAC-128/256; SAE (WPA3) through the AUTHENTICATE command; channels 1 to 11 at 2.4 GHz and 36 to 177 at 5 GHz, 52 to 144 with radar detection, 169 to 177 (U-NII-4), under the regulatory domain the tablet had | VERIFIED (`iw` 6.17 on stock 3.29.1.0, 2026-12-25) |
| Wake-on-WLAN | any traffic, disconnect, magic packet, pattern match (up to 10 patterns of 1 to 20 bytes, offset up to 50), GTK rekeying and GTK rekey failure; 8 coalesce rules | VERIFIED (`iw phy`) |
| Wake-on-WLAN, what the triggers really do | (1) Without any WoWLAN trigger, cfg80211 disconnects every Wi-Fi interface at each suspend (`net/wireless/sysfs.c` `wiphy_suspend` calls `cfg80211_leave_all` when `wowlan_config` is empty): a sleeping tablet is off the network, and iwd reconnects after the wake. Any trigger keeps the association. (2) On every suspend with the card powered, reMarkable's IW61x driver activates the firmware's host sleep (`woal_sdio_suspend` calls `woal_enable_hs`, wake signal over the SDIO interrupt, `HOST_SLEEP_DEF_GPIO` 0xff) and marks the SDIO interrupt as a wake source (`MMC_PM_WAKE_SDIO_IRQ`). (3) The driver's `woal_cfg80211_suspend` sets the host-sleep conditions to 0 for the magic packet, for patterns and with no trigger (no data frame wakes by itself), 0x04 (MAC events) for "any" or "disconnect"; it never turns the magic packet or the patterns into a firmware filter (`woal_set_get_wowlan_config` has no caller). (4) reMarkable added its own firmware filter (`wlan_generate_remarkable_custom_filter` in `mlan_misc.c`, sent with the ARP-offload filter whenever the tablet has an IPv4 address): in host sleep, any TCP frame over IPv4 or IPv6 is let through and wakes the host, while the firmware answers ARP. So an SSH attempt wakes a tablet armed with any trigger, and on reMarkable's driver a UDP magic packet does not; omarkable-kernel's `patches/0007` (release `v6.12.49-omk4`) adds the magic packet filter (the MAC 16 times at offset 56 for UDP, 28 for EtherType 0x0842, as upstream mwifiex does). (5) The SDIO host (`30b50000.mmc`) gets `power/wakeup` enabled at probe because the DT has `keep-power-in-suspend` and `wakeup-source`; the DT property `fsl,sdio-async-interrupt-enabled` is read by no driver in this kernel | VERIFIED (reMarkable's 3.29.1.0 kernel source: cfg80211, `sdhci-esdhc-imx.c`, the `nxp-iw61x-driver` tree, read 2026-12-25); the wake itself VERIFIED on the tablet 2026-12-26 (next row) |
| Wake-on-WLAN in omarkable | Settings > Network > Wake on LAN (`OMK_WAKE_NET`, off by default; on by itself while an agent's stay-awake hold is set): right before each suspend `omarkable-wakenet arm` runs `iw phy mwiphy0 wowlan enable magic-packet` (the driver names its wiphy `mwiphy0`; the helper reads the name from sysfs) and enables the SDIO host's `power/wakeup`, and `disarm` puts both back after the wake and names the waking interrupt; `tools/wake-tablet.sh` sends a magic packet plus a TCP nudge at port 22 from a computer on the tablet's network. On the tablet (full mode, 2026-12-26, the setting On, sent from a Mac mini on the same network): on `v6.12.49-omk4` a magic packet alone woke deep sleep 3 times out of 3, the kernel logging `PM: Triggering wakeup from IRQ 200 (mmc1)` (the SDIO Wi-Fi card) 0.1 to 1.1 s after the packet, `iw61x: hs_wakeup_reason = MAGIC PATTERN`, and `wlan: omarkable: wake on magic packet armed` at each suspend; SSH over USB answered 5.6 s after the packet; the same packet for a wrong MAC sent first left it asleep for over a minute; the RTC fallback (180 s) was never reached. The TCP nudge alone woke it in 0.6 s (SSH 5.8 s); the firmware names that reason `MAGIC PATTERN` as well, so the label means any filter match. On `v6.12.49-omk3` the magic packet did not wake it (the RTC did) while the TCP nudge did. One of five suspends woke by itself about 1 s after entry (IRQ 200, `hs_wakeup_reason = NON-MASKABLE EVENT`, no Wi-Fi disconnect logged): a firmware event, cause not known yet | VERIFIED (omk4 device test 2026-12-26, omarkable-kernel docs/testing.md section 8.2) |
| Wake filters by name (omk7), the extension point | omarkable-kernel `patches/0009` (`v6.12.49-omk7`) turns the host-sleep wake filters into a list of names, `/sys/module/iw61x_mlan/parameters/omk_wake_filters` (0644, comma separated, read at every suspend, default `magic`): `magic` = the magic packet entry of `patches/0007` (with the WoWLAN magic-packet trigger), `tcp-any` = reMarkable's any-TCP entry, which its driver had appended to every table, so a server closing an idle connection of an app (gurk, the Signal client, every 1 to 2.5 min on 2026-12-29) woke the tablet. Unknown names are ignored with a kernel log line. `omarkable-wakenet arm` writes the list before each sleep: `magic` for Settings > Network > Wake on LAN > Wakes on > Magic packet (the default), `magic,tcp-any` for Any network traffic, then every name in the drop-in files `/etc/omarkable/wake.d/*.conf` (one per line, `#` comments, root-owned and not writable by others; none ship). That directory is the extension point: a later kernel can add a filter such as `tcp-port:N` (an incoming TCP connection to local port N, for example 22 for SSH alone: two MEF entries matching TCP and the destination port at the IPv4 and IPv6 offsets; not built yet) and a drop-in line turns it on. Design note, not built: apps that only make outgoing connections (the Signal client) cannot be matched by any packet filter, because nothing arrives that is addressed to them until they ask; letting such an app through while asleep would be a periodic dark wake window (an RTC alarm, the allowed apps sync, the Sleeping screen shows a small notification mark, back to sleep). Every other wake source while asleep: [Display and power](guide/display-and-power.md#sleep-and-auto-sleep-full-mode) (only the power key, the cover and Wake on LAN) | design and code VERIFIED in this repository and omarkable-kernel 0009 |
| Wake-on-WLAN cost while asleep | staying associated in IEEE power save: about 1.9 to 2.2 mA in the IW611 data sheet's IEEE-PS rows (DTIM 1 at 2.4 GHz, DTIM 3 at 5 GHz), against about 0.4 to 0.55 mA with Wi-Fi and Bluetooth in deep sleep, so roughly 4 to 7 mW more while asleep (the rail voltage of those rows not read: 1.8 to 3.3 V); with reMarkable's 90-day standby claim (about 10 mW on average from 21.6 Wh) that is 40 to 70 % more drain asleep, about 55 to 65 days of standby instead of 90, plus a full wake for every stray TCP connection attempt the tablet receives | ESTIMATE (NXP IW611 data sheet Rev. 8.0, power consumption table, as quoted by its search index; not measured) |
| Power save | `iw dev wlan0 get power_save`: on (the stock default); omarkable's Performance profile turns it off | VERIFIED (stock 3.29.1.0, 2026-12-25) |
| Link quality from userspace | neither kernel has `/proc/net/wireless` (wireless extensions are off): read the link with `iw dev wlan0 link` (nl80211, no root needed) or iwd | VERIFIED (stock OS and full mode on the stock kernel, 2026-12-25; omarkable's kernel leaves that option as reMarkable set it) |
| Bluetooth link | UART3 with RTS/CTS, NXP UART protocol driver `btnxpuart`, separate wake lines both ways | VERIFIED (DT, `lsmod`) |
| Bluetooth controller | reMarkable blacklists `btnxpuart` (`/etc/modprobe.d/btnxpuart.conf`), which only stops autoloading: `modprobe btnxpuart` brings `hci0` up in under 5 s (the driver reads chip id 0x7601, which it names IW612, and downloads `nxp/uartspi_n61x_v1.bin.se`, 412,940 bytes in about 2 s), and systemd starts the stock BlueZ 5.86. Wi-Fi stayed connected through the bring-up. HCI and LMP versions not read | VERIFIED (stock 3.29.1.0, 2026-12-24, `docs/bluetooth.md`); versions UNKNOWN |
| Bluetooth controller wedged after an off and on | full mode, omarkable's kernel `v6.12.49-omk4`, 2026-12-27. **What happened**: the controller stopped answering at about 15:10, thirteen minutes before the off and on, as the bonded headset's A2DP link dropped (bluetoothd: `No reply to Close request`, disconnect reason 19); from then every command timed out (`command 0x2005 tx timeout`, LE Set Random Address, then 0x2041 and 0x2039), and reconnecting the headset failed. At 15:23 the off with upstream's `omarchy-bluetooth-power` (the rfkill soft block) took 38 s because each command timed out, and the driver's return to 115200 baud got no answer (`Setting baudrate failed (-110)`). reMarkable's copy of `btnxpuart` (two changes on top of NXP's `lf-6.12.49-2.2.0` driver: `HCI_QUIRK_NON_PERSISTENT_SETUP` and that return to 115200 in `nxp_shutdown()`, which NXP itself dropped in upstream commit 61a9c6e39c8d) reruns its setup at every power on at 115200 only, so a controller left at 3000000 baud is never reached again: every later power on failed (`FW already running`, `Opcode 0x0c03 failed: -110`, `Reset before setting local-bd-addr failed`). The driver's own recovery never ran: it sets `hdev->reset`, and this 6.12 core calls `hdev->cmd_timeout` on a command timeout. A driver reload (it pulses `IND_RST_BT`, GPIO4_IO5, the DT's `reset-gpios`) did not reset the Bluetooth core, and 67 s after it the Wi-Fi firmware died too (`iw61x: ... no heart beats`, `SDIO In-band Reset Fail`, `wlan0` gone). **Measured afterwards** (same day, details in docs/bluetooth.md, "A controller that stops answering"): on a healthy controller 14 of 14 off and on cycles with upstream's command worked on omk4, so the off and on does not wedge it by itself; `IND_RST_BT` held 5 s left the hung core as it was; powering the whole IW612 off and on without a restart (unbinding `btnxpuart` and the SDIO host `30b50000.mmc`, which drops `WIFI_3V3`, then binding both again) brought back both Bluetooth (firmware downloaded) and Wi-Fi (associated again); NXP's in-band reset (`0xfcfc`) resets a controller that still takes commands. The fix: omarkable-kernel `patches/0008` (release `v6.12.49-omk5`, pinned in `full/kernel-pin.env`): setup finds the controller's speed (115200, then 3000000) and the independent reset runs on a command timeout; on the tablet (omk5 installed as a draft through `omarkable-kernel set omarkable`, one armed attempt, acknowledged) the same induced state came back at the next power on (`Controller answered at 3000000 baud, not at 115200`), a command timeout started the in-band reset (`Command timeout, resetting the controller`), 20 of 20 off and on cycles with upstream's command worked (each after a scan), and Bluetooth was powered and scanning after a deep suspend of 59 s | VERIFIED (dmesg, bluetoothd's log, the DT and the driver source on the tablet and in reMarkable's 3.29.1.0 source); why the controller stopped answering at 15:10 UNKNOWN |
| Bluetooth profiles in the kernel | BNEP (network) as a module, `uhid` for HID done in userspace by BlueZ (`UserspaceHID=true` by default in BlueZ 5.86). HIDP and RFCOMM are `=y` in `ferrari_defconfig` under `CONFIG_BT=m`, which Kbuild never links: the stock kernel has neither (no `hidp_` or `rfcomm_` symbol in `/proc/kallsyms`, no objects in the vendor build tree). omarkable's kernel and the stock-modules set build both as modules | VERIFIED (`lsmod`, `/proc/kallsyms`, build tree; HIDP and RFCOMM loaded on the tablet 2026-12-25) |
| Classic Bluetooth audio | with PipeWire's Bluetooth plugin (full mode): A2DP source and sink endpoints (SBC, AAC, aptX, aptX HD, LDAC, Opus, as bluetoothd logged them; PipeWire 1.6.12) and HFP gateway registered, the adapter advertising Audio Source, Audio Sink, Handsfree Audio Gateway and Handsfree; a 12 s scan beside it kept Wi-Fi at 12 of 12 pings; HFP's RFCOMM from omarkable's kernel; SCO over HCI (headset microphone) untested | VERIFIED (full mode, omk4, 2026-12-26); playback with a headset UNKNOWN |
| LE Audio | needs ISO channels in the controller (Bluetooth 5.2 and later) plus an audio stack (PipeWire); the tablet has no speaker, so only Bluetooth headphones would play | UNKNOWN until the HCI features are read |
| 802.15.4 (Thread, Zigbee) | not present: that radio belongs to the IW612, and the DT wires none | VERIFIED (DT) |
| Networking for VPNs in omarkable's kernel (`v6.12.49-omk4`) | `/dev/net/tun` opens and tailscaled opened 4 TUN queues; `wireguard.ko` and `tun.ko` ship. No nf_tables (`nft` and Arch's nftables-based `iptables`: "Protocol not supported"); legacy iptables works (modules `ip_tables`, `iptable_filter`, `iptable_nat`, `iptable_mangle`, `ip6_tables` and friends, `nf_conntrack`, `nf_nat`, `xt_MASQUERADE`, `xt_conntrack`, `xt_addrtype`, `xt_tcpudp` load on demand) but `xt_mark` is missing (`-j MARK`: "Extension MARK revision 0 not supported"); no policy routing (`ip rule`: "Operation not supported", IPv4 and IPv6). Tailscale therefore runs with netfilter off and without IPv6 inside the tailnet (docs/guide/tailscale.md) | VERIFIED (tablet, full mode, `iptables-legacy`, `ip rule`, tailscaled's log, 2026-12-26) |

What omarkable can use: keep Wi-Fi power save on (it is the default), turn Bluetooth off when nothing is paired, and Wake-on-WLAN for a wake from sleep: built as Settings > Network > Wake on LAN (off by default for its sleep cost, above), not yet tried on a tablet. The device test that settles it: docs/guide/network.md, "Wake on LAN".

## 8. Power: battery, drain, profiles, refresh levels

### 8.1 How to read the fuel gauge

reMarkable's `max1726x` driver scales some values for the two cells and not others (`drivers/power/supply/max1726x_battery.c`, 3.29.1.0):

| Attribute | Meaning on this tablet |
| --- | --- |
| `voltage_now`, `voltage_avg`, `voltage_ocv` | whole pack (cell voltage x 2), about 6 to 8.8 V |
| `current_now`, `current_avg` | pack current in µA, negative while discharging, 0.78 mA resolution |
| `power_now`, `power_avg` | pack power in µW |
| `charge_full`, `charge_now` | 1S-equivalent µAh (pack value x 2): divide by 2 for pack mAh, or multiply by the cell voltage (pack voltage / 2) for energy |
| `time_to_empty_avg` | the gauge's own estimate, seconds |

UPower in full mode (VERIFIED 2026-12-25, upower 1.91.6, `upower -d`): the battery's percentage equals `capacity`; energy-full reads 34.11 Wh, the 1S-equivalent `charge_full` (5.685 Ah) times `voltage_min_design` 6 V, so Omarchy's battery panel showed "Battery size 34Wh" for the 21.6 Wh pack and a time left 1.6 times too long (upstream's script divides UPower's energy by the pack power from `power_now`); UPower's own energy-rate is the pack current times that 6 V, and its time to empty twice the real one. Nothing in user space changes the voltage UPower uses: UPower 1.91.6 takes it from sysfs only (`voltage_max_design`, else `voltage_min_design`, else `voltage_now`; `src/linux/up-device-supply-battery.c`), UPower.conf has no such key, udev and hwdb properties are read only for charge limits, and the driver's `voltage_min_design` (VEmpty times the cell count) is read-only (`max1726x_prop_writeable` allows only the capacity alert limits) (VERIFIED from the UPower 1.91.6 and reMarkable 3.29.1.0 kernel sources, 2026-12-25). omarkable therefore corrects the numbers where the panel reads them: upstream's `omarchy-battery-status` runs with a `upower` that multiplies the energies by 3.8 V (nominal cell voltage) over the design voltage UPower used, the rate by the pack voltage over it and the times by 3.8 V over the pack voltage (learned 5.685 Ah x 3.8 V = 21.6 Wh; `apps/barpanels/bin/upower`); `max77963-bat` appears as a second battery with 0 Wh (no weight in the display device, which read 100 % beside its 0 %); `nfc-marker-battery` (the Marker in its holder, type Wireless) is listed as line power and never counted, and with the Marker in the holder at 100 % it reports `present` 1, `online` 1, `status` Unknown.

### 8.2 Measured drain

Measured with the fuel gauge and the charger's input monitor (`tools/hw-probe/power-sample.sh` and a once-a-second read-only log, 180 s), in omarkable's **full mode** on 2026-12-25 at 01:35 UTC: an idle desktop with sway, the panel bridge and the bar (the full-GUI work was running on the tablet), front light at 20 of 2047, keyboard backlight 2 of 255, Wi-Fi associated, the Marker in its holder and charging (`nfc-marker-battery` 99 %, "Charging"), CPU 2.4 % busy, 1.8 GHz only 2 % of the time.

The tablet was on its USB cable the whole time, because that cable is the only link to it. The battery read "Full" (100 %) and the charger was topping it off, so the battery current (+72 mA average, swinging between -50 and +185 mA) is not the system's draw. The system's draw is the USB input power minus what flows into the battery, after the charger's conversion loss (assumed 85 to 93 %, the usual range for this class of charger; not measured).

| State (full mode) | USB input | Into the battery | System draw (ESTIMATE) | Hours on a full 21.6 Wh battery (ESTIMATE) |
| --- | --- | --- | --- | --- |
| idle, seconds without panel frames (162 of 179 s) | 2.73 W (5.10 V, 535 mA) | +0.64 W | 1.7 to 1.9 W | 11.4 to 12.8 h |
| while the panel updates (17 of 179 s, 936 display frames in 6 bursts) | 3.45 W | +0.65 W | 2.3 to 2.6 W | 8.4 to 9.5 h |
| whole window average | 2.80 W | +0.64 W | 1.7 to 2.0 W | 11.0 to 12.4 h |

How to read this:

- The idle figure is an upper bound for a real day on battery: it includes the NFC charger topping up the Marker and the powered USB link, both absent when the tablet is unplugged and the pen is full. It also includes the DDR held at 3000 MT/s by the USB cable itself: with the cable in, the USB controller holds the bus at its high set point, so these figures are 0.4 to 0.7 W above an idle tablet on battery, whose bus sits at 100 MT/s whenever the panel is still (section 8.3, measured 2026-12-25 with the USB data role switched off).
- A panel update costs about 0.6 to 0.7 W on top while it runs (0.44 to 1.12 s per update), so a calm refresh level saves a little; sleep saves far more.
- The stock UI idle state could not be measured: the stock OS put the tablet to sleep on its own while it was on the cable (18:56 local time), and the tablet then switched to full mode for another test.
- The gauge's own `time_to_empty_avg` read 102 h; it averages over the battery's history including sleep and is not a figure for an awake tablet.

Per power profile (2026-12-25, 02:13 to 02:26 local time, full mode on omarkable's kernel build 2, the omk1 code then copied in by hand, `omarkable-display profile NAME`, 45 s to settle, then `power-sample.sh 120`): the same idle desktop with the bar, the front light at 818 of 2047 (40 %), Wi-Fi associated, the Marker in its holder and charging, the sampler itself the main CPU user. The battery read full and its current stayed within -6 to +9 mA, so the USB input is the system's draw plus the charger's loss:

| Profile (in measuring order) | CPU | Wi-Fi power save | Refresh level | USB input | Display frames in 120 s | CPU busy | System draw (ESTIMATE, 85 to 93 % charger efficiency) | Hours on 21.6 Wh (ESTIMATE) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| balanced | `schedutil` 600 to 1800 MHz | on | balanced | 2.29 W (447 mA) | 972 | 10.8 % | 1.95 to 2.13 W | 10.1 to 11.1 h |
| saver | `schedutil` 600 to 1200 MHz | on | calm | 2.10 W (407 mA) | 540 | 9.7 % | 1.78 to 1.95 W | 11.1 to 12.1 h |
| performance | `schedutil` 1200 to 1800 MHz | off | crisp | 2.46 W (479 mA) | 767 | 3.7 % | 2.09 to 2.29 W | 9.4 to 10.3 h |
| balanced, again | as above | on | balanced | 2.34 W (457 mA) | 2025 | 5.7 % | 1.99 to 2.18 W | 9.9 to 10.9 h |

How to read it: saver drew about 0.2 W (8 to 10 %) less than balanced and performance about 0.15 W (7 %) more; the two balanced runs differ by 0.05 W, which is the noise of this method (the panel's own activity in the window varied from 540 to 2,025 frames: the minute clock and the bar's redraws after each profile switch). Raw output: in the private project's research folder (`p2-power.txt`). These figures are higher than the 1.7 to 1.9 W of the first measurement above mainly because the front light was at 40 % instead of 1 %. The memory bus stayed at 3000 MT/s in every profile because the USB cable held it there (section 8.3, which also has the same profiles with the bus free to scale).

Suspend to RAM in full mode (2026-12-25, `omarkable-display sleep 60`, woken by the RTC alarm): `mem_sleep` `deep`; the suspend works once the e-paper power IC has switched off. reMarkable's display engine sets the G2194's power-down delay to 30 s (`vpdd_length` 30000; the panel log says "pmic: setting PDD duration to 30000ms"), and the G2194 driver refuses to suspend while that timer runs ("Can't suspend, vpdd timer running", -EAGAIN, two failed attempts in the first test); `vpdd_timeout_ms` reads the time left. So omarkable's suspend helper holds the panel, waits for it (34 s measured) and retries. Result: 64 s asleep, woken by IRQ 21 ("rtc alarm"), the panel bridge kept running through the suspend (a full refresh after the wake drove 351 LCDIF frames), the USB network came back and SSH answered, Wi-Fi stayed associated, `suspend_stats/success` 1. The Type Folio's input device is removed and added again during the resume. Wake sources with `power/wakeup` enabled: the power key (`snvs-powerkey`), the Hall sensors (`gpio-hall-sensors`: folio cover and pen holder) and the RTC; a wake by the power key or by opening the cover is not yet tested by a person. The draw while asleep was not measured (the USB link drops while the tablet sleeps). Later suspends on omarkable's kernels behaved the same (section 8.6).

A battery-only measurement, still to do: unplug, let `sh tools/hw-probe/power-sample.sh 600 idle > /tmp/drain.txt` run on the tablet, plug back in and read the file; repeat with typing and with the front light at a known level.

### 8.3 The knobs a power profile can turn

| Knob | Where | Effect | Status |
| --- | --- | --- | --- |
| Sleep (suspend to RAM) when idle or when the folio closes | `/sys/power/state` with `mem_sleep` `deep`; wake on the power key, the folio Hall sensor, the pen holder, the accelerometer, Bluetooth, Wi-Fi (all `wakeup-source` in the DT) | the largest lever by far: a sleeping tablet draws a small fraction of an idle awake one (reMarkable quotes 90 days of standby: SOURCE CLAIM). The panel bridge keeps running through a suspend (it only must not draw: the e-paper power IC blocks the suspend for 30 s after each update, section 8.2) | VERIFIED: built as omarkable's auto-sleep (docs/rootfs.md), a 64 s suspend woken by the RTC alarm in full mode, 2026-12-25 |
| CPU top frequency | `scaling_max_freq`: 600, 1200 or 1800 MHz | energy per CPU cycle scales with voltage squared: relative to 1800 MHz at 1.00 V, 1200 MHz at 0.85 V costs 0.72 and 600 MHz at 0.70 V costs 0.49 (dynamic power, leakage aside) | VERIFIED (operating points); savings ESTIMATE |
| CPU governor | `scaling_governor`: `schedutil` (stock), `conservative`, `powersave`, `performance` | `schedutil` already races to idle; `performance` holds 1.0 V on the cores even when idle | VERIFIED (available governors) |
| Memory clock | `busfreq`: High (3000 MT/s, DRAM rail 0.95 V) and Low (100 MT/s, 0.80 V); `/sys/devices/platform/busfreq`: `enable`, `time_in_mode`, and with omarkable's kernel `v6.12.49-omk2` `holders` and `input_boosts` (no devfreq device) | the bus is Low one second after the last high request is released. Holders in reMarkable's kernel (`grep request_bus_freq`, read on the tablet with `holders`): the USB controller for as long as a cable to a computer or a charger is in (the only holder while idle), LCDIF and the DSI bridge while the panel updates, the eMMC host while it works (50 ms autosuspend), and for a moment the CAAM RNG, OP-TEE calls, OCOTP reads, the touch controller on pen contact and the e-paper PMIC; the Wi-Fi SDIO host is exempt (`fsl,no-bus-freq`), and the UART takes its request only for the instant of a failed DMA setup (no DMA engine is configured). Measured (2026-12-25, below): Low saves about 0.47 W at the charger input on an idle desktop, but memory is about 17 times slower there (an 8 MiB memset loop: 300 MB/s against 5.5 GB/s) and the switch from Low to High takes 15 to 21 ms with every core held while the DDR controller changes frequency, so `v6.12.49-omk2` raises the bus for about a second on every key, tap, pen or pointer event (`busfreq_imx8mq.input_boost`, counted in `input_boosts`; the Hall sensors report switches only and are not hooked); `ci_hdrc_imx.busfreq_high=N` lets the bus scale with the cable in too (it takes effect at the controller's next exit from low-power mode; SSH over USB still worked, `scp` 7.1 to 18.9 MB/s against 19.4 MB/s) | VERIFIED (sysfs, DRAM rail, driver source, power and latency measurements in full mode; omarkable-kernel `docs/testing.md` section 6) |
| Panel refreshes | the bridge's `--idle-ms`, `--max-age-ms`, `--full-after`, `--clean-after` (section 8.5) | every refresh powers the e-paper PMIC (up to 38 V rails), the FPGA bridge and the display controller for 0.44 to 2.07 s (section 4.10) | VERIFIED (timings, `docs/bridge.md`); while the panel updates the USB input rose by about 0.7 W (section 8.2) |
| Front light | `/sys/class/backlight/rm_frontlight`, 0 to 2047 | two LED strings at up to 12 mA each through a boost converter: likely the biggest single consumer when on | VERIFIED (driver config); draw not measured (the survey never changes the light) |
| Keyboard backlight | `rm_keyboard_backlight`, 0 to 255 | small | VERIFIED |
| Wi-Fi | NetworkManager (light mode), iwd (full mode); power save on by default (`ps_mode = <1>` in the DT, `iw dev wlan0 get power_save` reads on), switched with `iw` | off when not needed; background traffic (LocalSend announcements, weather, mail checks) wakes the radio and the CPU | VERIFIED (DT, `iw`, 2026-12-25); draw not measured separately |
| Bluetooth | `rfkill`, `btmgmt power off` | off when nothing is paired | VERIFIED (rfkill entries) |
| Background timers | the bar's weather, LocalSend, a per-second clock | each wake-up costs CPU time and, for a visible change, a panel update; keep the clock at minute resolution (`docs/bridge.md`) | design |
| zram | stock zram (zstd), 958 MiB | compression costs CPU only when memory is short; leave on | VERIFIED |

Memory bus measurements (2026-12-25, full mode, the idle desktop as in section 8.2: front light 818 of 2047, Wi-Fi associated, the Marker in its holder; omarkable `tools/bench/busfreq/`, `power-sample.sh 120` per profile after 30 s to settle; battery current within 3 mA of zero in every window). "USB data off" is the USB data role switched off with the cable still in, which is what the bus sees on battery; "busfreq_high=N" keeps the link up and lets the bus scale (`v6.12.49-omk2`). Low is the share of each window the bus spent at 100 MT/s; the rest is the panel's own updates (the minute clock, the bar after each profile switch).

| Session | USB | Bus | balanced | saver | performance |
| --- | --- | --- | --- | --- | --- |
| kernel omk1, 06:27 to 06:44 | data off | Low 86 to 93 % | 1438 mW | 1179 mW | 1791 mW |
| kernel omk1 | link up | High 100 % | 2038 mW | 1870 mW | 2193 mW |
| kernel omk2, 07:32 to 07:58 | data off | Low 83 to 92 % | 1220 mW | 985 mW | 1216 mW |
| kernel omk2 | link up, `busfreq_high=Y` (stock) | High 100 % | 1582 mW | 1483 mW | 1876 mW |
| kernel omk2 | link up, `busfreq_high=N` | Low 87 to 92 % | 1048 mW | 974 mW | 1542 mW |

The bus alone, the rest held equal (kernel omk2, 07:59 to 08:10, USB data off, balanced, the Marker full, the same 356 or 357 panel frames in every window): bus forced High (`busfreq/enable` 0) 1521 and 1466 mW, bus scaling 1033 and 1035 mW (Low 89 and 86 %): 460 mW, 31 %. The same test on omk1 at 06:03 (60 s windows, no panel update): 2058 against 1592 mW, 466 mW.

How to read it: compare rows of one session only. The same state (link up, bus High) drew 0.3 to 0.46 W more in the omk1 session than in the omk2 session an hour later, with the same kernel code on that path: something outside the bus changed in between, most likely the Marker's NFC charger (`nfc-marker-battery` read Full during the omk2 session; its state in the omk1 session was not recorded). Within a session the bus at its low set point saves 0.33 to 0.53 W at the charger input (omk2, link up both ways: 534, 509 and 334 mW, 34, 34 and 18 %); performance saves least because its CPU floor of 1200 MHz keeps more work running. For a tablet on battery this saving is already there with either kernel (its bus scales at idle; the omk1 and omk2 "data off" rows show the same Low shares), so the hour estimates of section 8.2, all taken over the cable, are low: with the Marker full and the bus scaling the idle input was 1.0 to 1.5 W, about 0.85 to 1.4 W of system draw, 15 to 25 h on 21.6 Wh (ESTIMATE, the same charger-efficiency range as above; a battery-only run is still to do). What omk2 changes for the user is speed, not idle power: a key typed after a pause at the low set point reached the screen in a median 318 ms on omk1 and 75.5 ms on omk2 (26 ms with the bus High).

### 8.4 Profiles

Balanced is the default. Built 2026-12-25 (`omarkable-display profile`, Settings > Display & power > Power profile); the table is what each profile sets, the measured draw per profile is in section 8.2. The battery-life row is an ESTIMATE and must be confirmed with a battery-only test.

| Setting | Saver | Balanced (default) | Performance |
| --- | --- | --- | --- |
| CPU | `schedutil`, 600 to 1200 MHz | `schedutil`, 600 to 1800 MHz (stock) | `schedutil`, 1200 to 1800 MHz (a higher floor for a faster ramp) |
| Idle sleep | the auto-sleep setting (Off, 5, 10, 30, 60 min; default 10), folio closed = sleep at once, in every profile: the operator made auto-sleep its own setting | same | same |
| Refresh level | calm | balanced | crisp |
| Front light | off unless the user turns it on | as the user sets it | as the user sets it |
| Wi-Fi | 802.11 power save on (`iw`) | power save on (stock default) | power save off |
| Bluetooth | rfkill soft block | blocked while nothing is connected | on |
| Background timers | the bar's status items polled five times less often (Wi-Fi, front light every 5 min, battery every 10 min, LocalSend every 5 min), weather hourly | status items at their normal intervals, weather every 30 min | as balanced, weather every 15 min |
| GPU (full mode only; Settings > Graphics acceleration) | off | off unless the user turns it on | off unless the user turns it on: measured slower for the panel (section 2.3) |
| Measured idle draw, front light 40 % (section 8.2) | 1.78 to 1.95 W | 1.95 to 2.18 W | 2.09 to 2.29 W |
| Expected awake battery life (ESTIMATE) | 11 to 12 h | 10 to 11 h | 9.4 to 10.3 h; with auto-sleep, days rather than hours in every profile |

How it is applied: `omarkable-settings-root profile NAME` (root, through the session's sudo rule) writes the cpufreq governor and limits, sets Wi-Fi power save with `iw` and the Bluetooth rfkill; `omarkable-display` sets the profile's refresh level through the bridge's control FIFO (no bridge restart), restarts the bar with the profile's timers and saves the choice in `state/session.conf`; the next session applies it again at start.

### 8.5 Refresh levels (the "jitter")

The operator saw the screen redraw itself ("jitter") too often. That was the bridge's cleanup pass before version 0.4.0: every region that changed got a quality redraw (0.63 s, visibly flashing that region) 1 s after its last change, or 4 s after its first change while it kept changing, plus a full-screen flash after 300 partial updates once the screen had been quiet for 2 s, so the bar's clock alone brought a full-panel flash every few hours. Since bridge 0.4.0 (2026-12-25, `docs/bridge.md`) a due region gets its quality pass only for a large change (1/32 of the screen or more), for color in a color zone, or once its 64 x 64 px tile has collected `clean-after` fast updates (default 3); the ghost load toward the full refresh weighs each partial update by its size (1/20 of the screen or more counts 1, a clock digit about 0.001); a release of the panel hold that changed nothing gives no full refresh; and nothing is cleaned while a finger or the pen is down. With the same desktop the idle quality passes fell from 17 to 3 per 10 minutes. VERIFIED (bridge host tests that fail on the old rules; on the panel, full mode, 2026-12-25).

| Level | `--idle-ms` | `--max-age-ms` | `--full-after` | Feel |
| --- | --- | --- | --- | --- |
| calm (default since 2026-12-28) | 3000 | 20000 | 800 | cleanups only after real pauses; more ghosting left behind while you work; fewest flashes and the lowest panel energy |
| balanced | 1500 | 8000 | 400 | cleans finished lines after a short pause, at most one mid-typing cleanup every 8 s |
| crisp | 700 | 3000 | 200 | always clean, flashes more often (close to today's defaults: 1000, 4000, 300) |

The manual full refresh (`echo full > $XDG_RUNTIME_DIR/omarkable-panel.ctl`) stays available at every level. Built 2026-12-25: Settings > Display & power > Refresh and the bar's speedometer glyph switch the level live through the bridge's control FIFO (`idle-ms`, `max-age-ms`, `full-after`), and the power profiles set calm, balanced and crisp. Verified on the panel: the bridge's status file showed each level's three numbers right after a pen tap on the level in Settings and after each bar tap, with no restart; a level change itself costs one small redraw of the bar glyph (about 200 to 290 LCDIF frames). How each level feels to the eye is for a person at the panel to judge.

### 8.6 Suspend and wake

| Item | Fact | Status |
| --- | --- | --- |
| States | `/sys/power/state` offers suspend to RAM, `mem_sleep` is `deep`; the stock kernel also has autosleep with wake locks and hibernation (to the encrypted swap; omarkable's full mode masks hibernation) | VERIFIED (`/sys/power`, stock and full mode) |
| What blocks a suspend | the G2194 e-paper power IC for 30 s after every panel update (section 4.1): a suspend attempted earlier fails with -EAGAIN. Wait until `vpdd_timeout_ms` reads 0 (30.8 to 34 s measured), with the panel held so nothing redraws, then write `mem`. The timer starts again once while the helper waits: about 26 s after the request (11 s after the sleep screen and its clean pass end) reMarkable's engine drives one more update of about 1 s (about 89 LCDIF frames) by itself, with the bridge held (the held bridge sends nothing, but the engine's own event loop still runs), so the last 30 s count from there (a hold with no update before it drew no frame for 75 s). A 0 is not yet the end either: at HZ 250 the kernel fires the 30 s timer up to one timer-wheel step (2.048 s) after its expiry, `vpdd_timeout_ms` reads 0 meanwhile and the driver still refuses (a trace read 0 for 0.44 to 1.69 s while the PMIC's wakeup source `1-0048` was still active; its callback releases that source). The helper's old wait (a 45 s limit, a poll that overshot the run-out by 0.2 s, then blind retries after 3 s + 10 s) wrote while the re-armed timer ran: refused twice, asleep on try 3 about 62 s after the request, and the first sleep after a boot (one more re-arm) used up all 4 tries and failed. Since then `omarkable-settings-root suspend` follows the timer: it writes only when the timer reads 0, polls every 50 ms in its last second, waits the whole timer again after a refusal, gives up only after 180 s or 6 tries, waits after the 0 (at most 2.5 s) until the wakeup source `1-0048` is released, and reports `pmic_waits`, `pmic_rearms` and `pmic_rearm_at` (host tests: `SuspendFollowsThePanelTimer` in `device/tests/test-display.py`). Measured on the tablet, 2026-12-29, request to suspend entry: old helper about 62 s on try 3, the first sleep after a boot failed; following the timer (v1.0.924), a restart and 5 sleeps all went in, 58.5 to 59.1 s (median 58.7 s), each refused once at the 0 and in 1.4 s later; with the wakeup-source wait (v1.0.925), a restart and 3 sleeps, 60.9 s (the first after the boot: the Wi-Fi driver refused once, "HS not actived", in 1.5 s later), 55.0 s and 54.5 s on try 1, no power IC refusal (median 55.0 s). A sleep woken by a Wake on LAN magic packet: 51.5 s, try 1, awake on the packet (`hs_wakeup_reason = MAGIC PATTERN`) with SSH over Wi-Fi within 1 s | VERIFIED (full mode, every kernel tried, 2026-12-25; the re-arm and the times 2026-12-29) |
| Wake locks | a plain write to `/sys/power/state` ignores `/sys/power/wake_lock`; only autosleep and the `wakeup_count` handshake honor it, so a suspend helper must refuse by itself while a foreign lock is listed. A kernel wake lock lives in RAM and is gone after every restart | VERIFIED (kernel behavior, omarkable's helper and test runs, 2026-12-25) |
| Wake sources enabled | the power key (`snvs-powerkey`), the Hall sensors (`gpio-hall-sensors`: folio cover and pen holder) and the RTC (`/sys/class/rtc/rtc0/wakealarm`, `+SECS`) have `power/wakeup` enabled; the DT also marks the accelerometer, Bluetooth and the Wi-Fi card as wake sources; the Wi-Fi card wakes the SoC through the SDIO host's interrupt, armed by the driver at each suspend (section 7, Wake-on-WLAN) | VERIFIED (sysfs, DT, kernel source); every RTC wake tried worked (at least 7); a wake by the power key or the cover with a person at the tablet: UNKNOWN; a wake by Wi-Fi: UNKNOWN until the device test |
| What survives | the display engine (no bridge restart; the first refresh after a wake drove 351 frames once), Wi-Fi association, the USB network once awake (it drops while asleep, so log to a file from a detached script), the GPU in use (one suspend with sway on GLES2); the Type Folio's input device is removed and added again during the resume; the memory bus is held High through suspend and resume by busfreq's own PM notifier | VERIFIED (full mode, 2026-12-25: suspends on omarkable's kernel at its omk1, omk2 and omk3 releases and on the GPU kernel) |
| Odd messages | once during a resume the NFC pen charger refused an I2C message (`ctn730-rm 5-0028: failed sending (-6)`); not repeated | VERIFIED (omk2, 2026-12-25) |
| The stock UI | it deep-sleeps on its own after about 20 minutes untouched in its own UI, even on the USB cable, which drops USB networking and Wi-Fi and looks from a computer like a crash; `journalctl -b` shows `rm.batterymanager ... Entering DeepSleep` and `PM: suspend entry`. Settings > Battery > Standby and Power off control it (written to `[General] IdleSuspendDelay` and `SuspendPowerOffDelay` in `xochitl.conf` only later) | VERIFIED (stock journal, 2026-12-24) |
| Draw while asleep | not measured: the USB link drops while the tablet sleeps, and no battery-only run has been done; reMarkable quotes 90 days of standby (SOURCE CLAIM) | UNKNOWN |

## 9. Prior work, and how their claims held up

These projects published Paper Pro facts before us. We thank them and checked every claim we use against the tablet or a primary source.

| Project | What it is | Credit |
| --- | --- | --- |
| reMarkable's GPL kernel and U-Boot sources, developer documentation | the primary sources for this page | `github.com/reMarkable/linux-imx-rm`, `github.com/reMarkable/uboot-imx-rm`, `developer.remarkable.com` |
| rmpp-display-notes (Maxime Rivest) | reverse-engineering notes on the Paper Pro display engine | engine API and timings used by our panel bridge |
| quill | MIT e-ink takeover library for the Paper Pro | the bridge's engine facts |
| android-on-remarkable-paper-pro (Maxime Rivest) | Android 13 in Waydroid with a custom kernel and the GPU on | first public GPU-on report for the Paper Pro |
| reMarkable-Android (Chalid Raqami) | Android 13 (reDroid) for the Paper Pro and the Move | GPU composition, slot handling |
| chiappa and remarkable-nixos (gitman-101111) | hardware notes and NixOS for the Paper Pro Move (i.MX 93) | shared components and partition layout |
| KOReader | e-reader with Paper Pro support | input ranges, sensor and battery paths, the digitizers' orientation |
| Vellum | package manager for the Paper Pro family | the read-only root and `/etc` overlay facts |
| postmarketOS wiki | has a page for the Paper Pro Move (`remarkable-chiappa`), none for the Paper Pro as of 2026-12-24 | n/a |

| Claim | Where | Verdict |
| --- | --- | --- |
| Paper Pro screen 1620 x 2160, touch range 2064 x 2832, pen range 11180 x 15340, `max1726x_battery`, `rm_frontlight`, an accelerometer ("hasGSensor") | KOReader `frontend/device/remarkable/device.lua` | CONFIRMS KOReader: VERIFIED in the DT (`elants_spi@1` resolutions with swapped axes, `display-info`, `accelerometer@19`), `/sys/bus/iio` (`lis2dw12_accel`) and sysfs |
| Both digitizers report in the panel's portrait orientation, unmirrored | KOReader `frontend/device/remarkable/device.lua` (0970db2) | CONFIRMS: injected taps through the derived calibration matrices landed within 1 pixel in all four orientations (2026-12-25) |
| Engine facts: framebuffer 1620 x 2160, stride 6528, RGB32; screen modes 0 to 4; `swapBuffers` with a content type; full flag 0x01 | quill, rmpp-display-notes (OS 3.27) | CONFIRMS on 3.29.1.0 with one change: `swapBuffers` lost its content-type argument and returns no token (section 4.10) |
| Paper Pro family root filesystems are read-only, and `/etc` uses an overlay that resets on reboot | Vellum documentation | CONFIRMS (`/etc/fstab`, `var-volatile-etc.service`, 3.29.1.0) |
| AppLoad 0.5.3 crash-loops xochitl on 3.29 | rm-appload issue #87 | UNVERIFIED: not tried (a fifth failed xochitl start in ten minutes reboots the tablet, section 4.10) |
| 229 dpi | KOReader, reMarkable's spec page | CONTRADICTS slightly: the DT says `display-dpi = <228>`; reMarkable's 229 is its marketing figure |
| GPU is a Vivante GC600, works through etnaviv after a device-tree patch, OpenGL ES 2.0 | android-on-remarkable-paper-pro | CONFIRMS: on our kernel with the gpu device trees etnaviv reports `GC600, revision 4653` and Mesa gives OpenGL ES 2.0 (2026-12-25) |
| GPU-backed Android composition on the Paper Pro | reMarkable-Android | UNVERIFIED: we did not run Android; etnaviv itself works (row above) |
| The Marker uses USI 2.0 | reMarkable-Android | UNVERIFIED: the DT and driver show an Elan SPI digitizer with pressure and tilt; the pen protocol is not visible from Linux |
| Developer Mode boots `/boot/fitImage` with a plain hash check; after 3 failed boots the bootloader switches slots | android-on-remarkable-paper-pro | CONFIRMS: reMarkable's SPL raises a 2-bit per-slot error counter before every start and switches slots at 3 (`board/reMarkable/ferrari/spl.c`, `abpart_check`), and U-Boot hash-checks the FIT in Developer Mode, as read in `docs/full-mode.md`; the counters are visible in `/sys/devices/platform/lpgpr/` |
| IW611 combo is "Wi-Fi 6 / BT / NFC" | chiappa (for the Move) | CONTRADICTS for the Paper Pro: NFC is a separate NXP CTN730 on I2C (`ctn730@28`); the IW611 has no NFC (NXP IW611 data sheet) |
| eMMC Kingston EMMC64G-TY29 | chiappa (for the Move) | CONFIRMS the family: our eMMC reports Kingston (0x70) `TY2964` |
| Swap encrypted with a key from the `lpgpr` boot key | chiappa (for the Move) | CONFIRMS on the Paper Pro: `logon:lpgpr:bootkey` in the swap's dm-crypt table (`/proc/cmdline`) |
| Developer Mode is a one-way AHAB lifecycle fuse; a recovery flash does not re-lock | chiappa (for the Move, i.MX 93) | does not carry over: the Paper Pro uses HAB, Developer Mode is an SNVS register bit (`secboot`) plus a permanent "ever unlocked" fuse (`lock_dirty`), and reMarkable says the recovery tool turns Developer Mode off (developer.remarkable.com) |
| Same partition layout (100 MB data, two 4 GB roots, 1.6 GB swap, home) | chiappa, remarkable-nixos | CONFIRMS (`/proc/partitions`, `docs/full-mode.md`; section 4.9) |
| Quad Cortex-A53 at 1.8 GHz, 2 GB LPDDR4, 64 GB storage | reMarkable spec page, Notebookcheck review | CONFIRMS (cpufreq, DT memory node, eMMC size) |
| 5,030 mAh battery at 4 V | reMarkable spec page | consistent: a 2S pack that the gauge is configured for at 2,615 mAh, which the driver reports as 5,230 mAh 1S-equivalent; reMarkable's figure is presumably a rated minimum (UNVERIFIED) |
| "There is a GPU in the SoC, but it is not used" | NamuWiki | CONFIRMS (DT) |

## 10. Sources

- reMarkable kernel source for 3.29.1.0: `github.com/reMarkable/linux-imx-rm`, branch `rmpp_6.12.49_v3.29.x`, tarball `linux-imx-rel-6.0-y-3.29.1.0-eadc2c7b4701.tar.gz` (sha256 `0195788788e506fa2b2e7cf32112f6eee14930a8ad4d58be2b9960582c7d62bc`): `arch/arm64/boot/dts/freescale/ferrari.dtsi`, `imx8mm.dtsi`, `arch/arm64/configs/ferrari_defconfig`, the drivers named above.
- reMarkable U-Boot source for 3.29.1.0: `github.com/reMarkable/uboot-imx-rm` (`uboot-imx-rel-6.0-y-3.29.1.0-caca3f2591c5`): `board/reMarkable/ferrari/spl.c`, `board/reMarkable/ferrari/ferrari.c`, `board/reMarkable/common/imx8m/lpgpr.h`, `board/reMarkable/common/imx8m/lpddr4_timing.c`, `arch/arm/mach-imx/imx8m/soc.c`.
- reMarkable's own scripts and units on the tablet (3.29.1.0, read-only): `rootdev`, `rm-sanity.sh`, `rm-apply-ota.sh`, `rm-emergency.sh`, `rm-reset-boot-count.sh`, `homecryptor`, `homekey`, `keystore`, `data.mount`, `tee-supplicant.service`, `keystore.service`, `homecryptor.service`, `xochitl.service`, `/etc/fstab`, `/etc/modprobe.d`.
- reMarkable's display engine `libqsgepaper.so` on the tablet (3.29.1.0), read by disassembly and from the running process's memory; never copied into this repository.
- omarkable-kernel (`github.com/peconi/omarkable-kernel`): `config/omarkable.config`, `patches/0003` to `0006`, `docs/testing.md` (fuse read, GPU, memory bus, USB results of 2026-12-25).
- OP-TEE `ta/pkcs11/src/pkcs11_token.c` (`PKCS11_TOKEN_USER_PIN_COUNT_MAX`).
- NXP, i.MX 8M Mini Applications Processor Datasheet for Consumer Products, IMX8MMCEC Rev. 2, 11/2022.
- reMarkable developer documentation: Developer Mode (`developer.remarkable.com/documentation/developer-mode`), recovery mode.
- NXP IW611 product page and data sheet (Wi-Fi 6, Bluetooth 5.4): `nxp.com/products/IW611`.
- NXP i.MX Linux User's Guide, dm-crypt with CAAM's tagged key: `docs.nxp.com/bundle/UG10163`.
- etnaviv GPU identification on i.MX 8M Mini (GC600 rev 4653, GC520 rev 5341): `lists.freedesktop.org/archives/etnaviv/2024-May/004757.html`.
- OP-TEE "invoke tests" pseudo-TA UUID: LKML, Jens Wiklander, 2021-10-11, `lkml.iu.edu/hypermail/linux/kernel/2110.1/02489.html`.
- Other projects: section 9.

## 11. Readings behind this page

All reads were read-only unless a row says what was written: `/proc`, `/sys`, `/dev` listings, the device tree, the kernel log, `strings` and disassembly of stock binaries, the running bridge's memory.

| When (UTC) | OS and kernel on the tablet | What was read |
| --- | --- | --- |
| 2026-12-24 23:50 | stock 3.29.1.0, stock UI running | device-tree status of every node, bound drivers, I2C/SPI/SDIO devices, `/sys/class`, `/dev`, `/proc/crypto`, hwrng, keyrings, modules, cpufreq, cpuidle, busfreq, `/sys/power` (the tablet then went to sleep on its own) |
| 2026-12-24, evening | stock 3.29.1.0 | `cryptsetup benchmark`, argon2id unlock costs and fio on a root slot and the encrypted home (`docs/encryption.md`); Bluetooth bring-up with `modprobe btnxpuart` (`docs/bluetooth.md`); the PKCS#11 slot list (no login) |
| 2026-12-25 01:15 | stock 3.29.1.0 | IIO devices and accelerometer attributes, input devices, sensor DT nodes, `xochitl`'s open files and strings |
| 2026-12-25 01:19 to 01:24 | full mode (`root_b`), stock kernel | first start: `/proc/cmdline`, EXT_CSD `PARTITION_CONFIG`, `lpgpr` attributes, `systemd-analyze`, input devices, panel frames |
| 2026-12-25 01:32 to 01:40 | full mode, stock kernel, idle desktop | `tools/hw-probe/probe.sh` in full: eMMC identity and wear, fuses through `lpgpr`, typec and gadget state, power supplies, thermal zones, hwmon, kernel log (speed grade, CAAM era, OP-TEE revision, charger and USB-C chip ids, Elan firmware); the power windows in section 8.2 |
| 2026-12-25, about 06:00 to 07:50 | full mode, omarkable's kernel build 2 (the omk1 code, copied in by hand) | power per profile; the first deep suspend with the G2194 timer; four orientations forced in software with injected taps |
| 2026-12-25 04:29 to 05:17 | full mode, omarkable's kernel builds 1 and 2 | the variant fuse (`TESTER4`) through the read-only nvmem device; drivers, input firmware, module loads; the stock-modules set on the stock kernel |
| 2026-12-25 09:21 to 10:15 | full mode, `omarkable-gpu` | etnaviv and Mesa identification, GLES2 against pixman, one suspend with the GPU in use |
| 2026-12-25 11:00 to 13:15 | full mode, omk1 then omk2 | busfreq holders, `time_in_mode`, the DRAM rail with the USB data role off and on, latency and power per profile, four suspends |
| 2026-12-25, daytime | full mode on omarkable's kernel, and the stock side | the home unlock probe (p1 imaged first, read-only mapping, then in use), the round trip to the stock side (`systemd-fsck`, token flags, OP-TEE builds); the engine's color path by disassembly and its panel-state image from the bridge's memory, a test card seen by the operator (17:12) |
| 2026-12-25 16:02 to 16:10 | full mode, omk3 | `modules.builtin`, the new modules loaded and unloaded, the USB drive gadget with a Mac (writes: a test image in `/tmp`), one suspend |
| 2026-12-25 17:54 to 18:05 | stock 3.29.1.0 | the stock root's fstab, `/etc` and `/var/lib` overlays, superblock mount count, the launcher unit's start at boot (writes: the launcher's one unit file and link on `root_a`, by the operator's decision) |
| 2026-12-25 18:12 onward | full mode, omk3 | `systemd-analyze` and the restart and launch timings of section 5.4, memory at the idle desktop |
| 2026-12-25 19:45 | stock 3.29.1.0, 2 minutes after a start | `iw phy`, `iw dev wlan0 get power_save`, the two Marker power supplies |

Not read anywhere: Bluetooth HCI and LMP versions, the draw while asleep or on battery alone, anything needing a write (fuses, `/dev/mem`).

## 12. Still unknown

Each of these would make a useful contribution; the section that discusses it says how to settle it.

- Battery-only drain, awake and asleep: every figure so far was taken on the USB cable (sections 8.2, 8.6).
- A wake from sleep by the power key or by opening the folio, with a person at the tablet (section 8.6).
- Host mode with a real device: a thumb drive, a YubiKey, a USB Ethernet adapter, and the current on VBUS (section 6.3).
- Bluetooth HCI and LMP versions, ISO channels for LE Audio, and Bluetooth's power cost (section 7).
- Which key CAAM seals with (the chip's master key or the test key): a blob made on one tablet must fail to load on another (section 5.1).
- Whether OP-TEE anchors `/data/tee` in RPMB, so whether restoring an old `/data` resets the 7-try counter, and whether a reMarkable update re-initializes the tokens or breaks the home unlock from slot b (sections 5.2, 5.6).
- The Marker's report rate, its protocol, its battery reading through `elants-marker-battery` once connected, and the Elan controller's exact part number (section 4.11).
- The HWMON microcontroller's part, the LPDDR4 maker and bus width, where the console UART and the second USB controller are wired (sections 2.2, 4.3, 4.5, 6.1).
- A physical detach of the Type Folio watched live, and the three orientations other than the folio's landscape by turning the tablet (sections 4.8, 4.11).
- Mode 3 (UI) with color content looked at on the glass (section 4.10).
- The front light's and Wi-Fi's own draw (section 8.3).
- Whether reMarkable's updater ever writes the running slot rather than the spare one (`docs/stock-launcher.md` section 5).
- The cause of the tablet dropping off USB and Wi-Fi during the loop-device benchmark of 2026-12-24 (`docs/encryption.md` section 5.1).

## 13. Measured speed (benchmarks, 2026-12-25)

All VERIFIED in full mode on the USB cable (which holds the memory bus at High), medians of 3 runs; the full set with methods is in [benchmarks.md](benchmarks.md) and `benchmarks.json`.

- Raw eMMC sequential read 244 to 275 MB/s (`dd bs=1M iflag=direct`, read-only).
- Home on the reMarkable data partition (ext4 on dm-crypt): `fio` 301 MB/s read, 190 MB/s write (1 MiB, QD8); 4K random 9586 read / 4018 write IOPS at QD32, 3187 read IOPS at QD1 (0.26 ms p50).
- Wi-Fi link: 5180 MHz, 80 MHz wide, HE-MCS 10 to 11, tx 540 to 600 Mbit/s at -55 to -59 dBm, power save off (`iw dev wlan0 link`); iperf3 to a wired peer 300 Mbit/s down, 177 Mbit/s up.
- Firmware and kernel load about 4.2 s, constant across 6 restarts (restart command to kernel clock 0, minus the shutdown).
- `omarkable-storage` (opening the home through OP-TEE) takes 5.3 s on the boot critical chain (`systemd-analyze`, 6 boots).
- Engine waveform times (`sync()` and LCDIF frames): mode 0 0.36 s / 32, mode 1 0.46 / 40, mode 2 0.50 / 44, mode 3 0.62 / 54, mode 4 1.07 / 93, full 1.10 / 252.
- MemTotal 1962 MB; zram swap 981 MB; 1288 MB free at the idle desktop, 918 MB with Brave open.

## 14. Encryption-related facts (2026-12-25, docs/encryption-system.md)

- CAAM's AES on this chip is the low-power block; the driver skips XTS for it, so all disk encryption runs on the CPU (xts-aes-ce, 426 to 455 MiB/s). Evidence: drivers/crypto/caam/caamalg.c:3920 (aes_vid == CHA_VER_VID_AES_LP) and no xts(aes) from the CAAM in /proc/crypto. VERIFIED.
- The swap key logon:lpgpr:bootkey is SHA-256 of a 64-bit boot id (new at every normal boot, kept across hibernation) plus root_part, so it changes per boot. Evidence: drivers/platform/remarkable/lpgpr.c lines 860-910. SOURCE CLAIM.
- reMarkable's kernel config (ferrari_defconfig, the same in omk3) has BLK_DEV_INITRD off, so the stock kernel cannot start an initramfs; it has TRUSTED_KEYS_CAAM=y, TRUSTED_KEYS_TEE=y, ENCRYPTED_KEYS=y, DM_CRYPT=y, DM_INIT=y, CAAM_BLOB_GEN/TK_API/SM/KEYBLOB_API_DESC=y, HW_RANDOM_OPTEE=m. Evidence: config-6.12.49-omarkable-3.29.1.0. VERIFIED.
- U-Boot loads /boot/fitImage with 'load mmc' at 0x50000000 and moves the kernel to 0x40600000; retail devices force autoboot and accept only a short list of recovery commands; a missing dm-verity image is fatal only on locked tablets. Evidence: U-Boot 3.29.1.0 include/configs/ferrari.h lines 33-110, board/reMarkable/ferrari/ferrari.c lines 318-363, board/reMarkable/common/verity.c lines 44-48. SOURCE CLAIM.

## 15. Panel engine timing (2026-12-25, glass2 lane, LCDIF counts)

- VERIFIED: the engine starts no update while a mode-4 color waveform runs: a fast update issued 150 or 400 ms into it ends at the same time (2.57 s against 2.14 s for the pass alone). Two fast updates 150 ms apart run side by side (1.73 to 1.78 s against 1.56 s). Seen once: a mode-3 gray pass also held back a fast update (+0.35 s). Bridge 0.4.1 therefore shrinks every damage rectangle to the pixels that really changed, so a clock tick never redraws colored items.
- VERIFIED: LCDIF keeps driving about 1 s past the sync() wait. One terminal character gives 124 to 128 frames over 1.5 s; a bar-strip color pass gives 177 frames over 2.07 s, the same as the full-screen test card, so burst length depends on the mode, not the area. During drive the LCDIF rate is 8 to 9 frames per 100 ms (about 85 Hz); no frames at idle.
- VERIFIED: pen-mode updates of overlapping ink queue: a 4 s zigzag (414 pen swaps) kept the panel driving 8.5 s after the lift; a single 0.7 s stroke 3.1 s (the 1 s pen hold, then the color pass).
- VERIFIED: KOReader page turn: first LCDIF frame 0.42 to 0.46 s after the finger lift.
- VERIFIED 2026-12-27 (full mode, v1.0.598, bridge 0.4.2, Color bar + wallpaper with a photo wallpaper; `bridge/device/color-typing.py`, keys written into the Type Folio's evdev node, LCDIF interrupts polled every 2 ms): a key typed into a foot window floating over the color wallpaper reached the first LCDIF frame 62 to 100 ms after the key (p50 66 ms) and cost 124 to 128 frames, with no color pass in 8 keys (the session already left windows out of the wallpaper zone); every third key in one spot added the gray cleanup (262 to 264 frames). With eight more small floating windows: p50 68 ms, 128 frames, no color pass. Color off: 128 frames, no color pass (first frame p50 133 ms while the theme's switch to paper was still running).
- VERIFIED 2026-12-27 (same tablet and bridge): closing that window over the photo cost two color passes (the zone change's redraw at once, then the closed window's own damage again at its idle pass), 312 to 379 LCDIF frames in the 6 s after the close (p50 320, 3 closes). Bridge 0.5.0 marks the uncovered area for one pass merged with that damage instead (src/colorzone.c, `covers`).
- VERIFIED 2026-12-27 (same tablet, bridge 0.5.0 installed through the update path's bridge install and a session restart, his settings migrated to Status bar, Wallpaper and Apps): typing as above p50 66 ms to the first frame (64 to 67), 128 frames per key, no color pass in 8 keys (the terminal is a cover now); closing the window over the photo took one color pass instead of two, but 347 to 449 LCDIF frames (p50 396, 3 closes): the single pass now runs at the idle time after the fast update instead of overlapping it, so the panel drives longer although it colors once. Nothing ticked but Apps: no color pass while typing.
- UNKNOWN: the engine's panel-state image was not found in the bridge's memory on v1.0.354 (worker threads hold 3264-byte two-row line buffers); color on the glass rests on a person's look there.
