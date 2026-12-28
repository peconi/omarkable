# Disk encryption on the Paper Pro: cost and design

Owner: crypt part (`tools/bench/**`, this file). Measured 2026-12-24 on the tablet (OS 3.29.1.0, kernel 6.12.49 vendor tree, Developer Mode) with `tools/bench/crypt-bench.sh`; raw outputs in `tools/bench/results/2026-12-24/`. Labels: VERIFIED (measured or read on the device), SOURCE (upstream code or vendor binary strings), ESTIMATE (arithmetic on measured numbers, assumptions stated), NOT MEASURED.

The run was cut short: the tablet dropped off USB and Wi-Fi during the second pass of the plain-file fio runs and had not come back when this was written (section 5.1). The plain file vs LUKS2-over-loop fio runs and the small-file workload are therefore NOT MEASURED; the cipher benchmark, the unlock (argon2id) measurements and the plain-file baseline are complete.

The system slot itself (root_b) under the chip's key, unlocked at every start without a password, and where a user password sits on top of it: [encryption-system.md](encryption-system.md). This file stays the reference for cipher speed, unlock cost and the user-data password tier.

## 1. Answer first

- **Speed.** The CPU encrypts AES-XTS at 426 to 455 MiB/s per core (Armv8 crypto extensions; 4 cores), faster than the eMMC delivers (167 MiB/s sequential write, 281 MiB/s sequential read through the stock encrypted home). Sequential I/O stays disk-bound with an extra layer. The stock layer that already exists cost 23 % of random 4 KiB read throughput at queue depth 16 (37.4 vs 28.7 MiB/s) and nothing measurable at depth 1. VERIFIED. A second layer of the same kind should cost about as much again; NOT MEASURED.
- **Battery.** One AES-XTS layer costs about 3 CPU-seconds per GB moved (measured for the stock layer: 4.6 vs 1.6 CPU-s per GB on sequential reads). Bounded by the measured power, that is at most about 1.7 J per GB, roughly one second of the tablet's idle draw, about 0.001 % of a full battery. Encryption does not drain the battery in any way a user would notice. ESTIMATE from VERIFIED numbers.
- **Unlock.** argon2id with 256 MiB and 4 iterations on 4 lanes unlocks in 2.1 s, peaks at 267 MiB of RAM and costs 6 CPU-seconds, once per boot. cryptsetup's default would ask for up to 1 GiB; the image must be formatted on the tablet with explicit parameters. VERIFIED.
- **Recommendation.** Full mode default: password + PIN. One LUKS2 data image (aes-xts-plain64, 512-bit key, 4 KiB sectors, argon2id 256 MiB / 4 iterations / 4 lanes) inside the stock encrypted home, opened by the password at boot the Omarchy way (the password is the login), the PIN only unlocks the screen after boot. "PIN only" means no inner encryption, relying on reMarkable's hardware-bound home encryption, behind an explicit acknowledgment: a 6-digit PIN as a LUKS passphrase falls to an offline search in about two days on one 2013 server. A PIN that is really safe needs a hardware retry limit; OP-TEE's PKCS#11 token on this tablet has one (7 tries) and a free slot, which is the follow-up spike.

## 2. What is already encrypted on a stock tablet

| Layer | What it is | Who holds the key | VERIFIED by |
|---|---|---|---|
| Root slots (p2, p3) | plain ext4, read-only | nobody | `/proc/mounts`, kernel command line |
| Home (p5, 48.7 GiB, where light mode lives) | dm-crypt `capi:xts(aes)-plain64` with a 32-byte key (AES-128 in XTS mode), 512-byte sectors | a CAAM "trusted" key `homekey`, loaded at every boot by `homecryptor start` -> `homekey load` with no user input, dropped from the keyring after mapping (`homekey unload`) | `dmsetup table` (key elided), `/usr/sbin/homecryptor`, `keystore.service`, `homecryptor.service` |
| Swap (p4) | dm-crypt `aes-xts-plain64`, key `logon:lpgpr:bootkey` | U-Boot | `/proc/cmdline` |

