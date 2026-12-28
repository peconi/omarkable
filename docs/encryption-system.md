# Encrypting full mode's system slot with the tablet's own chip

Owner: the cryptsys lane (`docs/encryption-system.md`, `docs/encryption.md`, `full/crypt/**`). Status: DESIGN, with the early-unlock program built and tested on the build host; the tablet spike is written but not run yet (section 9.2); nothing here has written a slot. Labels: VERIFIED (read or run on the operator's Paper Pro, or built on the build host), SOURCE (read in reMarkable's published kernel 6.12.49 and U-Boot 2025.04 source for OS 3.29.1.0, or in upstream code), DESIGN (decided here, not built into the installer yet), ESTIMATE (arithmetic on measured numbers, assumptions stated).

Companion: [encryption.md](encryption.md) (cipher and unlock costs, the user-data password tier), [storage.md](storage.md) (full mode's home on the data partition, opened with reMarkable's key), [full-mode.md](full-mode.md) (slots, boot counters, the kernel choice).


Update 2026-12-25: `omk-cryptinit` and its host test moved to the kernel repository (`initramfs/`; draft release v6.12.49-omk4, target 2738f5c, untested on hardware); the build and test rows below describe the spike and now run from there. The kernel lane fixed a harness bug there (`timeout -k 5 ... unshare --pid --fork --kill-child`, so a hung /init cannot hang the test).

Update 2026-12-26: v6.12.49-omk4 booted on the operator's tablet in full mode on today's PLAIN slot with `omarkable-kernel set` (one armed attempt, acknowledged at the first try): the kernel log says `Run /init as init process`, `/` is `/dev/mmcblk0p3` (179:3), no `omk-cryptinit` line, `systemd-analyze` 0.303 s kernel against omk3's 0.314 s, so the plain path starts exactly as before. omarkable's kernel pin is omk4 since then. The CAAM seal and unseal on the tablet (kernel repository `docs/testing.md` section 8.3) has not run yet.

## 1. Answer first

- **Encrypt root_b with a key the chip seals, unlocked at every start without a password.** The key is a random 512-bit AES-XTS key made inside the kernel and sealed by the i.MX 8M Mini's crypto engine (CAAM) as a kernel "trusted" key; `trusted.source=caam` is already on the command line reMarkable's U-Boot builds. Only this chip unseals it, the key never reaches userspace, and a copy of the slot taken off the tablet is ciphertext. It is exactly the mechanism reMarkable uses for its own data partition (`:32:trusted:homekey`), minus the OP-TEE key-store layer, and it never touches reMarkable's key or token.
- **How it boots.** U-Boot stays as it is and still loads `/boot/fitImage` from the slot, so the slot starts with a small plain boot area (128 MiB ext4: the kernel files and the sealed blob) and the rest is dm-crypt. omarkable's kernel carries a 258 KB initramfs inside its image: one static program (`full/crypt/omk-cryptinit.c`, 598 KB unpacked) that unseals the key, maps the system and starts systemd. No reMarkable binary, no busybox, no OP-TEE in the boot path. Same fitImage layout, same sha256 pin, same one-attempt arming. VERIFIED: it builds (`CONFIG_BLK_DEV_INITRD=y` plus the list, fitImage 14,200,288 to 14,527,992 bytes); not booted (this lane writes no slot).
- **If the unlock fails** the program reboots, the boot loader counts a failed start, and the armed single attempt (or three failures after a good start) returns the tablet to the reMarkable software, which is untouched.
- **The user secret goes on top, asked by the panel after the system has started**, not in the initramfs: the e-ink panel needs omarkable's bridge plus reMarkable's display library, which cannot ship in our kernel and would make the boot image per device. The password (set in the CLI at install or in the first-run wizard) unwraps a second chip-sealed key that guards the user's files; the PIN stays the screen lock.
- **Unencrypted should not be a user-facing choice.** The chip key costs no password, no prompt, well under a tenth of a second at start (4.3) and nothing a user would notice in speed or battery (section 6). Keep `--no-encrypt` as an expert and development flag only. The user's real choice is whether to add a password.

## 2. What is encrypted today (VERIFIED)

