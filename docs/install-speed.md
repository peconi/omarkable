# Install speed: where the time goes, and the plan

Question (owner, 2026-12-27): why does a full install take more than half an hour, when Omarchy is famous for installing in minutes? This page answers with measurements, records the owner's decisions on the install design, and lists what this version changed and what a follow-up lane builds.

Provenance: phase times come from the second real reinstall of 2026-12-27 (fresh clone, plain reMarkable tablet, `./install-omarchy-full.sh`, exit 0 in 2265 s = 37.8 min, transcript timestamps per line), the light root's `/var/log/pacman.log` and `/var/log/omarkable/apps-defaults.log` (timestamps per transaction), and micro-benchmarks run read-only on the tablet in full mode the same afternoon (A53 cores at 1.8 GHz; the stock tools were read from `root_a` with `debugfs -c` and run from RAM). Every number is labelled measured or estimate.

## 1. Short answer

The time is not the USB cable. The 829 MB Arch Linux ARM tarball crossed the cable in 61 s, and all package downloads together took about 70 s at 27 MB/s over Wi-Fi. The install spends its time in three places:

1. **Checksums with the wrong tool (8 min, now fixed).** Every 4 GiB pass over the slot or the image used the stock `sha256sum`, which is BusyBox's software SHA-256: 48 MB/s on this CPU (measured: 256 MiB in 5.6 s), so 95 s per pass, five passes. The stock `openssl` uses the cores' SHA-2 instructions: 512 MiB in 1.9 s through a pipe (277 MB/s, faster than the eMMC reads at 247 MB/s). Arch's `sha256sum` does 512 MiB in 1.0 s.
2. **The backup of root_b (7 min, now optional).** A raw hash, then BusyBox `gzip -1` (4.1 MB/s on program files, 54 MB/s on empty blocks, measured), then a decompress-and-hash check. GNU gzip does 16.9 and 125 MB/s on the same data.
3. **Building the system on four Cortex-A53 cores and eMMC (about 20 min).** Package installs (zstd decompression and about 5.4 GB of small-file writes through dm-crypt), LazyVim's prewarm compiling Tree-sitter parsers (145 s), copying the 2.5 GB light root into a stage (157 s), `mke2fs -d` (96 s), extracting the tarball (72 s), and copying 2.4 GB of data apps to the data partition (113 s).

