# USB: what the cable offers a computer, and what the tablet can drive

The Paper Pro has one USB-C port (a FUSB303B Type-C controller in front of the SoC's first ChipIdea USB 2.0 controller; [hardware.md](hardware.md) section 6). The Type Folio's pogo pins are not USB: they reach reMarkable's HWMON microcontroller over a UART, so host mode is the USB-C port only.

This doc covers the device side (Settings > USB: Network, Drive, reMarkable files), why there is no MTP mode, and the host side (YubiKey, USB drive, USB Ethernet) with the kernel lines it needs. Claims are labeled VERIFIED (read or run on the tablet or in source), DESIGN or UNKNOWN.

## 1. Device modes: Settings > USB (full mode)

| Mode | What the computer sees | On the tablet | Status |
| --- | --- | --- | --- |
| Network (default) | a USB network card (RNDIS for Windows, ECM for macOS and Linux) with the tablet at `10.11.99.1`: SSH, LocalSend, the installer | full mode's `omarkable-usb-gadget.service`, unchanged | VERIFIED (in use since the first full-mode boot) |
| Drive | a USB drive (`PAPERPRO`, exFAT) the computer reads and writes; Finder and Explorer mount it | an exFAT image on the reMarkable's data partition, `omarkable/full-drive/drive.img` (`/run/omarkable/data/omarkable/full-drive/drive.img` in full mode), made on first use at 8 GB (1, 4, 8 or 16 GB, 2 GB of the partition always kept free); back in Network mode it is mounted at `~/Drive`, so the files are right there. Section 6: size changes, the move of older drives | needs omarkable's kernel `v6.12.49-omk3` or later, which has the USB drive function built in (section 4) |
| reMarkable files | a read-only USB drive holding the reMarkable mirror (`~/reMarkable`, what the reMarkable app syncs) | a copy of the mirror in a FAT image in memory (`/tmp`), made at each switch and dropped on the way back; the mirror itself is only read | same |

Switching (`omarkable-usbmode`, run as root through sudo; Settings calls it):

1. Everything that can fail runs first, while the network still works: for reMarkable files, the mirror must hold the library (anything besides `.rmsync-removed`); a missing or empty mirror (a pairing a reinstall restored, never synced) is refused with "Your reMarkable library is not on this tablet yet. Sync it first: omarkable-rmsync sync (or Settings > USB > Sync now)", `status --json` says `files.ready: false`, and the terminal menu offers "Sync the reMarkable library now" (the user's own `omarkable-rmsync sync --force`, its progress on screen). Then the size check (the image is made with `fallocate`, so the computer can never run the system slot out of space halfway; 100 MB always stay free), the image itself, the copy of the mirror (`mcopy` from mtools: nothing is mounted, the mirror is only read; at most half the free memory), unmounting `~/Drive`.
2. The automatic return is armed: a systemd timer (`omarkable-usbmode-return`, 120 s) that runs `omarkable-usbmode auto-return`. If it cannot be armed, the switch is refused.
3. `omarkable-usb-gadget.service` stops (the network gadget goes), and a second configfs gadget, `omarkable-drive` (Linux Foundation `1d6b:0104`, one mass-storage function, LUN 0 removable, no FUA, read-only for reMarkable files), is bound to the USB controller. If it does not come up, the network comes straight back.
4. Unless Keep is tapped in Settings (or `omarkable-usbmode keep` runs) within 120 s, the timer puts the network back. Keep is for a person at the tablet; anyone who reached the tablet over the cable has just lost that link, so the timer brings it back without them.
5. Network: the drive gadget is removed, `omarkable-usb-gadget.service` restarts (the same addresses as before), the memory copy is dropped, and the drive image is mounted at `~/Drive` (loop, vfat, owned by the session user).

A restart always comes up in Network mode (the state lives in `/run`); `omarkable-usbmode.service` mounts the drive image at `~/Drive` at start. Light mode shows the USB row as unavailable: there the cable belongs to the reMarkable system's network gadget, and reMarkable's kernel has no USB drive function.

Which kernel: Drive and reMarkable files need the configfs mass-storage function, which only omarkable's kernel has, from release `v6.12.49-omk3` on (`CONFIG_USB_CONFIGFS_MASS_STORAGE=y`, built into the image). `omarkable-usbmode` asks the running kernel itself: the function is listed in its `modules.builtin`, or `modprobe usb_f_mass_storage` finds it in its own module tree. A module loaded by hand from anywhere else does not count (it is gone at the next start). On reMarkable's kernel or an older omarkable kernel, Settings shows only a greyed Network button with the reason "this kernel has no USB drive function: Drive needs omarkable's kernel v6.12.49-omk3 or later"; `omarkable-kernel set omarkable` with the current pin moves a full-mode slot there ([full-mode.md](full-mode.md) section 14).

Commands (as the session user; `omarkable-usbmode` re-runs itself through sudo):

```sh
omarkable-usbmode status            # mode, time left before the automatic return, image, free space
omarkable-usbmode drive             # first use makes an 8 GB drive (or --size 1024|4096|8192|16384)
omarkable-usbmode files             # the reMarkable mirror, read-only (refused until it has been synced)
omarkable-usbmode keep              # stay in Drive / reMarkable files
omarkable-usbmode network           # back (eject on the computer first)
omarkable-usbmode drive-resize 16384  # another size, the files copied and checked (smaller: --yes)
omarkable-usbmode drive-move        # an older FAT drive in the slot to exFAT on the data partition
omarkable-usbmode drive-remove --yes  # delete the drive and its files (without --yes: what it would delete)
omarkable-usbmode tui               # the terminal menu
```

Eject the drive on the computer before tapping Network: the tablet cannot tell whether the computer finished writing. On a MacBook the first switch asks on the Mac whether to allow the new accessory (Privacy & Security > Allow accessories to connect); until someone clicks Allow the drive does not appear (section 5).

Space: in full mode the image lives in the 4 GiB system slot. On 2026-12-25 the slot had 118 MB free after the apps of this change and one Brave start (section 5), so with 100 MB kept free Settings offered no size at all and says so ("17 MB free", every size greyed out). More room comes with full mode's data image ([full-mode.md](full-mode.md) section 7), which the image path can move into without a change to the modes.

### Why there is no MTP mode

MTP (the protocol phones use for "a drive" without exposing a block device) would avoid the image and its fixed size: FunctionFS is built into both kernels, and `umtp-responder` would serve a folder. It is left out on purpose: macOS has no MTP support of its own (Finder does not show MTP devices; it needs a third-party app such as OpenMTP or Android File Transfer), and the tablet cannot tell which computer is on the other end before it switches. A mode that looks broken on a Mac is worse than none. Windows and Linux users get the same result from Drive. VERIFIED (configfs functions on the tablet, `usb_f_fs` built in); macOS behavior SOURCE CLAIM (Apple ships no MTP class driver).

## 2. Host mode: what the tablet could drive

Hardware: when an OTG adapter or a USB-C device pulls the CC line down, reMarkable's `fusb303b` driver switches the MAX77963 charger into its 5 V boost (500 mA limit) and the ChipIdea controller into host. The tablet cannot be charged while it is host (no USB Power Delivery). VERIFIED in the driver source and DT ([hardware.md](hardware.md) section 6); not yet tried with a device plugged in.

| Device | Kernel drivers it needs | omarkable's kernel (6.12.49-omarkable-3.29.1.0) | reMarkable's kernel (light mode) | Userspace (Arch Linux ARM) |
| --- | --- | --- | --- | --- |
| Host controller | `ci_hdrc_imx` with `USB_CHIPIDEA_HOST`, `ehci-hcd`, `usbcore`, `USB_OTG`, `USB_ROLE_SWITCH` | all present (modules; host and role switch built in) | same | none |
| YubiKey OTP (types like a keyboard) | `usbhid`, `hid-generic` | `USB_HID=m`, `HID_GENERIC=y` | same (`usbhid.ko` ships) | none |
| YubiKey FIDO2 / U2F (WebAuthn in Brave, `ssh -t ecdsa-sk`) | `hidraw` (`HIDRAW`), `usbhid` | `HIDRAW=y`, `USB_HIDDEV=y` | no `HIDRAW` (a bool in the built-in HID core) | `libfido2` (its udev rule gives the seat user access) |
| YubiKey PIV, OpenPGP, OATH (CCID smart card) | none beyond `usbcore`: `pcscd` with the `ccid` driver talks to it through libusb (`/dev/bus/usb`) | present | present | `pcsclite` (installed), `ccid`, `yubikey-manager` or `gnupg`'s scdaemon |
| USB thumb drive, SD card reader | `SCSI`, `BLK_DEV_SD`, `USB_STORAGE`, `USB_UAS`; file systems `VFAT_FS` (with `NLS_CODEPAGE_437` and `NLS_UTF8`), `EXFAT_FS` | all present (modules; codepage 437 and ISO 8859-1 built in, `NLS_UTF8=m`) | none: SCSI and FAT select code into the kernel image, so the stock-modules gate refuses them | `udisks2` for mounting as the user, `exfatprogs` / `dosfstools` to format |
| NTFS drives (Windows disks) | `NTFS3_FS` | present since `v6.12.49-omk3` (module `ntfs3`) | missing | none (`ntfs3` is in the kernel) |
| USB Ethernet adapter | `USB_USBNET`, `USB_NET_CDCETHER` and `USB_NET_CDC_NCM` (class adapters, many USB-C docks), `USB_RTL8152` (RTL8152/8153), `USB_NET_AX88179_178A` (AX88179) | all present | `cdc_ether`, `cdc_ncm`, `r8153_ecm` (stock-modules set); r8152 and AX88179 need `PHYLIB` in the image | `systemd-networkd` with a `.network` file matching `en*` (DHCP) |
| Phone USB tethering | Android: `USB_NET_RNDIS_HOST` (older phones), `USB_NET_CDC_NCM` (newer); iPhone: `USB_IPHETH` plus `usbmuxd` | all present since `v6.12.49-omk3` (modules `rndis_host`, `ipheth`; NCM before) | NCM only | `usbmuxd` for iPhone |
| USB serial adapters, microcontroller boards | `USB_ACM`, `USB_SERIAL` with `USB_SERIAL_FTDI_SIO`, `USB_SERIAL_CP210X`, `USB_SERIAL_CH341` | present since `v6.12.49-omk3` (modules `cdc-acm`, `usbserial`, `ftdi_sio`, `cp210x`, `ch341`) | missing | none |

VERIFIED: the omarkable column from the kernel build tree's `.config` (`~/omarkable-build/kernel-work/build-omarkable/.config` on the build host, the build whose `usb-storage.ko.zst` is byte-identical to the one on the tablet) and the module list on the tablet (2026-12-25); the kernel repository's test log loaded `usb-storage`, `uas`, `exfat`, `vfat`, `r8152`, `cdc_ether` and `ax88179_178a` on the tablet. No device was plugged in for this doc (nobody at the tablet).

## 3. Host mode plan

1. Kernel lines for omarkable-kernel, `config/omarkable.config` (section 4 below), one build, then the usual one-attempt kernel switch (`omarkable-kernel set omarkable`). Done: release `v6.12.49-omk3`, pinned in `full/kernel-pin.env`.
2. Packages in the root, about 4 MB: `ccid`, `libfido2`, `udisks2`, `exfatprogs`, `dosfstools` (the last one comes with this change), plus `yubikey-manager` (Python, about 10 MB) on demand.
3. A `systemd-networkd` file for USB adapters (`Name=en* usb*` minus the gadget's `usb0`/`usb1`, DHCP), so an adapter works at once.
4. Settings: no switch needed for host mode itself, the cable decides. A bar item could show "USB drive" with an Eject action (udisks2) when a drive is mounted.
5. Test with a person at the tablet: an OTG adapter with a thumb drive (FAT and exFAT), a YubiKey (`ykman info`, a WebAuthn test page in Brave), an RTL8153 adapter (`ip link`, DHCP, `iperf3`), and the current on VBUS (`max77963-charger` `current_now`; the boost stops at 500 mA).

## 4. Kernel lines for omarkable-kernel

In omarkable-kernel's `config/omarkable.config` since release `v6.12.49-omk3` (VERIFIED: built on 2026-12-25, every line landed as written, which `build.sh` checks; the resulting `.config` differs from `v6.12.49-omk2`'s only by these lines plus the defaults of the menus they open: `USB_F_MASS_STORAGE=y`, the other USB serial drivers and the NTFS3 options "is not set"):

```
# device side: the tablet as a USB drive (Settings > USB > Drive, reMarkable files)
CONFIG_USB_CONFIGFS_MASS_STORAGE=y

# host side: NTFS drives, phone tethering, serial adapters (section 2)
CONFIG_NTFS3_FS=m
CONFIG_USB_NET_RNDIS_HOST=m
CONFIG_USB_IPHETH=m
CONFIG_USB_ACM=m
CONFIG_USB_SERIAL=m
CONFIG_USB_SERIAL_FTDI_SIO=m
CONFIG_USB_SERIAL_CP210X=m
CONFIG_USB_SERIAL_CH341=m
```

- `USB_CONFIGFS_MASS_STORAGE` is a bool under `USB_CONFIGFS=y` and selects `USB_F_MASS_STORAGE`, so the function lands in the kernel image (about 75 KB as a module). That also means it cannot join the stock-modules set for light mode (the vmlinux gate would refuse it); light mode would need an out-of-tree `usb_f_mass_storage.ko` with the stock kernel's CRCs fitted, and the cable there belongs to the reMarkable system anyway.
- Optional for later: `CONFIG_USB_CONFIGFS_F_HID=y` (the Paper Pro as a USB drawing tablet for a computer, forwarding the Marker) and `CONFIG_USB_CONFIGFS_ACM=y` (a login console over the cable), each another Settings > USB mode with the same automatic return.
- Before omk3, the drive function was proven with a module built from the same tree (`make -C build-omarkable M=<dir> modules` with `f_mass_storage.c` and `storage_common.c` copied out, vermagic `6.12.49-omarkable-3.29.1.0 SMP preempt mod_unload modversions aarch64`), loaded from a scratch folder with `insmod` and removed after the test. That module is not shipped and not in this repository.

## 5. Verified on the tablet (2026-12-25, full mode, omarkable's kernel 6.12.49-omarkable-3.29.1.0)

First run, on `v6.12.49-omk2`: that kernel has no USB drive function, so a `usb_f_mass_storage.ko` built from the same tree (section 4) was loaded from `/tmp` with `insmod` and removed with `rmmod` afterwards. SSH went over Wi-Fi the whole time. The second run, on `v6.12.49-omk3` without any module, is in section 5.1.

| Check | Result |
| --- | --- |
| Without the module | `omarkable-usbmode status` (and the installer) say "unavailable: this kernel has no USB drive function (USB_CONFIGFS_MASS_STORAGE); see docs/usb.md"; Settings then shows only a greyed Network button with that reason (code path; not photographed). VERIFIED for the command |
| Settings, Network mode | the USB row, its note and the Drive size row with every size greyed out ("17 MB free"). Screenshot `p5-usb-settings-network.png` (private research folder). VERIFIED |
| reMarkable files, not kept | the 314 MB mirror (111 files) copied into a 384 MB read-only image in memory in 2.4 s, all 111 files in the image (`mdir`), the gadget bound (`ro` 1); nobody tapped Keep, and the timer brought the USB network back: SSH over the cable answered 127 s after the switch; the memory copy was gone. VERIFIED |
| Drive, kept from the panel | a 64 MB image (in `/tmp` for this test, read-only through `OMK_USBMODE_DRIVE_RO=1`: the root slot had no room), Settings showed "Keep" and "Back to Network at 09:44:12 unless you tap Keep"; a pen tap on Keep (written into the real digitizer node) cleared the deadline and stopped the timer; 161 s after the switch the tablet was still a drive and the USB network still down, as asked. Screenshots `p5-usb-settings-drive-keep.png`, `p5-usb-settings-drive-kept.png`. VERIFIED |
| Drive, not kept | back to Network 124 s after the switch (journal: "not kept within 120 s: back to Network"). VERIFIED |
| `~/Drive` | after the way back the image mounted at `~/Drive` (loop, vfat, uid 1000, `flush`), the session user wrote a file into it; `drive-remove` unmounted it and deleted the image. VERIFIED |
| End state | Network mode, USB controller `configured`, SSH over the cable, module removed. VERIFIED |
| The Mac's side | the Mac enumerated the drive (IORegistry: "Paper Pro Drive", `1d6b:0104`, interface class 8/6/80, high speed) but never configured it: the tablet's controller stayed `addressed`, so `diskutil list` showed no disk. The cause was macOS's accessory security on Apple silicon laptops: a new USB device stays unconfigured until someone at the Mac clicks Allow, and nobody was at it. VERIFIED in section 5.1 (the prompt appeared, Allow, the disk mounted) |

### 5.1 Drive on `v6.12.49-omk3`, no module (2026-12-25)

Full mode on omarkable's kernel `v6.12.49-omk3` (moved there with `omarkable-kernel set omarkable`), the CLI of this change, the switch run over Wi-Fi SSH, a MacBook (Apple silicon) on the cable. The root slot had no room for an image, so the test image lived in `/tmp` (`OMK_USBMODE_LIB=/tmp/...`, writable this time).

| Check | Result |
| --- | --- |
| The function comes with the kernel | `modules.builtin` lists `kernel/drivers/usb/gadget/function/usb_f_mass_storage.ko`; `lsmod` shows no mass-storage module; `omarkable-usbmode status` has no "unavailable" line. The same CLI on omk2 a minute before the kernel change: "this kernel has no USB drive function: Drive needs omarkable's kernel v6.12.49-omk3 or later". VERIFIED |
| The switch | `omarkable-usbmode drive --size 64`: image made, the automatic return armed (timer listed for 120 s), the network gadget down, `omarkable-drive` bound with `mass_storage.0`, writable; the controller read `addressed` until the Mac allowed the accessory, then `configured`. VERIFIED |
| The Mac's prompt | within 1 s of the switch macOS showed "Allow accessory to connect? Do you want to connect omarkable Paper Pro Drive to this Mac?" (process `UserNotificationCenter`, buttons Don't Allow and Allow); Allow was pressed through System Events, on the operator's go. VERIFIED |
| What the Mac saw | 2 s after Allow `diskutil list` showed `/dev/disk16 (external, physical)`, `PAPERPRO`, 67.1 MB, mounted at `/Volumes/PAPERPRO` (msdos, FAT16, read-write, removable media); `system_profiler SPUSBHostDataType`: "Paper Pro Drive", manufacturer omarkable, `0x1d6b`/`0x0104`, 480 Mb/s, 500 mA. macOS wrote its `.fseventsd` folder into the drive; `diskutil eject` was clean, 22 s after the switch. VERIFIED |
| The automatic return | journal at +121 s: "not kept within 120 s: back to Network"; SSH over the cable answered 128 s after the switch; the controller `configured` again. Read with mtools afterwards, the image held the Mac's `.fseventsd`, so the computer's writes reached the tablet. VERIFIED |

Not run in this pass: reMarkable files (it reads `~/reMarkable`, which another lane was moving) and a Windows or Linux computer.

## 6. The drive's size, place and file system (2026-12-28)

The owner's question ("how can I re-select large size?", with a 64 MB drive) and his decisions the same day: the drive lives on the large data partition, it is exFAT for every size, the first drive is 8 GB, and it can grow or shrink at any time, shrinking only when its files fit.

- Place: `omarkable/full-drive/drive.img` on the reMarkable's data partition, the folder full mode already owns there ([storage.md](storage.md) section 2). Sizes 1, 4, 8 and 16 GB; a size fits when 2 GB of the partition stay free after it (`OMK_USBMODE_DATA_KEEP_MB`). The first drive is 8 GB, or the largest size that fits when 8 GB does not. With the data partition closed (a temporary home) no new drive is made, and the reason shows in Settings. DESIGN, host-tested.
- Space is taken at once (`fallocate`), never a sparse file: a computer filling a sparse drive could run the partition out of space halfway through a copy and leave a broken file system. DESIGN.
- exFAT for every drive: no 4 GB limit per file, read and written by macOS, Windows and Linux. omarkable's kernel has it as a module (`CONFIG_EXFAT_FS=m` in omarkable-kernel `config/omarkable.config` at `v6.12.49-omk5`, VERIFIED in that repository); the formatter comes from `exfatprogs` (in Arch Linux ARM for aarch64, VERIFIED on archlinuxarm.org), which `apps/usbmode/install.sh` installs. Without either, Drive says why and makes nothing. The reMarkable files mode stays FAT (an mtools copy in memory).
- Change size (`drive-resize MB`, Settings > USB > Change size, the TUI), in Network mode only: the old drive is mounted read-only, a new exFAT drive of the new size is made beside it and mounted read-write, the files are copied (`cp -R`, times kept), the new drive is mounted read-only again and compared with the old one: the same folders, the same number of files and the same sha256 for every file. Only then the old drive is deleted and the new one mounted at `~/Drive`; on any failure the new image is deleted and the old drive is mounted again unchanged. Growing needs the new size free (both drives exist for a moment); shrinking needs the files to fit (their size plus a sixteenth plus 8 MB for exFAT's tables) and a yes (`--yes`, the second tap in Settings, a typed `yes` in the TUI); otherwise the page says how much the files use. DESIGN, host-tested (the fakes copy real files, and a corrupted copy is caught).
- Older drives (FAT in the system slot, `/var/lib/omarkable/usbmode/drive.img`) move by the same rebuild into an exFAT drive on the data partition, at the first drive's size (8 GB) or the next size up from their own, at start (`omarkable-usbmode.service`), on the way back to Network and before a switch to Drive. With no room on the data partition the drive stays where it is and keeps working.
- Remove drive: `drive-remove` says what it would delete (the drive's size and its files, hidden ones counted too) and deletes only with `--yes` (Settings: a second tap on "Delete the drive and N files"; the TUI: a typed `DELETE`).
- Open folder: opens `~/Drive` in Omarchy's own file manager, Folio, the way `omarchy-launch-files` starts it (`uwsm-app -- folio DIR`), yazi in a terminal without Folio. It shows in every mode; in Drive mode the folder is empty on the tablet while the computer has the drive, and the note says so. The TUI opens yazi.

### 6.1 On the tablet (2026-12-28, full mode, omarkable's kernel 6.12.49-omarkable-3.29.1.0)

The branch's `omarkable-usbmode` and Settings installed by hand (the rest of the tablet on main), `exfatprogs` 1.4.5-1 installed with pacman. The owner's drive was the 64 MB FAT image in the slot holding one file (a Mac's `.fseventsd/fseventsd-uuid`); the data partition had 29 GB free.

| Check | Result |
| --- | --- |
| Move (`drive-move`) | the 64 MB FAT drive became an 8192 MB exFAT drive at `/run/omarkable/data/omarkable/full-drive/drive.img` (8,388,612 KB allocated: real blocks, not sparse) in 1 s; the slot's image deleted; `~/Drive` mounted `exfat rw,uid=1000,gid=1000`; the file's sha256 the same before and after. VERIFIED |
| Grow 8 to 16 GB | `--plan` said what happens; the rebuild ran in 1 s, the file's sha256 the same. VERIFIED |
| Shrink without a yes | the plan and exit 3, nothing changed. VERIFIED |
| Shrink when the files do not fit | with a 1.2 GB test file of ours in `~/Drive`: "the files on the drive use 1201 MB and do not fit in 1024 MB: remove or move some files in ~/Drive first", exit 1, nothing changed; the test file deleted afterwards. VERIFIED |
| Shrink 16 to 8 GB with `--yes` | done in 1 s, the file's sha256 the same; the drive left at 8 GB. VERIFIED |
| `drive-remove` without `--yes` | named the drive and its 1 file, exit 3, nothing deleted. VERIFIED |

Not run on the tablet in this pass: the Settings rows and Open folder on the panel, and a computer seeing the exFAT drive (another lane held the tablet). Both ran on 2026-12-29 (section 6.2).

### 6.2 On the panel and a Mac (2026-12-29, full mode, v1.0.814-5f95911, omarkable's kernel 6.12.49-omarkable-3.29.1.0)

The tablet started with no drive (`omarkable-usbmode status`: drive none). Taps went through the real touch digitizer (`device/tests/omk-touchtap.py`), Settings was opened with `omarkable-grid usb` and read with `grim`; the computer was a MacBook on the USB-C cable.

| Check | Result |
| --- | --- |
| Settings > USB, no drive yet | Drive size offers 1, 4, 8 and 16 GB with 8 GB selected: "Up to 32 GB fits, keeping 2 GB of your tablet free". VERIFIED |
| Tap Drive | made the 8192 MB exFAT drive on the data partition (`drive.img`, 8,589,934,592 bytes) and switched to Drive; `status`: "back to network in: 113 s"; the page showed Keep and the return time. VERIFIED |
| The Mac sees the drive | `diskutil list external physical` listed `PAPERPRO`, 8.6 GB, 3 s after the tap (USB product "Paper Pro Drive"), and macOS mounted it at `/Volumes/PAPERPRO` as exFAT. macOS did not ask "Allow accessory to connect" this time: this Mac had allowed the accessory on 2026-12-25 (section 5); a Mac that never saw it asks first. VERIFIED |
| Files both ways | a 55-byte file written on the Mac, the drive ejected on the Mac, then `omarkable-usbmode network`: the file in `~/Drive` (exFAT, rw, uid 1000) with the same sha256, and the cable's network back (ping 10.11.99.1). macOS also wrote `.Spotlight-V100`, `.fseventsd` and an AppleDouble `._` file, so the row read "8 GB, 97 files (96 hidden)". VERIFIED |
| Network mode row | Change size, Remove drive, Open folder. VERIFIED |
| Tap Open folder | Folio opened on `~/Drive` (sway window `folio` titled `Drive`, its process's folder `/home/omk/Drive`) and showed the Mac's file and its text. VERIFIED |
| `drive-remove` | without `--yes` named the drive and its 97 files, exit 3; with `--yes` deleted it; `status`: drive none, `~/Drive` gone. VERIFIED |

Found, then fixed: an open Settings page did not follow a mode change made elsewhere. After `omarkable-usbmode network` from a terminal the page still showed Drive selected with Keep and "Back to Network at 01:23:13" until it was opened again: the page reads `status --json` only when it is built, and nothing told it about a change (the same when the 120 s return fired with the page open).

The fix: every `omarkable-usbmode` command that can change what the page shows (`network`, `drive`, `files`, `keep`, `drive-resize`, `drive-move`, `drive-remove` and the timer's `auto-return` when it returns) runs `omarkable-grid usbmode` as it ends, as the session user at `/run/user/<uid>` (through `runuser` from root). The resident grid redraws only an open Settings page on USB, which reads the status again; a hidden grid or another page or tab redraws nothing, a tap on the page itself still draws once (the message is skipped while that tap's helper runs, and its own redraw follows), and without a resident grid nothing opens. A status read and a timer with nothing to return tell nothing. Tests: `apps/usbmode/tests/test-usbmode.sh` section 19 (the grid told once after each change, with the final mode and gadget state, through `runuser` as the session user) and `device/tests/test-display.py` `SettingsUsbRefresh`, both seen red on the old code (9 and 4 failures). On the tablet (2026-12-29 02:02, v1.0.821-33636df deployed with `device/omk-sync.sh`, on the cable): with Settings > USB open on Network, `omarkable-usbmode drive` in a terminal as omk made the 8 GB drive and the open page then showed Drive selected, Keep and "Back to Network at 02:04:34" (`grim`, 7 s later); `omarkable-usbmode network` brought it back to Network with Change size, Remove drive and Open folder ("8 GB, 93 files (93 hidden)": the Mac on the cable had written its metadata); `drive-remove --yes` brought back the size choices. VERIFIED. The automatic return takes the same path (`auto-return` runs `network`'s code, then tells the grid; host test section 19); it was not watched on the tablet.

## Sources

- `drivers/usb/gadget/function/f_mass_storage.c` and `Documentation/usb/gadget-testing.rst` (mass-storage configfs attributes) in reMarkable's kernel source, 6.12.49, 3.29.1.0.
- omarkable-kernel `config/omarkable.config`, `config/stock-modules.config`, `docs/testing.md`.
- [hardware.md](hardware.md) section 6 (USB both ways), [full-mode.md](full-mode.md) section 4 (the USB gadget unit).