| Area | Today | Key |
| --- | --- | --- |
| `mmcblk0p5`, the data partition (reMarkable's notebooks, light mode, full mode's home since the storage change) | dm-crypt `capi:xts(aes)-plain64`, AES-128-XTS, 512-byte sectors | CAAM trusted key `homekey`, kept wrapped in OP-TEE's PKCS#11 `device-token`, loaded at every start by the stock `homekey load` (full mode runs the same step from a read-only mount of root_a, [storage.md](storage.md)) |
| `mmcblk0p4`, swap | dm-crypt `aes-xts-plain64` from U-Boot's `dm-mod.create=` | `logon:lpgpr:bootkey`: SHA-256 of a 64-bit boot id that changes at every normal start (stable only across hibernation) plus the root part, made by reMarkable's `lpgpr` driver (SOURCE: `drivers/platform/remarkable/lpgpr.c` 860-910). Per start, so useless for a persistent system |
| `mmcblk0p2` root_a, `mmcblk0p3` root_b | plain ext4 (in Developer Mode; locked tablets add dm-verity, not encryption) | none |

So full mode's files are protected by the chip today, but its system slot is not: packages, configuration, and a few secrets that live in the slot (iwd's Wi-Fi passphrases in `/var/lib/iwd`, the SSH host key, the PIN hash, a Tailscale state if installed) are readable by anyone who copies root_b.

## 3. The chip and what it gives

### 3.1 Pieces (VERIFIED in omarkable's kernel config `config-6.12.49-omarkable-3.29.1.0`, which is reMarkable's `ferrari_defconfig` here)

| Piece | State | Use |
| --- | --- | --- |
| CAAM job rings, blob generator (`CRYPTO_DEV_FSL_CAAM`, `_JR`, `_BLOB_GEN`) | built in | seals and unseals key blobs with a key derived from the chip's one-time-programmable master key (in secure mode: last bullet below) |
| Trusted keys with the CAAM source (`TRUSTED_KEYS=y`, `TRUSTED_KEYS_CAAM=y`, also `TRUSTED_KEYS_TEE=y`) and encrypted keys (`ENCRYPTED_KEYS=y`) | built in; `trusted.source=caam` on U-Boot's command line | `keyctl add trusted NAME "new 64"` makes a key in the kernel and returns only its CAAM blob; `"load <blob>"` brings it back after a restart |
| dm-crypt, dm-linear, `DM_INIT` | built in | dm-crypt takes `:64:trusted:NAME` as its key, so the key stays in the kernel |
| AES on the CPU (`CRYPTO_AES_ARM64_CE`, `_CE_BLK`) | built in | `xts-aes-ce`, the cipher that serves `aes-xts-plain64` |
| OP-TEE 4.8 and the PKCS#11 TA, `HW_RANDOM_OPTEE=m` | built in; reMarkable's key store | not needed for the system key; a candidate for a rate-limited PIN later (5.3) |
| Initramfs support (`BLK_DEV_INITRD`) | off in reMarkable's config, so the stock kernel cannot start an initramfs | omarkable's kernel turns it on (4.3) |
| NXP tagged ("black") keys, CAAM secure memory (`_TK_API`, `_SM`, `_KEYBLOB_API_DESC`) | built in | not used: dm-crypt cannot use a black key with XTS, and the CAAM path is slow (section 6) |

- The CAAM on this chip registers no `xts(aes)`: its AES block is the low-power variant, and the driver skips XTS for it (SOURCE: `drivers/crypto/caam/caamalg.c` 3920, `aes_vid == CHA_VER_VID_AES_LP`). Disk encryption therefore always runs on the CPU's AES instructions; the CAAM's job here is to hold the key, not to encrypt the data.
- The trusted-key backend seals every blob with the fixed key modifier `SECURE_KEY` (SOURCE: `security/keys/trusted-keys/trusted_caam.c`), so any kernel running on this chip with root can unseal any trusted-key blob made on it, reMarkable's `homekey` included. That is what lets full mode open the data partition, and it is the boundary of what a chip-only key can promise (3.2).
- If the CAAM ran in non-secure mode (secure boot not closed), its blobs would use a published test key instead of the chip's own; the driver prints "using insecure test key, enable HAB to use unique device key!" on every blob operation then (SOURCE: `drivers/crypto/caam/blob_gen.c` 108-111). Every start of either system already makes blob operations (the `homekey load`), so any kernel log of this tablet answers it read-only; `full/crypt/spike-tablet.sh seal` counts the line right after a fresh seal (section 9.2, not run yet).

### 3.2 What a chip-sealed key protects, and what it does not

Protected: the eMMC taken out (chip-off), a dump of the partition, a slot image copied to a computer, a stolen backup of the slot. Without this chip the blob cannot be unsealed, and AES-256-XTS on the rest is out of reach.