Omarchy installs fast on PCs because its ISO carries an offline package mirror and pacstraps from it onto an NVMe SSD with a modern x86 CPU (upstream `install/omarchy-base.packages`: "The ISO builder also reads this file when constructing the offline mirror"; `install/post-install/pacman.sh`: offline installs use the live ISO's offline pacman.conf), and its aarch64 Apple targets ship as images ("A Mac's image brings its keyrings"). Storage there writes several GB/s and a core is several times an A53. On this tablet, the same work on the device can never be fast; an image can. That is the owner's decision in section 4.

## 2. Measured phase breakdown (37.8 min)

| Phase | Seconds | Where the time goes (measured unless marked) |
|---|---:|---|
| Checks | 2 | |
| Tarball over USB (829 MB) | 61 + 4 MD5 | 13.6 MB/s into the encrypted home; the USB link carries 30 to 33 MB/s over ssh with any cipher (measured to full mode: chacha20 29.8, aes128-gcm 33.3, aes128-ctr 32.1 MB/s) |
| Extract the root | 72 | gzip decompression on one core plus writes |
| Keyring | 13 | gpg master key 6 s |
| Base packages (setup-chroot) | about 200 | per-name `pacman -Si` loop 36 s (each pacman run reads every sync database: 0.92 s measured); download 261 MiB 10 s; integrity and signatures 14 s; install 95 s; keyring hooks 28 s; build tools 15 s |
| Default apps | 472 | `-Sy` plus 76 per-name `pacman -Si` calls 50 s; download of about 1.4 GiB (284 packages, 4.0 GiB installed) plus checks 79 s; install 156 s; hooks 16 s; LazyVim setup 10 s; LazyVim prewarm 145 s; rest 16 s |
| Other apps | about 90 | pen 25, rmsync 42, barpanels 8, the rest a few seconds each |
| Off-screen test | 25 | |
| Prepare (stage and image) | 420 | rsync of the light root to the stage 157 s; stage packages 21 s; stock pieces and kernel 26 s; `mke2fs -d`, `e2fsck`, `dumpe2fs` 96 s; SHA-256 of the image 95 s |
| Image re-check before writing | 95 | SHA-256 |
| Backup of root_b | 419 | raw SHA-256 95 s; BusyBox `gzip -1` about 230 s (root_b: about 600 MB of data, the rest empty; the result was 222 MiB); `gunzip` plus SHA-256 about 95 s |
| Write, read back, tree check | 154 | `dd conv=fsync` about 55 s; read-back SHA-256 95 s; tree check 4 s |
| Storage (home, data apps) | 113 | 2.4 GB of data apps onto the encrypted data partition |
| Launcher, switch, first start | 65 | restart to `boot ack` 24 s |

By kind: BusyBox SHA-256 475 s; BusyBox gzip 230 s; package installs about 330 s; copies inside the eMMC about 340 s; LazyVim prewarm 145 s; per-name pacman lookups about 85 s; downloads about 70 s; signature and integrity checks under a minute. `ParallelDownloads = 5` is already set by the pacman templates (`rootfs/config/pacman/omarchy-aarch64/*.conf`, confirmed in the tablet's pacman.conf), and the downloads ran near the measured internet rate (30.6 MB/s, docs/benchmarks.md), so more parallel downloads or a computer-side prefetch over the 30 MB/s cable would save little on this network.

## 3. What this version changes (no owner decision needed)

| Change | Saves (estimate from the measurements) | Tests |
|---|---:|---|
| Whole-slot SHA-256 through `sha_stream` in `full/install-full.sh`: the stock `openssl dgst -sha256` when its answer for "abc" (the FIPS 180-2 vector) is right, chosen once per run; BusyBox `sha256sum` otherwise. Seven call sites: image, image re-check, raw slot, backup check, read-back, restore read-back, restore from the running slot | about 5.3 min per install (four passes from 95 s to about 17 s), about 1.3 min per uninstall restore | `full/tests/test-install-full.sh`: right tool, wrong-answer fallback, no openssl, `sha_of` on missing files, every slot read goes through it |
| Backup compressed by `gzip_fast`: GNU gzip from the light root through `chroot` (a stdin-to-stdout filter needs nothing mounted), the stock gzip without a light root; still checked with the stock `gunzip`, the tool a restore uses | about 2.8 min when a backup is kept | same suite: light root used, fallback, the result decompresses to the input |
| The root_b backup becomes a choice (owner decision B, section 4.1) | about 7 min on a fresh tablet (the default skip); about 2 min against the faster backup | tablet suite: `--backup skip` plan text and plan id, refused values, `backup_skippable` only for a reMarkable release; host suite `t_full`: `--yes` skips on a reMarkable root_b, `OMK_BACKUP=keep` keeps |
| One repo listing (`pacman -Slq`, `pacman -Sg`) instead of a `pacman -Si` per name in `rootfs/setup-chroot.sh` (`sort_wanted`) and `apps/defaults/install.sh` (`repo_targets`); `-Si` and `-Slq` both match names exactly, so the sorting is unchanged | about 1.3 min | `tools/tests/test-install-speed.sh`: same sorting as the per-name checks (packages, groups, missing, provided, [omarchy] rows from [omarchy] only), no `-Si` call |
| The host installer shows both install methods with their estimated times before it starts | | host suite `t_full` |

Expected new totals (estimate: the measured 2265 s minus the savings above): a fresh full install with the backup skipped about 25.5 min (keeping the backup about 27.5 min); with light mode already installed about 11 to 12 min. Measured on 2026-12-28 (section 8): 28.8 min from a plain reMarkable tablet with the backup skipped (light mode took 15.9 of them, a little more than the 15.0 of the day before, so the saving landed in the full-mode part: 12.9 min against 22.8), and the image method 15.3 min.

## 4. Owner decisions (2026-12-27)

### 4.1 The root_b backup is a question (implemented)

A backup of the spare slot is not strictly needed: the reMarkable OS stays on the running slot, and the uninstaller rebuilds the spare slot from it (`install-full.sh uninstall --from running`: a copy of the running slot, compared by sha256, then the vendor's os-release and kernel checked read-only), which is also what reMarkable's own updater writes there. The installer explains this and offers an exact copy for users who want precisely the old release back.

- Host (`host/full.sh`, `omk_full_backup_choice`): after the plan, when it says `target_holds=stock`, the installer explains and asks "Keep an exact copy of root_b first? [y/N]". No, an empty answer and `--yes` skip. `OMK_BACKUP=keep|skip` answers for scripts. Any other content (an earlier omarkable, unknown) is backed up without a question.
- Tablet (`full/install-full.sh install --backup keep|skip`, default keep): the choice is in the plan text, so it is bound into the plan id. At install time `backup_skippable` mounts the slot read-only (ro,noload) and skips only when it holds a reMarkable release; anything else is backed up although skip was asked, with a line saying so.

### 4.2 Two install methods (built: docs/images.md has the tooling, the format and the installer side)

The installer offers two methods, each with its estimated time:

1. **Download the base image (the default once it exists).** The installer reads the server's signed index, picks the latest image published there (the highest version on the chosen channel that is compatible with the tablet's reMarkable OS; any version may have an image, 1.1.3 as well as 1.1), downloads it, verifies the signature, sha256 and size, writes it, and then the tablet runs the normal `omarkable update` and Omarchy's package update to get current (only when it has internet; a failed update is not fatal). The pull URL is configurable (default: omarkable's two mirror servers, URLs to come).
2. **Install on the tablet.** Today's path (28.8 min measured on 2026-12-28 after this version's changes, 37.8 min before).