What the home layer protects: the eMMC taken out of the tablet (chip-off, or a copy of p5) is unreadable, because only this chip's CAAM unseals the key. What it does not protect: anyone who gets a root shell on the running tablet reads everything, since the home is mapped at boot without a user secret. reMarkable's passcode locks the UI, not the data.

How the stock key store works (SOURCE: strings of `/usr/sbin/homekey` and `/usr/sbin/keystore`; VERIFIED: a read-only `pkcs11-tool --module /usr/lib/libckteec.so.0.1.0 --list-slots`): it is OP-TEE's standard PKCS#11 trusted application (manufacturer "Linaro", model "OP-TEE TA", OP-TEE 4.8). Three slots: slot 0 `device-token` (holds the wrapped homekey as a private, extractable secret object; `homekey` logs in, reads it and calls `add_key("trusted", "homekey", "load <blob>")`), slot 1 `user-token` (initialized, "user PIN to be changed"), slot 2 uninitialized. `homekey` also carries `systemd-ask-password --keyname=userpin --id=homekey` and handles the token's `userPinCountLow / FinalTry / Locked` flags: reMarkable has the plumbing for a user-PIN-gated home key, but 3.29.1.0 boots without asking. OP-TEE's secure storage is its REE file system in `/data/tee` (p1, ext4 `data=journal,sync`); an RPMB partition exists (`/dev/mmcblk0rpmb`, 4 MiB) and `tee-supplicant` supports it. Whether OP-TEE anchors `/data/tee` in RPMB (rollback protection) is not verified.

All disk encryption runs on the CPU: CAAM registers `cbc(aes)`, `ecb(aes)`, `ctr(aes)`, `gcm(aes)` and tagged-key ciphers but no `xts(aes)`, so `xts(aes)` resolves to `xts-aes-ce` for the stock home and for anything omarkable adds (VERIFIED, `/proc/crypto`). Why: this chip's CAAM has the low-power AES block, for which the driver skips XTS (SOURCE: `drivers/crypto/caam/caamalg.c` 3920); XTS built on the CAAM's `ecb(aes)` is measured in [encryption-system.md](encryption-system.md) section 6.

## 3. Numbers

### 3.1 Cipher speed (`cryptsetup benchmark`, one core, in memory)

cryptsetup 2.8.9 from the omarkable chroot, kernel crypto through AF_ALG. VERIFIED (`cryptsetup-benchmark.txt`).