Not protected: anyone who can run code as root on this tablet, in either system. Developer Mode lets the tablet start an unsigned kernel from its root slot, and any kernel with root unseals the blob (3.1). In practice that means: a root shell on the running full mode (key login over USB or Wi-Fi only), or on the reMarkable software after a fallback (in Developer Mode the reMarkable's settings show the SSH root password; a reMarkable passcode keeps a thief out of them), or rewriting the slot after a chip-off and putting the chip back. On a retail Paper Pro the U-Boot console cannot be interrupted (`board_forces_autoboot()` is true for public devices) and only a short list of recovery commands is accepted (SOURCE: `board/reMarkable/ferrari/ferrari.c` 318-363), so there is no bootloader shortcut.

That is the same level reMarkable's own data partition has. Closing the remaining gap needs a secret the chip does not hold: the user's password (section 5).

## 4. Design: the system slot under the chip's key (DESIGN)

### 4.1 Slot layout

```
mmcblk0p3 (root_b, 4 GiB)
 0        .. 128 MiB   plain ext4 "boot area": boot/fitImage (omarkable's kernel with the initramfs),
                       boot/fitImage.stock, boot/fitImage-gpu, the kernel records (kernel.env,
                       kernel-manifest.sha256), omarkable/crypt.env (cipher, offset, size, the CAAM
                       blob, the system's ext4 UUID)
 128 MiB  .. 4 GiB     dm-crypt aes-xts-plain64, 512-bit key, 4096-byte sectors; inside: the system's
                       ext4 (3968 MiB), exactly what install writes today, 128 MiB smaller
```

- U-Boot runs `load mmc 0:<part> 0x50000000 /boot/fitImage` and needs nothing else from the slot in Developer Mode (SOURCE: `include/configs/ferrari.h` 67-110). Its dm-verity probe reads the block after the filesystem's end, finds no verity signature (it finds ciphertext, as it finds nothing in today's slot) and continues, because verity is fatal only on locked tablets (`board/reMarkable/common/verity.c` 44-48).
- The fitImage is loaded at 0x50000000 and the kernel moved to 0x40600000, so a few hundred KB more kernel changes nothing (about 250 MB between the two).
- A partition cannot be mounted and be a dm target at once (both open it exclusively), so the boot area is mapped with dm-linear (`omk-boot`) next to the dm-crypt map (`omk-root`); full mode mounts `omk-boot` and binds its `boot/` to `/boot`, so `omarkable-kernel set` keeps working on the same files.
- 128 MiB holds three fitImages (about 14.5 MB each) plus the `.new` and `.prev` copies `kernel set` makes. The system budget drops from 4096 to 3968 MiB (the slot held about 3.2 GB after `free-old`).

### 4.2 The key