Building the system on the user's computer was considered and dropped (owner, 16:05): macOS cannot run pacman or the package hooks natively, and the variety of Mac and Linux setups makes it fragile.

Estimate for method 1 (from the measurements; to be confirmed): the computer downloads about 2 GB (slot image and data apps, compressed; estimate) in under a minute on a fast link (the 829 MB tarball took 14 s); the cable carries it at about 30 MB/s (about 70 s), streamed into decompression and the slot write; read-back check about 17 s with the fast hash; per-device steps and the home about 1 min; launcher, switch and first start about 1 min. Total about 5 to 6 min, plus the update (minutes, depending on how old the image is). Measured on 2026-12-28 (section 8): 15.3 min, because the image is a tar that the tablet unpacks into its encrypted home and builds the slot image from (`mke2fs -d`), and the copy runs at 9 MB/s, not 30: the direct slot write of section 6 item 5 is what reaches the floor. The floor on this hardware: writing 4 GiB to the eMMC (about 27 s at an estimated 150 MB/s; the measured write in the install was about 55 s including reading the source) and reading it back (17 s at the measured 247 MB/s), so under a minute for the slot itself; the cable sets the rest.

Publishing uses our own tool: build the image on the build VM, sign the index, push over rsync or plain ssh (one plain command per call) to targets named in a private config outside the repo (host, path, user, key per target). Forks use the same tool to push to their own servers and point their installer's pull list at them; the index signature key is theirs to replace, so a mirror cannot swap images.

Hosting (owner, 16:20): our mirror servers host only omarkable's own files (the base images and their sha256 and signature files), never a mirror of Omarchy or Arch Linux ARM packages; upstream's own servers stay the package source for updates. Every upload goes in a pair to two mirror servers (their names, credentials and SSH keys live in the private config, never in the repo). The publish tool pushes each artifact to both, reads back the sha256 on both, and only then updates the signed index on both. The installer's pull list names both mirrors: it tries one and falls back to the other, and both serve the same signed index.