| Cipher | Key | Encrypt MiB/s | Decrypt MiB/s | CPU-s per GiB, one pass (ESTIMATE: 1024 / speed) |
|---|---|---|---|---|
| aes-xts (the stock home's AES-128-XTS) | 256 bit | 454.6 | 443.6 | 2.3 |
| aes-xts (AES-256-XTS, the LUKS2 choice) | 512 bit | 425.9 | 416.7 | 2.4 |
| xchacha12,aes-adiantum | 256 bit | 205.6 | 205.7 | 5.0 |
| xchacha20,aes-adiantum | 256 bit | 174.9 | 174.8 | 5.9 |
| aes-cbc (served by CAAM through AF_ALG) | 128 bit | 37.7 | 37.0 | 27 |
| serpent-xts / twofish-xts | 256 bit | 38.9 / 45.2 | 40.9 / 43.4 | about 25 |

- Adiantum is not in the stock kernel; `tools/bench/build-modules.sh` built it out of tree for this comparison. It runs at half the speed of AES-XTS here, because the A53 has AES instructions; Adiantum is for CPUs without them. Not worth shipping.
- CAAM is 12 times slower than the CPU for these small requests (every request is a job-ring round trip) and has no XTS anyway.
- PBKDF2-sha256: 1,116,694 iterations per second.

### 3.2 Throughput and CPU

fio 3.43, libaio, `direct=1`, 10 s per job. VERIFIED (`fio/*.json`, `summary.md`).

| Target | seq read 1M QD4 | rand read 4k QD1 | rand read 4k QD16 | seq write 1M QD4 | rand write 4k QD1 | rand write 4k QD16 |
|---|---|---|---|---|---|---|
| Root slot, no encryption (read-only: a 25 MB stock file) | 255.4 MiB/s | 14.8 MiB/s, 3,781 IOPS, 218 us | 37.4 MiB/s, 9,571 IOPS | not writable | not writable | not writable |
| 1 GiB file on `/home` (the stock dm-crypt layer; what light mode uses) | 281.4 MiB/s | 14.5 MiB/s, 3,701 IOPS, 236 us | 28.7 MiB/s, 7,343 IOPS | 167.1 MiB/s | 13.5 MiB/s, 3,443 IOPS | 15.1 MiB/s, 3,862 IOPS |
| Plain loop device over that file | NOT MEASURED | | | | | |
| LUKS2 aes-xts-plain64 512-bit over loop (the proposed design: two layers) | NOT MEASURED | | | | | |
| LUKS2 adiantum over loop | NOT MEASURED | | | | | |

There is no writable unencrypted eMMC area to measure without touching a partition, so the unencrypted baseline is read-only (a file on the root slot). Sequential reads are eMMC-bound with or without the stock layer (the two numbers differ within noise); random reads at depth 16 lost 23 % to the stock layer; depth 1 (what most apps do) lost nothing visible.

CPU-seconds per GB (all CPU time on the tablet during the run minus the idle rate measured in the 5 s before it; runs where other work on the tablet kept more than a quarter of a core busy are left out):

| Run | Net CPU-s per GB | Note |
|---|---|---|
| root slot, seq read | 1.6 | no encryption |
| `/home` file, seq read | 4.6 | one AES-XTS layer: +3.0 CPU-s per GB, close to the 2.3 the cipher speed predicts |
| `/home` file, seq write | 7.3 | |
| root slot, rand read QD1 / QD16 | 27 / 16 | per-request overhead dominates small random I/O, encrypted or not |
| `/home` random runs | discarded | another process on the tablet used 1.0 to 1.6 cores during those runs |

Power at the USB port (charger input minus battery charge current, battery full): idle 1.7 to 2.8 W in this state (other omarkable test sessions were running); sequential reads raised it by 0.67 W (root slot) and 0.74 W (`/home`), about 2.6 J per GB for both: the stock layer's extra energy did not rise above the measurement noise. VERIFIED, noisy (charger current resolution and other work on the tablet).

### 3.3 Small files

The untar of a 16,000-file package set (the chroot's `/usr/include`, 190 MB) into `/home`, into ext4 on loop, and into ext4 on LUKS2 over loop: NOT MEASURED (`crypt-bench.sh smallfile` is written and ready).

### 3.4 Unlock cost: argon2id on this CPU

`cryptsetup open --test-passphrase` on a LUKS2 header, 4 lanes, means of 3 runs, peak RSS from GNU time. VERIFIED (`argon2.txt`).

| Asked memory | Asked time | Keyslot cryptsetup wrote | Unlock wall | CPU-s | Peak RSS |
|---|---|---|---|---|---|
| 64 MiB | 1 s | 10 iterations, 64 MiB | 1.17 s | 3.7 | 76 MiB |
| 64 MiB | 2 s | 21 iterations, 64 MiB | 2.18 s | 7.5 | 74 MiB |
| 64 MiB | minimum | 4 iterations, 64 MiB | 0.50 s | 1.5 | 75 MiB |
| 128 MiB | 1 s | 5 iterations, 128 MiB | 1.29 s | 3.7 | 138 MiB |
| 128 MiB | 2 s | 10 iterations, 128 MiB | 2.16 s | 7.2 | 140 MiB |
| 128 MiB | minimum | 4 iterations, 128 MiB | 1.12 s | 2.9 | 138 MiB |
| 256 MiB | 1 s | lowered to 145 MiB, 4 iterations | 1.21 s | 3.4 | 155 MiB |
| 256 MiB | 2 s | lowered to 170 MiB, 4 iterations | 1.96 s | 4.0 | 181 MiB |
| 256 MiB | forced | 4 iterations, 256 MiB | 2.10 s | 5.9 | 267 MiB |
| 512 MiB | 1 s | lowered to 148 MiB, 4 iterations | 1.24 s | 3.5 | 160 MiB |
| 512 MiB | 2 s | lowered to 285 MiB, 4 iterations | 2.73 s | 6.6 | 295 MiB |
| 512 MiB | forced | 4 iterations, 512 MiB | 3.83 s | 11.8 | 522 MiB |
| PBKDF2-sha256 | 1 s / 2 s | 551,301 / 1,115,506 iterations | 1.17 / 2.19 s | 1.2 / 2.2 | 14 MiB |

- cryptsetup's compiled-in default for LUKS2 is argon2id, 2000 ms, up to 1 GiB, 4 threads. On this CPU it cannot reach 1 GiB within 2 s, so a format done on the tablet lands near 4 iterations and 170 to 290 MiB. A header formatted on a fast PC would demand 1 GiB and many seconds on the tablet: always format on the tablet, with explicit parameters.
- Memory is safe at 256 MiB: 1.5 GB was available with xochitl running; full mode boots with far less in use.
- Attacker side (VERIFIED, `argon2-attacker-cpu.txt`): a 2013 Xeon E5-2697 v2 (8 vCPU VM) needs 0.40 s and 1.4 CPU-s for one 256 MiB / 4-iteration guess, 4.2 times less CPU than the tablet.

### 3.5 Battery in plain words

- Reading or writing 1 GB through one more AES-XTS layer costs about 3 CPU-seconds. The measured power during sequential reads bounds a CPU-second at no more than 0.57 J (that bound includes the eMMC's own power), so the extra layer costs at most about 1.7 J per GB. ESTIMATE.
- The tablet drew 1.7 to 2.8 W at the USB port while idle in this state, so 1.7 J is under one second of idling. The fuel gauge reports 5.66 Ah on a 2-cell pack (8.7 V full), on the order of 40 Wh (ESTIMATE, 3.85 V nominal per cell): 10 GB of encrypted I/O a day would use about 0.01 % of a charge.
- Unlocking costs 6 CPU-seconds (at most a few joules) once per boot.
- What does drain the battery on this tablet is the CPU kept awake by software (a busy compositor, a browser), Wi-Fi and the front light, not disk encryption.

## 4. Design

### 4.1 Full mode, default tier: password + PIN (the Omarchy way)

Omarchy encrypts the whole disk with LUKS and asks the password once at boot; that password is the login (it auto-logs in after unlock). omarkable full mode does the same, on top of reMarkable's hardware layer:

- **What is encrypted.** One LUKS2 data image holding everything personal: the user's home (documents, notes, app data, browser profiles, SSH keys), Wi-Fi and Tailscale secrets, the PIN hash. The system in the root slot was planned plain here (a copy of public packages); [encryption-system.md](encryption-system.md) now puts it under the chip's key as well, and section 5.2 there binds this image's key to the chip and the password together instead of the password alone. A stock update overwriting the slot cannot touch user data either way.
- **Where it lives.** A file in the stock encrypted home, for example `/home/root/omarkable/data.luks`, sized by the user (33 GB were free on this tablet). Two layers then protect it: reMarkable's CAAM-bound key (chip-off) and the user's password (a thief with a running tablet). Light mode and full mode can open the same image, so moving between modes keeps the data. This needs full mode's planned phase 2 (mapping the stock home with the stock keystore and `homekey` from a read-only mount of the stock slot, the way stock does it); until then the image can sit in the root slot (about 1.5 GB free).
- **Format.** On the tablet only: `cryptsetup luksFormat --type luks2 --cipher aes-xts-plain64 --key-size 512 --sector-size 4096 --pbkdf argon2id --pbkdf-memory 262144 --pbkdf-force-iterations 4 --pbkdf-parallel 4`. Keyslot 0: the password. Optional keyslot 1: a recovery key shown once at setup. 4 KiB sectors mean 8 times fewer cipher requests per 4 KiB than the stock layer's 512-byte sectors.
- **Block device.** The stock kernel has no loop driver. Two ways: (a) `loop.ko` built out of tree for the exact stock kernel with the running kernel's CRCs (`tools/bench/build-modules.sh`; it loads, 91 of 97 imports matched, 6 rewritten), which taints the kernel and must be rebuilt for every stock kernel omarkable ships; (b) no module at all: a fully written, never-moved file mapped with dm-linear over its extents (FIEMAP) on `home-encrypted-disk`, then dm-crypt on top. dm-mod, dm-linear and dm-crypt are built into the stock kernel; Android maps its pinned image files the same way (libfiemap; SOURCE). (b) also skips the loop queue and the double page cache. Given the unexplained crash while `loop.ko` was loaded (5.1), evaluate (b) first.
- **Boot.** Map the stock home (phase 2), show the panel unlock screen (on-screen keyboard plus the type folio), `cryptsetup open` with the password, mount, start the session as the user without a second login.
- **After boot.** The screen lock (`omarkable-lock`) asks the 6-digit PIN, with the existing root-only hash and rate limit. The image stays open while locked or asleep, as on a laptop; the PIN guards the session, the password guards the data at rest. Wiping the key on sleep (stock `homecryptor suspend` does `dmsetup message ... key wipe`) would force the password at every wake: possible as a "paranoid" setting, not the default.

### 4.2 The "PIN only" tier

What a 6-digit PIN can and cannot do as a disk key (10^6 candidates):

| PIN used as | Offline search (image copied off the tablet) | On the tablet |
|---|---|---|
| LUKS passphrase, argon2id 256 MiB / 4 iterations | the 2013 8-core Xeon: 1.4 CPU-s per guess, about 5.7 guesses per second, all 10^6 PINs in 49 hours, half that on average; a current desktop or a few rented machines: hours (ESTIMATE). A 4-digit PIN: 30 minutes. | 2.1 s per guess: 24 days for all PINs, with root |
| Release of a random 256-bit key sealed by this chip's CAAM (a trusted-key blob wrapped with the argon2id of the PIN) | impossible: the blob opens only in this CAAM | unlimited guesses at argon2id speed by anyone with root: 24 days for all PINs at 2.1 s each |
| Login to an OP-TEE PKCS#11 token that holds a random 256-bit LUKS key | impossible: OP-TEE's storage is sealed to this chip | 7 tries, then the token locks (SOURCE: OP-TEE `ta/pkcs11/src/pkcs11_token.c`, `PKCS11_TOKEN_USER_PIN_COUNT_MAX` 7, the counter is saved before the PIN is checked); the password as the token's SO PIN unlocks it again. Holds only if `/data/tee` cannot be rolled back (RPMB anchoring, not verified): otherwise root restores an old copy and keeps guessing |

To get an image off the tablet at all, an attacker needs the decrypted stock home: root on a running tablet, or this chip. So the honest summary is: a PIN-as-passphrase layer inside the stock home adds hours to days of work for someone who already has root on the tablet, and nothing against anyone else, because reMarkable's layer already stops them.

Decision for v1: **PIN only = no inner encryption.** Data is protected by reMarkable's hardware-bound home encryption and by the PIN screen lock, and the setup says so. Suggested wizard text:

> PIN only: your files are protected by reMarkable's built-in encryption, which keeps them safe if the storage chip is taken out, but it opens by itself every time the tablet starts. Your PIN only locks the screen. Someone who has your tablet and knows how to get a shell on it can read your files. Choose a password if the tablet will hold anything you would not want a thief to read.
>
> [ ] I understand this is not safe enough for private files.

Follow-up spike (not done, needs the operator's go and a full backup of `/data` first, since the store is shared with the stock homekey): a real PIN tier through OP-TEE slot 2. Initialize slot 2 with the user's password as SO PIN and the 6-digit PIN as user PIN, store a random 256-bit LUKS keyslot passphrase as a private object, unlock = `C_Login(PIN)` then read it (exactly what `homekey` does with slot 0). Settle first: whether OP-TEE anchors `/data/tee` in RPMB (a two-step test: count tries, restore `/data/tee`, see whether the count survives), and whether a stock update re-initializes tokens. `docs/hardware.md` (wip/hardware, 5.2) says the keystore is a closed protocol that omarkable cannot use; the slot listing above shows it is the standard PKCS#11 TA with a free slot, reachable with the stock `libckteec` and `pkcs11-tool`, no custom TA needed.

### 4.3 Light mode

- **Default: no extra layer.** Light mode lives in the stock encrypted home: chip-off is covered, the PIN lock covers the session, the stock passcode covers the reMarkable side.
- **Option "encrypt my omarkable files" (password):** the same data image as full mode for the omarkable user's home, opened by `omarkable start` (password on the panel) and closed by `omarkable stop`. Cost: 2.1 s and 267 MiB once per start (xochitl is stopped by then), plus the loop or dm-linear question of 4.1.
- **Not available on the stock kernel:** fscrypt (per-directory ext4 encryption, the cleanest "login unlocks it" design) and FUSE (gocryptfs): `CONFIG_FS_ENCRYPTION` and `CONFIG_FUSE_FS` are off in reMarkable's defconfig (VERIFIED in the published source's configured tree).

### 4.4 What omarkable needs from the kernel

| Piece | Stock 3.29.1.0 | For the design |
|---|---|---|
| dm-crypt, dm-linear | built in | yes |
| `xts-aes-ce` (AES-XTS on the CPU) | built in | yes |
| loop | missing | only for variant (a); out-of-tree `loop.ko` builds and loads |
| Adiantum, NHPoly1305 | missing | no (half the speed of AES-XTS here) |
| CAAM trusted keys, OP-TEE, `libckteec` | present | for the PIN tier spike |
| argon2id | userspace (cryptsetup) | yes |

## 5. Method and caveats

- Programs came from the omarkable chroot run through its own dynamic loader on the stock side (`$R/usr/lib/ld-linux-aarch64.so.1 --library-path $R/usr/lib $R/usr/bin/fio`), so they saw host paths without any extra mount in the shared root. fio and GNU time were pacman-installed into the chroot for this (fio pulled in libaio, liburcu, rpcbind, glusterfs).
- Other omarkable children and the operator's session used the tablet during the runs (uinput pen and keyboard test devices, LocalSend; xochitl was restarted by someone else in between). The random-I/O CPU numbers on `/home` are discarded for that reason; the fio throughput numbers are less sensitive.
- CPU accounting: the first pass used whole-system `/proc/stat` minus the idle rate before each run. The second pass (lost with the tablet) added GNU time for the command and the kernel-thread CPU sum (dm-crypt and loop work runs on kworkers), plus a CPU calibration (fio `cpuio` on 1, 2 and 4 cores) to turn CPU-seconds into watts.
- Power is the charger's input current times voltage minus the battery's charge current times voltage, sampled every 0.25 s; it includes converter losses and the eMMC.

### 5.1 Finding: the tablet dropped off during the benchmark

- **What ran.** The second pass: `crypt-bench.sh calibrate` (fio `cpuio`, 1, 2 and 4 cores at 100 % for 10 s each; finished at tablet uptime 8312 s), `crypt-bench.sh fio rootfs /usr/bin/xochitl ro` (direct reads of a stock file; finished at uptime 8362 s, about 18:49:30 EST by the tablet's clock), then `crypt-bench.sh fio file /home/root/omarkable/bench/img/bench.img`: six fio jobs (1M sequential read and write at depth 4, 4k random read and write at depth 1 and 16, 10 s each with 5 s idle between) on a plain 1 GiB file on the stock encrypted home, libaio, `direct=1`. No loop device was bound and no LUKS mapping existed at any time in the session (`loop-up` and `luks-up` never ran); cryptsetup had only run `benchmark` (AF_ALG, memory only) and keyslot tests on a regular 32 MiB header file, both finished by 18:44 EST. The identical plain-file job set had completed without trouble in the first pass at 18:44 to 18:46 EST.
- **When.** The file suite's progress lines never reached the host (they were block-buffered by `grep` until the end of that step) and the SSH session ended with "connection lost", so the tablet stopped answering during that suite, by the tablet's clock between about 18:49:30 and 18:51:15 EST. The operator saw it leave USB and Wi-Fi at 18:54:14 EST; it was not enumerating on USB 47 minutes later. With `panic=2` on the kernel command line a plain kernel panic would have rebooted within seconds, so this looks like a hard hang, a power-off or a boot that never brought the USB gadget back. Cause unknown; the tablet's `bench/results/run/log.txt` names the last finished job, and `journalctl -b -1` and `/sys/fs/pstore` may hold a trace.
- **Loaded modules at that moment.** Ours, out of tree with the running kernel's CRCs copied in: `loop.ko` (loaded at about 18:39 EST, idle, its 8 default `/dev/loopN` unbound), `nhpoly1305.ko`, `nhpoly1305-neon.ko`, `adiantum.ko` (registered, used once by `cryptsetup benchmark`). Stock, loaded with modprobe: `libpoly1305`, `chacha_neon`, `libchacha`, and the AF_ALG modules cryptsetup's benchmark pulls in. Kernel taint 12288 (out-of-tree plus unsigned).
- **Memory.** MemAvailable was 1.54 GB at 18:38 and 1.62 GB at 18:44 EST; at about 18:48 EST `top` showed 172 MB free with 1.29 GB in page cache (reclaimable), and 85 MB of swap was in use. The largest allocation of the session, the 512 MiB argon2id test, had ended 7 minutes earlier. fio with direct I/O holds a few MB.
- **Consequence for the design.** Until the cause is known, treat an out-of-tree `loop.ko` as suspect and prefer the dm-linear variant of 4.1, which needs no module. Re-run the LUKS-over-loop numbers only after the tablet's logs are read, with the operator's go, alone on the tablet.

## 6. Reproduce

1. Build VM: `tools/bench/build-modules.sh` (needs the kernel tree and CRC files of `spikes/omarchy-native/build-vkms.sh`); copy the `.ko` files to `/home/root/omarkable/bench/modules/` on the tablet. Never into `/lib/modules`.
2. Tablet (as root): copy `crypt-bench.sh`, `dropcache.py`, `readtree.py` to `/home/root/omarkable/bench/scripts/`; then `info`, `modules-load`, `cs-bench`, `argon2`, `img-create`, `fio rootfs /usr/bin/xochitl ro`, `fio file .../img/bench.img`, `loop-up`, `fio loop /dev/loopN`, `luks-up xts`, `fio xts /dev/mapper/omkbench`, `mkfs-mount`, `pack-tar`, `smallfile`, `luks-down`, `luks-up adiantum`, and so on; `cleanup` at the end removes the mappings, the loop device, the image and key files and every module the bench loaded.
3. Pull `bench/results/run/` after every step (the tablet can drop off), then `python3 tools/bench/summarize.py <dir>`.