- Made on the tablet at install, inside the kernel: `omk-cryptinit new-key omk:root 64` (= `keyctl add trusted omk:root "new 64"`, then read the blob). The kernel's random generator makes the 64 bytes; userspace only ever sees the CAAM blob (112 bytes: 64 of key plus 48 of blob overhead, 224 hex characters).
- Plain dm-crypt, not LUKS2: the key never leaves the kernel (cryptsetup would need it, or a passphrase, in userspace), the initramfs needs no cryptsetup, argon2 or json library, and the table is reMarkable's own pattern. What LUKS2 would add, a recovery passphrase, has no value here: the slot holds only the system (reinstallable), the home lives on the data partition.
- A wrong or damaged blob is refused by the CAAM (its blob carries a MAC), so there is no "opened with the wrong key" case; `/init` still requires the recorded ext4 UUID inside before it starts anything.
- A spare copy of the blob goes to `/home/root/omarkable/full/state/` (reMarkable's encrypted home) so a damaged boot area can be rewritten. The copy is as useless off the chip as the original.

### 4.3 The early unlock: an initramfs inside omarkable's kernel

The kernel cannot mount a dm-crypt root by itself: U-Boot builds the command line (`root=/dev/mmcblk0p3 ... ro rootfstype=ext4`) and Linux cannot change it; `DM_INIT` could create a mapping from `dm-mod.create=` on that line, but only U-Boot writes it, and a trusted key needs a `load` from userspace first. So omarkable's kernel gets an initramfs:

| | |
| --- | --- |
| Kernel config (omarkable-kernel `config/omarkable.config`) | `CONFIG_BLK_DEV_INITRD=y`, `CONFIG_INITRAMFS_SOURCE=<build dir>/initramfs.list`, `CONFIG_RD_GZIP=y` and every other `RD_*` off, `CONFIG_INITRAMFS_COMPRESSION_GZIP=y`. VERIFIED with `olddefconfig` on reMarkable's tree: nothing else changes but `INITRAMFS_ROOT_UID/GID`, `ZLIB_INFLATE`, `DECOMPRESS_GZIP` |
| Content | `/init` = `omk-cryptinit` (static, glibc, 598 KB), `/dev/console`, `/dev/kmsg`, empty `/proc /sys /newroot`. No module: mmc, dm-crypt, trusted keys and CAAM are built in |
| Size | 599,040-byte cpio, 258,385 bytes gzipped in the image (`__irf_end - __irf_start` in `System.map`); Image 13,985,800 to 14,313,480 bytes; fitImage 14,200,288 to 14,527,992 (VERIFIED, build host, `full/crypt/build.sh` plus an incremental build of omk3's tree) |
| Built from | open source only: our C file and the kernel's `gen_init_cpio`. Built reproducibly on the build host with the kernel, so the release's fitImage stays one pinned file per release, not a per-tablet image |
| Where the source lives | the kernel repository (`omarkable-kernel/initramfs/`, moved there with kernel v6.12.49-omk4; this repo keeps only `full/crypt/spike-tablet.sh`); it was here (`full/crypt/`) for the spike; release ships the static `omk-cryptinit` next to the fitImage (the installer's tool mode on the reMarkable side: `new-key`, `open`, `remove`), pinned by sha256 in `full/kernel-pin.env`, so one copy of the code exists |
| Time | 6 ms for everything `/init` does between mounting the partition and `switch_root`, on the build host with a `user` key (VERIFIED, section 9.1); on the tablet add one CAAM unseal (one job-ring operation, not timed yet) and the gunzip of 258 KB. ESTIMATE under 0.1 s, against 334 ms of kernel and 10.8 s of userspace in today's full-mode start |

What `/init` does (`omarkable-kernel/initramfs/omk-cryptinit.c`, about 500 lines, device-mapper ioctls and `add_key` directly):

1. Mount devtmpfs, proc, sysfs; read `root=` and `rootwait=` from `/proc/cmdline`; wait for the partition.
2. Mount it read-only. **A plain slot** (no `omarkable/crypt.env`) is switched to exactly as the kernel would have mounted it: the same kernel starts encrypted and unencrypted slots, and a plain slot behaves as today.
3. **An encrypted slot**: parse `crypt.env` (version, cipher from a short allow-list, sizes, hex blob, ext4 UUID), join a private session keyring, `add_key("trusted", "omk:omk-root", "load <blob>")`, map `omk-boot` (dm-linear, read-only) and `omk-root` (dm-crypt with `:64:trusted:omk:omk-root`, `sector_size:4096`), revoke and unlink the key (dm-crypt keeps its own copy), check the ext4 UUID, mount, log "system unlocked by this chip in N ms" to the kernel log, `switch_root` to `/sbin/init` (systemd).
4. Any failure: one line on the console and in the kernel log, five seconds, `reboot(RB_AUTOBOOT)`. A `/init` that exits or crashes panics the kernel, and `panic=2` restarts it: a counted failed start either way.

### 4.4 The boot chain and the kernel choice

- U-Boot, SPL, the boot partitions, the counters: unchanged. The fitImage keeps reMarkable's layout (`tools/make-its.sh`: one kernel, four device trees, `conf-freescale_ferrari-rev-<rev>.dtb`), so nothing outside the kernel image changes for U-Boot or for SPL's falcon starts (which reuse the stored device tree and the fitImage hash; `kernel set` already requires `boot_flow` regular). A separate FIT ramdisk node would be one more piece the falcon path would have to load (not checked).
- The release pin (`full/kernel-pin.env`) and the slot's `kernel.env` / `kernel-manifest.sha256` cover the fitImage as today; the initramfs is inside it, so the sha256 covers it.
- `kernel set` and `switch` arm one attempt before anything changes, as today. An encrypted slot's first start with its key is a switch like any other.
- **The stock kernel cannot start an encrypted slot** (no initramfs support). `kernel set stock` must refuse on an encrypted slot, and `prepare --kernel stock` implies `--no-encrypt`. `fitImage.stock` stays in the boot area as the byte-for-byte copy the way back needs.

### 4.5 When the unlock fails

| Cause | What happens | Way back |
| --- | --- | --- |
| Blob damaged, boot area rewritten by something else, a kernel without the initramfs | reboot, counted; first start after a switch or kernel set: back to the reMarkable at once; later: after three in a row | from the reMarkable side: `install-full.sh status` opens the slot read-only with the blob (or the spare) and says which part failed; rewrite the boot area from the spare, `restore` a backup, or reinstall |
| The chip itself replaced (mainboard swap) | as above | reinstall. reMarkable's data partition is bound to the same chip, so the home is gone as well; that is the point of the design |
| Hang inside `/init` (should not happen: every wait is bounded, no network, no prompt) | unless a watchdog the boot loader started fires (not established), the tablet stays off-screen until forced off and on, which counts as a failed start | same |

### 4.6 What the installer and full mode must change (not done in this lane: those files belong to other lanes)

- `install-full.sh prepare/install --encrypt` (default) and `--no-encrypt`: build the system image 128 MiB smaller; seal the key on the tablet; map the encrypted area through the stock kernel (it has trusted keys and dm-crypt) with `omk-cryptinit open`, `dd` the image through the mapping with `conv=fsync`, read it back through the mapping and compare sha256; build the boot area with `mke2fs -d` (the stock root's feature list, as today) and write it last; keep the spare blob; check read-only.
- Every read-only look into the slot from the reMarkable side (`switch` preflight, `kernel status`, `status`, `uninstall`'s "what does the slot hold") opens it with `omk-cryptinit open ... ro` first and closes it after; the kernel files and records are read from the boot area.
- The slot identity check (`omk_identify_slots`, five sources) accepts `/` on a dm device whose only underlying device is the slot partition (`/sys/block/dm-N/slaves/mmcblk0p3`).
- fstab: `/` by the ext4 UUID; `omk-boot` at `/run/omarkable/bootarea` with `boot/` bound to `/boot`.
- `omarkable-kernel set` writes into the boot area; `kernel set stock` refuses on an encrypted slot.
- Secrets that should leave the system slot once a password exists (5.2): iwd's networks, the PIN hash, Tailscale state.

## 5. The user secret on top

### 5.1 What can be asked before the panel works

| Way | What it needs | Verdict |
| --- | --- | --- |
| A password or PIN prompt on the panel from the initramfs | the bridge plus reMarkable's display runtime (58 MB, 38 files: the engine, Qt, the stock glibc and loader; VERIFIED in [bridge.md](bridge.md)), the waveforms and the panel-serial shim, a compositor or a direct drawing mode for the bridge (it takes its frames from sway today), touch, pen and Type Folio input, the panel's power IC behaviour outside systemd; all of it copied from the tablet at install (reMarkable's files cannot ship in our kernel), so the initramfs becomes a per-tablet FIT ramdisk built on the tablet with `mkimage`, the fitImage is no longer the pinned release file, and SPL's falcon path must load the ramdisk too | possible, ESTIMATE 2 to 3 lanes, adds 4 to 6 s to every start (ESTIMATE: the bridge needs about 3 s to its first refresh today, plus loading and unpacking a 60 to 70 MB image instead of 258 KB), high risk: a display bug becomes an unbootable slot (the fallback still saves the tablet). Not first |
| Blind typing on the Type Folio | the keyboard driver in the initramfs; no feedback on screen | rejected |
| Unlock over USB (an SSH server in the initramfs) | the USB gadget and dropbear early | developer tool only |
| **On the panel after the system started** | nothing new at boot: the system opens with the chip key, the session's own lock screen (already built: PIN pad, on-screen keyboard, the folio) asks, before the desktop and before the home is mounted | **recommended** |

### 5.2 Recommended: the password guards the files, asked by the panel

- At install the CLI asks "Protect your files with a password? (recommended if the tablet leaves your home)"; or the first-run wizard does, on the panel. A 6-digit PIN is set for the screen lock either way.
- What it encrypts: the user's files and secrets, not the packages. The home (and the secrets moved out of the slot) live in a container whose key is a second CAAM-sealed key whose blob is stored masked with a keystream derived from the password: blob' = blob XOR HKDF(argon2id(password, salt), length of blob). The mask has no checksum, so a guess cannot be tested off the tablet: a wrong password gives a wrong blob, and only this chip can tell (its blob MAC). Guessing needs this tablet and costs argon2id (256 MiB, 4 iterations: 2.1 s on this CPU, [encryption.md](encryption.md) 3.4) plus one CAAM unseal per try.
- Where the container lives: on the data partition as an image in `omarkable/` (dm-linear over its extents, or loop, which omarkable's kernel has), next to today's home, opened by the session before the desktop; the image design and numbers are [encryption.md](encryption.md) 4.1, with this chip-bound key instead of a pure LUKS2 passphrase.
- A recovery key (shown once at setup) is a second masked copy of the same blob under a random 128-bit code; without the password and without the code the files are gone by design, and the installer says so.
- The PIN stays the screen lock after start. A PIN at power-on instead of a password: allowed with the explicit acknowledgment [encryption.md](encryption.md) 4.2 already specifies, because 10^6 PINs at 2.1 s each is at most 24 days of guessing for someone who already runs code on this tablet.

### 5.3 Later: a PIN with a hardware retry limit

OP-TEE's PKCS#11 TA on this tablet has a free slot (slot 2) and locks a token after 7 wrong PINs (it saves the counter before checking). A key kept there behind the PIN would make a 6-digit PIN safe at power-on, but only if `/data/tee` cannot be rolled back (anchored in RPMB, not verified), and it writes reMarkable's shared key store, whose loss makes the reMarkable's own data unreadable. Not first; [encryption.md](encryption.md) 4.2 holds the spike plan.

## 6. Performance

The system slot gets the same kind of layer reMarkable already puts on its data partition, so the numbers measured on this tablet for that layer ([encryption.md](encryption.md) section 3, 2026-12-24, VERIFIED) carry over:

| What | Measured |
| --- | --- |
| AES-XTS on the CPU (Armv8 crypto extensions, `xts-aes-ce`), one core, in memory (`cryptsetup benchmark`) | 512-bit key: 425.9 MiB/s encrypt, 416.7 decrypt; 256-bit (reMarkable's AES-128): 454.6 / 443.6 |
| AES-XTS on the CAAM | not offered by this chip (3.1) |
| AES-CBC on the CAAM through AF_ALG | 37.7 MiB/s encrypt, 37.0 decrypt: 12 times slower than the CPU's XTS (every request is a job-ring round trip) |
| eMMC sequential read, plain root slot / through reMarkable's dm-crypt layer | 255.4 / 281.4 MiB/s: equal within noise, the disk is the limit |
| eMMC random 4 KiB read at queue depth 1 / 16 | plain 14.8 / 37.4 MiB/s; through the layer 14.5 / 28.7 MiB/s |
| eMMC sequential write through the layer | 167.1 MiB/s |
| CPU through one AES-XTS layer | about 3 CPU-seconds more per GB (4.6 against 1.6 on sequential reads) |

What it means for the system slot (ESTIMATE): starting programs reads mostly small blocks at low queue depth, where the layer cost nothing measurable; a cold start of a large program (Brave) reads at disk speed either way; only parallel random reads lose about a fifth. The design's 4096-byte sectors make 8 times fewer cipher calls per page than reMarkable's 512-byte ones. Battery: at most about 1.7 J per GB moved ([encryption.md](encryption.md) 3.5), about one second of idle draw. The CAAM's role is to hold the key, not to move the data.

Not measured yet on the tablet: the same layer with 4 KiB sectors over a RAM file (cipher-bound, no eMMC) and over a throwaway file on the data partition, and XTS assembled from the CAAM's `ecb(aes)` (`capi:xts(ecb-aes-caam)-plain64`) against `xts-aes-ce` through the real dm-crypt path. `full/crypt/spike-tablet.sh bench` measures exactly these (section 9).

## 7. Migration, recovery, uninstall, reMarkable updates (DESIGN)

**Migrating the operator's installed full mode** (plain root_b, home already on the data partition):

1. From the reMarkable side, `install-full.sh encrypt` (plan, plan id, typed `ENCRYPT root_b`): refuses unless the home is on the data partition (`OMK_STORAGE=data`), no stock update is staged and the counters are clean.
2. Back up the slot as `install` does (`full/backup/root_b-N.img.gz`, verified by decompressing).
3. Make the payload from the slot as it is (it keeps everything installed into the slot since the last prepare): copy the slot to an image on the data partition, `e2fsck -f`, `resize2fs` to 3968 MiB (about 3.2 GB used), or rebuild it with `prepare`.
4. Seal the key, write the payload through the mapping, read back through the mapping, sha256; write the boot area last; keep the spare blob; read-only check.
5. `switch`: one attempt with the new kernel. Rollback: `restore` the backup (plain), as for any install.

Cost: the hash, backup and its check as today (about 8 minutes on 2026-12-25), then 4 GiB written and read back through dm-crypt at eMMC speed (ESTIMATE about 25 s write, 15 s read at the measured 167 and 281 MiB/s).

**Recovery**: 4.5. The boot area can be rewritten from the spare blob and the kernel files; nothing else is needed.

**Uninstall** (`./uninstall-omarchy.sh --full`): unchanged. It writes `root_b-1` (the stock slot as it was) over the whole partition, which removes the boot area and the encrypted area with it, and removes `full/`, the spare blob included.

**A reMarkable update** writes the whole inactive slot, as today: omarkable's system is gone, the home on the data partition is not; the update leaves both slots stock and the reinstall targets whichever is inactive. Nothing in the design ties it to root_b: `/init` reads the partition from `root=`.

## 8. Should users have an option of not encrypted?

Recommendation: **no user-facing "not encrypted" choice; the chip key is always on.** Keep `--no-encrypt` as an expert flag, documented in the install guide, not in the wizard.

- What it costs a user: no password, no prompt, well under a tenth of a second at start (4.3), sequential reads and writes stay eMMC-bound, random 4 KiB reads lose nothing visible at queue depth 1 and about a fifth at depth 16, nothing a battery would show ([encryption.md](encryption.md) 3.5). There is nothing to opt out of in daily use.
- What it gives: the same guarantee reMarkable gives its own data, extended to the system and its secrets (Wi-Fi passwords, SSH keys, the PIN hash). A choice the user cannot weigh (most cannot judge chip-off attacks) should default to the safe side, and an option shown in the wizard invites switching it off for no gain.
- Why keep the expert flag: the stock kernel in full mode (no initramfs support) needs a plain slot; debugging a slot from the reMarkable side with ordinary tools; benchmarks and development; and as a way out if a future reMarkable release breaks trusted keys.
- The real user choice is the password (5.2): offered, recommended for a tablet that leaves the house, not forced, because a forgotten password loses the files by design and an e-ink keyboard at every start is friction most owners of a reading tablet will not want.

## 9. Spikes (2026-12-25)

### 9.1 Build host (VERIFIED)

| Check | Result |
| --- | --- |
| `full/crypt/build.sh` (aarch64 cross gcc, static glibc, `-Werror`) | `omk-cryptinit` 597,944 bytes, sha256 `17d4a028ca0b...`; the same bytes on a second build after the test macros went in (reproducible, the test variant leaves no trace in the release build: no `:user:`, no test path among its strings) |
| `olddefconfig` of omk3's config plus the six initramfs lines | only `BLK_DEV_INITRD`, `INITRAMFS_SOURCE`, `INITRAMFS_ROOT_UID/GID`, `RD_GZIP`, `INITRAMFS_COMPRESSION_GZIP`, `ZLIB_INFLATE`, `DECOMPRESS_GZIP` change |
| Incremental `make Image` of omk3's tree with them | Image 13,985,800 to 14,313,480 bytes; `__irf_end - __irf_start` = 258,385 bytes, the gzipped cpio; fitImage from `tools/make-its.sh` and `mkimage` 14,200,288 to 14,527,992 bytes. Built, not booted |
| `full/crypt/test-init-host.sh`: `/init` (its `OMK_TEST` build) as PID 1 in `unshare --pid --fork --mount` plus `chroot`, on loop devices | 10 of 10: a plain slot reaches its `/sbin/init` as PID 1 with the kernel's arguments; an encrypted slot is unlocked, mapped (`omk-root`: `crypt aes-xts-plain64 :64:user:omk:omk-root 0 7:0 65536 1 sector_size:4096`, no key bytes in the table; `omk-boot`: linear, read-only), switched to, its `/sbin/init` runs as PID 1, unlock logged in 6 ms; a wrong key, an invalid `crypt.env` and a `crypt.env` naming another filesystem are each refused with exit 99 (a reboot on the tablet) and leave no `omk-root` behind. Nothing left on the host afterwards (no dm device, loop device or node) |
| Three mutants of `/init`, each built and run against the same test | UUID comparison removed: red (the UUID-mismatch case started the system); plain slot treated as an error: red (the plain case); `sector_size` dropped from the table: red (the table check) |
| The test's first run | `switch_root` unlinks `/init`, which in a chroot is the test's file on disk: the test now copies it before every run (on a tablet it is the initramfs's RAM copy, freed on purpose) |

### 9.2 Tablet (ready, not run)

`full/crypt/spike-tablet.sh` (full mode, omarkable's kernel, as root; nothing but a key in its own keyring, a RAM file and one throwaway file in `omarkable/` on the data partition, all removed by its EXIT trap) does:

- `info`: the kernel command line, `/proc/crypto`'s AES drivers, CAAM lines and the count of "insecure test key" in the kernel log, the size of the display runtime and waveforms, the loaded modules, `systemd-analyze`.
- `seal`: a 64-byte key sealed by the CAAM (`omk-cryptinit new-key`), a dm-crypt map over a RAM-backed loop device with it, 4 MiB written, the map closed, the ciphertext compared with the plaintext (must differ), the map opened again from the same blob and the plaintext read back (must match: the CAAM unsealed the same key), a blob with one changed hex digit offered (must be refused by the CAAM), then the "insecure test key" count again.
- `bench`: `dd` direct I/O, 256 MiB, write and read, MiB/s and CPU-seconds per GiB, for a plain loop device and for dm-crypt with `aes-xts-plain64` at 4096- and 512-byte sectors and `capi:xts(ecb-aes-caam)-plain64` at 4096, over a RAM file and over the throwaway file.

Not run: from 13:10 to 15:37 other lanes held the tablet (benchmarks, then wallpapers), and the tablet went to sleep at about 14:38 (full mode's 10-minute auto-sleep) and was still off USB and Wi-Fi at 16:06, when this lane gave the lock back; it needs a press of the power key. To run it (take the shared tablet lock and a kernel wake lock first):

```sh
full/crypt/build.sh out                 # on the build host; copy out/omk-cryptinit next to the script
scp out/omk-cryptinit full/crypt/spike-tablet.sh omk-full:/tmp/omk-cryptsys-bin/
ssh omk-full 'OUT=/tmp/omk-cryptsys /tmp/omk-cryptsys-bin/spike-tablet.sh all'
scp -r omk-full:/tmp/omk-cryptsys full/crypt/results/   # then fill section 6 and 3.1
```

## 10. Effort and risks

| Lane | Work | Hours (ESTIMATE) |
| --- | --- | --- |
| kernel | the config lines, `build.sh` building `omk-cryptinit` and its list before `make Image`, release omk4 (fitImage +328 KB); first boot it on today's PLAIN slot with `omarkable-kernel set` (one armed attempt): the plain path must start exactly as before | 2 to 3 |
| installer | `--encrypt` (default) and `--no-encrypt` in prepare and install, `encrypt` for an installed slot, the boot area, the sealed key and its spare, write and read-back through the mapping, read-only opens in switch, status, kernel status and uninstall, slot identity through the dm slave, fstab, `kernel set stock` refused on an encrypted slot, `omarkable-kernel` on the boot area; tests in `full/tests`, each red on the code before | 8 to 12 |
| device | migrate the operator's slot (his go: it rewrites root_b), the start time, a forced unlock failure (a damaged blob) falling back to the reMarkable in one attempt, the way back, the switch back, an uninstall round trip | 3 to 4 |
| password tier | the masked blob, the prompt on the panel before the desktop, the container for the home and moving the home into it, the recovery code, tests | 10 to 14 |

Four lanes, about 23 to 33 hours; the chip key alone (the first three) about 13 to 19.

Risks:

- A bug in `/init` makes an encrypted slot unbootable. The armed single attempt brings the reMarkable software back by itself, the plain path ships and is booted first on a plain slot, and `full/crypt/test-init-host.sh` runs `/init` as PID 1 on the build host (10 cases, section 9).
- The stock kernel is no longer an option inside an encrypted full mode (4.4).
- The Developer Mode limit (3.2): whoever gets root on either system of this tablet can unseal the key. The same holds for reMarkable's own data today; only the password tier closes it.
- No integrity layer: like reMarkable's data partition, dm-crypt without dm-integrity lets someone with write access but without the key garble sectors, not choose their content.
- No TRIM through dm-crypt (no `allow_discards`, which would show which blocks are free): a 4 GiB slot rewritten rarely, so small.
- The key stays in the kernel's memory while the tablet runs and sleeps, as with every disk encryption that opens at start.
- A reMarkable release that changed `trusted.source` or the CAAM driver would make the unlock fail into the fallback; the installer already refuses releases nobody reviewed.
- 128 MiB less room for the system.

## 11. Secure by design (text for the website, true today)

> omarkable keeps the reMarkable's own security and builds on it. Your files live on the tablet's encrypted data partition, opened at every start through the same hardware key path the reMarkable software uses: the key is sealed by the crypto engine inside the tablet's i.MX 8M Mini chip and can only be unsealed by that chip, through reMarkable's own OP-TEE key store. omarkable never extracts, copies or replaces that key, so a copy of your files taken off the storage chip is unreadable. The reMarkable OS stays installed on its own slot, untouched, and a newly installed omarkable system or kernel gets exactly one attempt to start: if it does not come up, the tablet goes back to the reMarkable software by itself. Like the reMarkable, the storage opens without a password at start; your PIN locks the screen.

Not claimed today: that omarkable's system slot is encrypted (that is this design), or that the PIN encrypts anything.

## 12. Sources

- On the tablet: `/proc/crypto`, `/proc/cmdline`, the kernel log, `full/crypt/spike-tablet.sh` output (section 9).
- Build host: omarkable-kernel omk3's config and tree, `full/crypt/build.sh`, `olddefconfig` with the fragment, an incremental `make Image`, `tools/make-its.sh` plus `mkimage`.
- reMarkable kernel 6.12.49 (3.29.1.0): `security/keys/trusted-keys/trusted_caam.c`, `drivers/crypto/caam/blob_gen.c`, `drivers/crypto/caam/caamalg.c`, `drivers/platform/remarkable/lpgpr.c`, `drivers/md/dm-crypt.c`.
- reMarkable U-Boot 2025.04 (3.29.1.0): `include/configs/ferrari.h`, `configs/ferrari_defconfig`, `board/reMarkable/ferrari/ferrari.c`, `board/reMarkable/common/verity.c`, `lib/verity.c`.