Per-device material is never in the image: SSH host keys, machine-id, the pacman keyring (its master key), Wi-Fi, authorized_keys, the PIN and settings are generated or copied on the tablet at install, exactly as the stage path does today (Wi-Fi from the stock NetworkManager keyfiles to iwd, the host key pinned by the computer). reMarkable's own files are not in the image either: the kernel modules, firmware, waveforms, the display runtime and the stock kernel kept as the way back are copied from the running reMarkable slot on the tablet, as `prepare` does now (`do_copy_stock`, `do_collect_vendor`, the stock manifest), because omarkable may not redistribute them (`tools/check-no-vendor-files.sh`).

### 4.3 Licensing and publishing notes for the image

- GPL and other copyleft packages (the kernel, coreutils, bash, and most of the base): a binary image must come with the corresponding source or a written offer (GPLv2 section 3). Arch Linux ARM's mirrors drop old package versions, so their sources cannot be pointed to later. Two ways: sources next to each image (omarkable's repo at the tag, omarkable-kernel at its tag, and the PKGBUILDs plus upstream source archives of every package in the image; estimate several GB per image), or a written offer valid for three years. Since the mirrors host only omarkable's own files, the written offer (with the sources kept by us, off the mirrors, ready to hand out) fits that decision; storing the source bundles on the mirrors would need the owner's yes. OPEN for the owner.
- Names: describe the image as "omarkable, based on Arch Linux ARM and Omarchy, for the reMarkable Paper Pro". It must not be called Arch Linux or Omarchy (os-release already says `ID=omarkable`), and the README names the projects without implying their endorsement; reMarkable is named only to say which tablet it is for.
- Size and hosting: the slot image uses about 2.4 GB of 4 GiB and the data apps about 2.4 GB; compressed together about 2 GB per published version (estimate). Keep the last few images per channel.

## 5. Ranked plan

| # | Step | Saves | Risk | Status |
|---|---|---:|---|---|
| 1 | Base image download (4.2) | about 20 min against the improved on-tablet path | medium (new tooling, signing, licensing) | owner decided; follow-up lane |
| 2 | Fast SHA-256 | about 5.3 min | low | done |
| 3 | Optional backup, skipped by default on a reMarkable slot | about 7 min | low (the uninstaller's running-slot path exists and is tested) | done |
| 4 | GNU gzip for a kept backup | about 2.8 min when kept | low | done |
| 5 | One repo listing instead of per-name pacman lookups | about 1.3 min | low | done |
| 6 | LazyVim prewarm in the background after the install, or on first use | about 2.4 min | low; the first editor start may wait | product choice, follow-up |
| 7 | Stream the tarball into extraction while its MD5 is computed (rename only after a match) | about 1 min | low to medium | follow-up |
| 8 | Build the image without the stage copy (slim in place, or mke2fs from a tree of hard links) | about 2 min | medium | follow-up |
| 9 | Write only the image's used blocks and verify those ranges | about 0.5 min | medium | follow-up |

## 6. Interfaces for the follow-up lane (image tooling)

1. **Build** `tools/image/build.sh VERSION CHANNEL` on the build VM (nice, at most -j4): an aarch64 build of the same light install (setup-chroot and the apps) in an arm64 chroot (qemu-user binfmt on the VM, or an arm64 runner), then prepare's device-independent steps, then `mke2fs -d` with fixed UUID, hash seed and timestamps (`SOURCE_DATE_EPOCH`) so a rebuild gives the same bytes. Outputs: `omarkable-base-VERSION.img.zst`, `omarkable-data-apps-VERSION.tar.zst`, the source bundle, and a build record. Must leave out: SSH host keys, machine-id (empty), `/etc/pacman.d/gnupg`, iwd networks, authorized_keys, omarkable state and settings, logs, caches, and every reMarkable file.
2. **Index** `index.json` plus a detached signature `index.json.sig` (signify, minisign or `ssh-keygen -Y sign`; the public key pinned in the repo, replaceable by forks). One entry per image: `version`, `channel`, `file`, `sha256`, `size`, `data_apps` (`file`, `sha256`, `size`), `min_remarkable_os`, `tested_remarkable_os` (list), `kernel` (tag and sha256), `built_utc`, `sources` (URL of the source bundle or the written offer). Top level: `format`, `signed_utc`.
3. **Publish** `tools/image/publish.sh` with a private config outside the repo listing one or more targets (per target: name, host, path, user, key; ours: the two mirror servers) over rsync or plain ssh. For each artifact: upload to every target under a temporary name, read the sha256 back on every target, rename into place; only when every target holds every artifact with the right sha256, upload the signed index to every target and rename it into place last. A target that fails stops the run before any index changes (no mirror ever lists an image another lacks).
4. **Pull** config in the repo (`OMK_IMAGE_MIRRORS`, an ordered list of index URLs, default the two mirror servers, URLs to come; `OMK_IMAGE_CHANNEL`, default stable; the public key path), overridable by environment for forks and tests. The host tries the mirrors in order and falls back to the next on any download, signature or sha256 failure. It picks the highest version on the channel whose `min_remarkable_os` is at or below the tablet's version and whose tested list contains it (otherwise `--allow-untested-os`), verifies signature, size and sha256, and caches under `~/.cache/omarkable/images`.
5. **Tablet** `install-full.sh install --image FILE` (or a stream with the sha256 given): the same checks as today (inactive slot only, typed FULL, plan id, the backup choice), the write and read-back against the index's sha256, then a personalize step on the written slot mounted read-write before the first start: the reMarkable pieces from the running slot, a new SSH host key (pinned by the host), empty machine-id, authorized_keys, Wi-Fi from the NetworkManager keyfiles, the pacman keyring initialised, then the existing tree check. Data apps go to the data partition as the storage step does now. Light mode is not needed for this method.
6. **After the first start**: `omarkable update` and Omarchy's update, only with internet, never fatal.

## 6b. What the image lane built (docs/images.md)

- `tools/image/build.sh` (from scratch on a Linux build host), `tools/image/audit.sh` (run on every build), `tools/image/index.sh` (the signed index: plain text, `ssh-keygen -Y sign`, namespace `omarkable-image`, the public key in `host/image-signers`), `tools/image/publish.sh` (every target, read back, then the index).
- The image is a tar of the base tree rather than an ext4 image: the stock kernel has no loop device, so the tablet unpacks it into the stage, adds its own pieces and builds the slot image with the tested path (`prepare --from-image`, then the unchanged plan, FULL, install and switch). Section 6 item 5's direct write is a follow-up.
- The host installer's `--method image|tablet` (default image when a mirror answers with a good signature and an image for the tablet's OS); `host/image-mirrors.conf` lists the mirrors (the mirror URLs are still to come, so the tablet method runs until then).

## 7. Not done here

- Steps 1 and 6 to 9 of the ranked plan.

## 8. Measured on 2026-12-28: both methods

The test tablet (reMarkable OS 3.29.1.0, battery charging, Wi-Fi with internet) after `./uninstall-omarchy.sh --all`, a fresh clone on the Mac over the USB cable, typed answers as a user gives them (the backup of the spare slot skipped, the installer's default). Seconds from the transcript's timestamps.

| Run | Exit | Total |
|---|---|---:|
| `./uninstall-omarchy.sh --all` from full mode, writing back a kept backup of root_b | 0 | 203 s |
| `./uninstall-omarchy.sh --all` from full mode, no backup (root_b copied from root_a) | 0 | 186 s |
| `./install-omarchy-full.sh`, image method (the default), image already in `~/.cache/omarkable/images` | 0 | 915 s (15.3 min) |
| the same, cold cache: the download of the 1809 MB image from the first mirror and its check | | +60 s |
| `./install-omarchy-full.sh --method tablet`, Arch Linux ARM tarball already in the cache | 0 | 1728 s (28.8 min) |

Image method (run 4, v1.0.697-d34a852 installing image v1.0.605-eab0acd):

| Phase | Seconds |
|---|---:|
| Checks, method question, OFF | 3 |
| omarkable files and kernel to the tablet | 10 |
| Image to the tablet and its sha256 there (9 MB/s into the encrypted home) | 197 |
| prepare --from-image: unpack (BusyBox gunzip and tar) | 165 |
| capabilities (not storable on /home, noted) and owners from the packages' mtree | 9 |
| stock pieces, display runtime, machine-id, keys, host key, Wi-Fi | 4 |
| pacman keyring, stock manifest, omarkable's kernel | 38 |
| tree check, `mke2fs -d`, e2fsck, sha256 of the slot image | about 150 |
| plan, backup question, FULL | 7 |
| install: the backup check (skipped), `dd` write, read-back sha256, tree check | 140 |
| storage: home and data apps to the data partition | about 105 |
| launcher on root_a | 25 |
| switch, restart, full mode answers (20 s after the restart), boot ack | 54 |
| after the install: `omarkable update --yes` (by hand, deploy key) | 32 |
| first start: the wizard tapped through | about 70 |

Image method, second timing (v1.0.746-910e320 installing image v1.0.736-29b56bd of 1409 MB, 2026-12-28 13:08 to 13:24 EST, the image in `~/.cache/omarkable/images` through a local signed index; it came from the build board in 57 s, a stand-in for the mirror download):

| Phase | Seconds |
|---|---:|
| `./uninstall-omarchy.sh --all` before it (restart 31, root_b copied from root_a 101, REMOVE DATA 7, light mode 24) | 213 |
| Checks, method question, OFF | 4 |
| omarkable files and kernel to the tablet | 11 |
| Image to the tablet and its sha256 there (9.7 MB/s) | 145 |
| prepare --from-image: unpack | 117 |
| capabilities and owners (22 package files checked, nothing to repair) | 9 |
| data apps out of the stage, stock pieces, display runtime, machine-id, keys, host key, Wi-Fi | 12 |
| pacman keyring, stock manifest, omarkable's kernel | 43 |
| tree check, `mke2fs -d`, e2fsck, sha256 of the slot image | 119 |
| plan, backup question, FULL | 8 |
| install: `dd` write, read-back sha256, tree check | 144 |
| storage: home and data apps to the data partition | 88 |
| launcher on root_a | 10 |
| switch, restart, full mode answers (22 s after the restart), boot ack | 55 |
| start acknowledged | 776 (12.9 min) |
| after it, online: `omarkable update` (refused: the repository was still private then) | 1 |
| after it: Omarchy's update | 63 |
| after it: `omarkable-left-out` (1Password, 1password-cli, Claude Code from `[omarchy]`, onto the data partition) | 117 |
| installer exit 0 | 957 (16.0 min) |
| first start: the wizard by keyboard (PIN twice, layout, hand, time zone; Mac style preselected) | 64 |
| `omarkable update --yes` to v1.0.746 (deploy key) | 37 |

The installer's estimate for this image was about 16 minutes (12 minutes on the tablet plus the download at 10 MB/s and the copy at 9 MB/s); `omk_image_minutes` now counts 11 (10.5 measured), which gives 15.

Image method, third timing, from the public v1.0.3 after the clean wipe's real run (v1.0.801-59b9b5c installing image v1.0.764-04ce08b of 1409 MB from the public mirror, 2026-12-28 22:45 to 23:21 EST; [recovery.md](recovery.md) section 13.5). The first attempt stopped at the new `~/.ssh/config` question (the script answering for the tester had no rule for it) after the download and the copy; the rerun found the image on the computer and on the tablet:

| Phase | Seconds |
|---|---:|
| Download from the mirror and its check (cold cache, about 2.6 MB/s) | 538 |
| Image to the tablet and its sha256 there (9.3 MB/s) | 152 |
| Rerun: checks, method question, OFF | 4 |
| Rerun: omarkable files and kernel, the image already on the tablet (checked) | 38 |
| prepare --from-image (the `~/.ssh/config` and owner-key questions included) | 311 |
| plan, backup question, FULL | 8 |
| install: `dd` write, read-back sha256, tree check | 154 |
| storage: home and data apps to the data partition | 88 |
| launcher on root_a | 10 |
| switch, restart, full mode answers (18 s after the restart), boot ack | 57 |
| start acknowledged (rerun) | 671 (11.2 min) |
| after it: `omarkable update` to v1.0.801 (the public channel) | 31 |
| after it: Omarchy's update | 94 |
| after it: `omarkable-left-out` | 95 |
| installer exit 0 (rerun) | 890 (14.8 min) |
| first start: the wizard by keyboard (PIN twice, layout, hand, time zone; Mac style preselected) | 89 |

One run from a cold cache, composed from the two measured attempts: the download and the copy (690 s) plus the rerun from the prepare on (848 s), about 1538 s (25.6 min).

On-tablet method (v1.0.697-d34a852):

| Phase | Seconds |
|---|---:|
| Checks | 2 |
| Light mode: tarball copy, extraction, packages, apps, the off-screen test | 955 |
| omarkable files and kernel | 12 |
| prepare (stage copy, slot image) | 405 |
| plan, backup question, FULL | 13 |
| install (backup check, write, read-back, tree check) | 159 |
| storage | 119 |
| launcher | 10 |
| switch, restart, full mode answers (19 s after the restart), boot ack | 57 |

What the image method still spends, and the next savings: the copy to the tablet (197 s; a stream into the unpack, hashed with the stock openssl instead of BusyBox sha256sum, would take about 70 s at the cable's 30 MB/s), the unpack plus `mke2fs -d` (about 5 min; the direct slot image of docs/images.md section 2 removes both), and the data apps written twice (out of the stage, then to the data partition).

## 9. The download's speed in the installer's output (2026-12-28)

The image download now reports itself: its ok line carries the size, the time and the rate (`ok: downloaded and checked omarkable-base-...tar.gz (1409 MB in 36 s, 39.1 MB/s; sha256 and size from the signed index)`), timed around the curl alone (the sha256 check after it is not counted; a resumed download counts only the bytes it fetched). A download of 100 MB or more that ran under 10 MB/s (`OMK_IMAGE_SLOW_MBPS`) adds one line: `warning: the download ran at 2.6 MB/s, much slower than usual; check your network`. The download itself is unchanged: one connection, the same sha256 and size checks against the signed index, the same mirror fallback.

Why: a timed reinstall on 2026-12-28 (22:42 to 22:51 EST, a MacBook on 10 Gbit/s Ethernet, IPv4) took 538 s for the 1409 MB image (2.6 MB/s), and the old ok line gave no hint of it. The same file from the same mirror an hour later took 36.4 s on one connection (38.7 MB/s, sha256 matching the signed index), and 100 MB ranges ran at 44 to 47 MB/s from either mirror and GitHub. The slow run was a passing network problem on the computer's side, not the mirror or the installer: with the speed in the output, the next one is visible at once instead of hiding inside the method's total.

## 10. The first minutes after the first start (2026-12-29)

Measured on the test tablet after a fresh install of 1.0.1290 (reMarkable OS 3.29.1.0, the on-tablet method, full mode with the stock kernel setting defaults): the install itself is done, but the tablet keeps working for several minutes after its first start, and it feels slower meanwhile.

| When | Load average (1 min) | Memory available | What runs |
| --- | --- | --- | --- |
| first minute after the first start | about 17 | 242 MiB | LazyVim compiles its Tree-sitter parsers (`cc1`, one per language), and the theme makes the background pictures of every theme (`omarkable-theme backgrounds prebuild`: `rsvg-convert` and the image loaders) |
| 7 minutes later | settled | 774 MiB | both finished |

What a user sees meanwhile: apps open slower, and Settings > General's Style row still showed its `Reading...` placeholder 8 seconds after Settings opened. Nothing needs to be done; it is one-time work that later starts do not repeat. The light install's own picture prebuild is stopped before the install ends (it held light mode's chroot; `omk-chroot.sh umount`), so it runs again at the first session start.

Follow-ups (not done here): let the first start say that it is finishing its setup while this runs, and measure whether the Tree-sitter compiles can move into the image build (the on-tablet build or the base image) so the first start skips them.
