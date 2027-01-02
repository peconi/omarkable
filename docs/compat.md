# Compatibility with reMarkable OS releases

Owner: which reMarkable OS releases omarkable runs on, and how a new release is checked (`full/install-full.sh` stock checks, `host/device.sh` `omk_check_os`, `host/full.sh` `omk_kernel_match_tablet`, `tools/compat/`). Labels: VERIFIED (run on a tablet), CHECKED (read from reMarkable's update files on the build host), DESIGN (built and tested off the tablet, not yet run on one).

## The rule: capabilities, not version numbers

omarkable depends on a handful of facts on the reMarkable side, not on a version number. The installers read those facts on the tablet and refuse only when one is missing, naming it:

| Dependency | Who needs it | Checked where | Refused when |
| --- | --- | --- | --- |
| The display engine `/usr/lib/plugins/scenegraph/libqsgepaper.so`: `EPFramebuffer::instance` and a `swapBuffers` overload the bridge knows (ABI 3: `QRect, EPScreenMode, flags`, OS 3.29; ABI 4: with `EPContentType`, OS 3.27) | light and full mode (the panel bridge) | on the tablet: `host/remote/probe.sh` (`engine_abi=`), `install-full.sh` (`stock_engine_abi=`); the bridge itself detects the overload at run time | the engine lacks one of them |
| The running kernel with its module tree `/lib/modules/<release>` | full mode with reMarkable's kernel (copied as one set with the firmware) | `install-full.sh` | the module tree is missing |
| FIT configurations named `conf-freescale_ferrari-rev-<rev>.dtb` in `/boot/fitImage` | full mode (the slot's U-Boot starts that name) | `install-full.sh` | none is there |
| The updater's A/B target selection (`stable,copy1` / `stable,copy2` in `/usr/lib/swupdate/conf.d/09-swupdate-args`) | full mode (switch, auto-update handling) | `install-full.sh` | it changed |
| omarkable's own kernel: built from reMarkable's source of one stock kernel (`full/kernel-pin.env` `OMK_KERNEL_STOCK_RELEASE`) | full mode with `--kernel omarkable` (the default) | `host/full.sh`, `install-full.sh` | the tablet runs another stock kernel: the host installer then uses reMarkable's own kernel, or stops when `--kernel omarkable` was asked for by name |

Tested on a tablet: 3.29.1.0 (production) and 3.30.0.121 (beta). omarkable works on any reMarkable OS release that has what full mode needs. The host installer's tested list (`OMK_SUPPORTED_OS_VERSIONS` in `host/device.sh`, used by the light and the full install) holds 3.29.1.0 and 3.30.0.121, so on every other release it warns once and asks `Continue? [Y/n]` (Enter goes on, `n` stops before anything is written with exit code 7, `--yes` or `--allow-untested-os` answer yes); only a missing capability refuses.

A release listed in `full/stock-bases.txt` was reviewed and started on a tablet (`stock_base=reviewed`). Any other release that has every capability is installed with `stock_base=unreviewed ...` in the plan, which says it was not yet started on a tablet; a full-mode start that fails returns to the reMarkable by itself (the armed start counter, [full-mode.md](full-mode.md) section 2). The base image's `tested_remarkable_os` list is reported, not enforced: the image carries nothing of the reMarkable release (its `min_remarkable_os` still holds).

Tests: `full/tests/test-install-full.sh` (cases 9 to 9g), `tests/host/run.sh t_refusals` (`untested-os-capable`, `untested-os-unread`, `untested-os-full`, `refuse-untested-os-engine`) and `t_full` (`full-newer-release-kernel`), `tools/compat/tests/test_stock_compat.py` (`OneListOfEntryPoints`: the installer, the probe and the bridge name the same symbols).

## Checking a new release off the tablet (`tools/compat/`)

On the arm64 build host (the FireFly, `ssh omk-build-arm`), where reMarkable's files stay:

```sh
tools/compat/fetch-stock.sh 3.30.0.121 beta          # download, reMarkable's signature, extract to ~/stock/3.30.0.121
bash tools/compat/newrel-checks.sh 3.30.0.121 3.29.1.0  # the offline checks the watcher runs (below)
python3 tools/compat/stock-compat.py --old ~/stock/3.29.1.0 --new ~/stock/3.30.0.121 --bases-row
```

`stock-compat.py` diffs every stock dependency and gives each a verdict: `same`, `compatible` (changed, and a named rule says omarkable keeps working), `device` (only a tablet can settle it), `work` (omarkable work first), `unknown` (a tool or file could not be read; never a pass). It exits 0 only when everything is `same` or `compatible` (`COMPAT_RESULT=PASS`). The checks: os-release, the kernel (release, fitImage, Linux version), the device trees inside the fitImage (the model `reMarkable Ferrari`), modules, firmware, the display engine (the bridge's symbols read from `bridge/src/engine.c`, the swapBuffers ABI, EPFramebuffer symbols added or gone, NEEDED libraries, Qt), the stock units light and full mode touch and their drop-ins, the A/B update flow (the swupdate arguments, the SWU's update scripts, `sw-description`'s targets, the lpgpr attributes named), the bootloader (U-Boot in `imx-boot`), the keystore (homekey, OP-TEE images and TAs), the installer's stock tools, the root's ext4 features against `OMK_EXT4_FEATURE_LINE`, waveforms, xochitl's `AutoUpdate` key and the SRK table. `--bases-row` prints the `full/stock-bases.txt` row for the new release, added once it has started on a tablet.

## Where reMarkable publishes releases (CHECKED 2027-01-01)

The stock updater on the Paper Pro is xochitl's `omahaupdate` module: it asks reMarkable's Omaha server (`https://updates.cloud.remarkable.engineering/service/update2`, which answers) with the device's own identity, and the beta program is an account setting enrolled through the cloud (`/settings/v1/beta`, `releasechannel`, "Set update channel to beta"). That server cannot be asked for "every release" without a device's identity and enrollment. reMarkable also puts every signed ferrari update file in its public bucket `https://remarkable-software.s3.us-east-2.amazonaws.com` (the files codexctl downloads; codexctl's own list lagged by weeks in December 2026), and the bucket holds the beta builds too (45 ferrari betas, 3.2x to 3.30.0.121, on 2027-01-01). Its ferrari keys, one channel each:

| Key | Channel | On 2027-01-01 |
|---|---|---|
| `remarkable-production-image-V-ferrari-public.swu` | `production` | 3.19.0.82 .. 3.29.1.0 |
| `beta/remarkable-production-image-V-ferrari-public.swu` | `beta` | up to 3.30.0.121 |
| `remarkable-ct-prototype-image-V-ferrari-public.swu` | `ct-prototype` | 3.14.1.10 .. 3.16.2.3 (dormant) |

`tools/compat/rm-releases.py` reads the bucket (S3 list-objects-v2 with its ETag and size per key) and names any other folder or image line as a channel of its own (`FOLDER/production`, `FOLDER/LINE`, `LINE`), so a new channel is watched without a code change; a ferrari key of another shape is printed as `UNKNOWN`. An HTTP 4xx, an answer that is not a bucket listing, or a listing with no ferrari production release at all means the endpoint changed (exit 5); a network failure, after 3 tries, exits 4. Tests: `python3 tools/compat/tests/test_rm_releases.py`.

## The watcher (installed on the build host; every 2 hours since 2027-01-01)

Goal (owner, 2027-01-01): omarkable compatible with every new reMarkable release within 24 hours, betas included. `tools/compat/watch-stock.sh` runs every 2 hours on the build host. For the newest release of every channel that is newer than the newest release in `full/stock-bases.txt` and that channel has not reported before, it:

1. fetches it (`fetch-stock.sh VERSION CHANNEL`: reMarkable's signature with the swupdate key of the newest extracted release, every payload hash, the extraction);
2. runs `stock-compat.py` against the supported release;
3. runs `tools/compat/newrel-checks.sh VERSION BASE`, the offline checks on the new root: `capability` (host/remote/probe.sh's display-engine read, `engine_abi` 3 or 4 is what the host installer accepts), `kernel` (install-full.sh `plan` on a fake tablet root made from the release's os-release, kernel release, fitImage, display engine and swupdate arguments: the kernel full mode picks and that nothing blocks), `bootloader` (reMarkable's `imx-boot`: inside the 3,111,936-byte window, `update-bootloader.sh` unchanged, and its sha256 in `full/lib/imx-boot.sha256`; a new imx-boot is a finding that prints the pin row to add), `rootfs` (the root's ext4 superblock, no label, its mkfs time and UUID in `full/lib/remarkable-rootfs.list`: the uninstaller knows an older backup of the slot as this release's only by that row, so a new release is a finding that prints the row to add; review bootcheck7 L4), `keystore` (the passcode path: `/usr/sbin/homekey` still answers "Error retrieving PIN", which makes omarkable-storage show the passcode pad, and tee-supplicant is there) and `busybox` (`tools/test-busybox.sh --local VERSION`: the reMarkable-side shell under the release's own BusyBox, about 3 minutes);
4. looks for reMarkable's kernel source for it (branch `rmpp_<kernel>_v<major.minor>.x` of github.com/reMarkable/linux-imx-rm; with `OMK_WATCH_KERNEL_HOOK` set, runs that hook to build a candidate kernel);
5. writes `~/stock/watch/report-<version>.txt` (last line `RESULT=PASS|FINDINGS`) and prints one line:

```text
NEW reMarkable 3.30.0.125 (beta): FINDINGS; compat GAPS 6: kernel=work, ...; checks FINDINGS 1: bootloader; kernel source not published yet (~/stock/watch/report-3.30.0.125.txt)
NEW reMarkable 3.30.1.5 (production): PASS; every offline check passed against 3.29.1.0, supported with no change; after one device start: add its stock-bases row and run tools/image/release.sh add-tested-os 3.30.1.5 --execute (...)
```

A version already checked in one channel that shows up in another (a beta promoted to production) is reported once more without a download when the bucket lists the same file (ETag and size), with the earlier result; a different file under the same version is a FINDINGS line. A ferrari file of an unknown shape is a `NOTE:` line, once.

A release is tested on a tablet as soon as the watcher reports it (owner, 2027-01-01: test, fix and release the image and the on-tablet install as soon as reMarkable ships). After its first device start, two steps make it supported: its `full/stock-bases.txt` row (`stock-compat.py --bases-row`), and one command that adds it to the base image's tested list, so the installer takes the image on it without `--allow-untested-os`: `tools/image/release.sh add-tested-os VERSION --execute` (the mirrors' signed index changed and signed again, its GitHub copy replaced, the installer's pick checked; docs/publishing.md, "A new reMarkable release").

It prints nothing when nothing is new. Failures of the watch itself are said once: a network failure (the bucket or a download unreachable) from its 2nd run in a row, anything else (the endpoint changed, a signature or payload hash failure, a check without a result, no extracted baseline) at once; a `RECOVERED:` line follows once when a failure that was said clears. State: `~/stock/watch/seen.txt` (`CHANNEL VERSION RESULT`), `fails.txt`, `status.env` (`result=OK|FAIL`, `time=`, `detail=`). It always exits 0. Tests: `bash tools/compat/tests/test-watch-stock.sh`.

Schedule (the build host talks to nobody, the Mac reads it; the install details live in the project notes, `tools/compatwatch/README.md` of the omarkable project repo):

1. On the FireFly (Arch Linux ARM, cronie), user build's crontab:
   `17 */2 * * * nice -n 19 ionice -c 3 $HOME/stock/tools/watch-run.sh >> $HOME/stock/watch/cron.out 2>&1`
   `watch-run.sh` lives outside the checkout, because each run resets the checkout before it starts the watcher from it. It takes a run lock (flock on `~/stock/watch/run.lock`: an overlapping run logs `skip` and exits), rotates its logs past 1 MB, brings `~/stock/tools/omk-repo` (a clone of the private repository through a read-only deploy key) to `origin/main` (fetch with 3 tries, then `reset --hard`; on failure the check still runs on the copy it has, and `~/stock/watch/update.env` says FAIL with the reason and the failed runs in a row), then runs `tools/compat/watch-stock.sh`. Its `NEW`, `FAIL`, `NOTE` and `RECOVERED` lines are appended to `~/stock/watch/new.log` with a UTC stamp; everything else goes to `run.log`.
2. On the Mac, a Hermes no-agent cron job in the omarkable project thread, every 2 hours at :47 (30 minutes after each FireFly run). One `ssh omk-build-arm` reads `status.env`, `update.env` and `new.log`; it posts only a line it has not posted before, a watcher that has not run for 6 hours, a checkout that failed to update 2 runs in a row, or a build host unreachable 2 runs in a row, each once with one recovery line. A new release also wakes the parent at once: the project thread gets a turn (`wake-thread`) and the lane watcher's ready file `omk-newrm-ready` in the Mac's scratch folder is written, its first line `NEW REMARKABLE <version> <channel>: <PASS|FINDINGS>`, so the device test is dispatched. Inside quiet hours the post waits for the morning; the wake and the ready file do not (peconi-unattended-jobs: a project job reports to its thread, servers never message anyone).

## Release 3.30.0.121 (CHECKED 2026-12-31, the newest ferrari release; a beta)

From `stock-compat.py` against 3.29.1.0, run on the build host:

- Display engine: compatible. Every symbol the bridge resolves is there, swapBuffers ABI 3 as on 3.29.1.0, Qt 6.10.3 unchanged, no EPFramebuffer symbol added or gone. The library was rebuilt, so the refresh-mode values need one look at the panel.
- Kernel: reMarkable's kernel moves from 6.12.49 to 6.18.37; reMarkable has not published its source yet. omarkable's own kernel (omk8, 6.12.49) does not apply; full mode uses reMarkable's kernel on this release. The FIT configuration names are unchanged (the image node names changed, which U-Boot reaches through the configurations).
- Update flow: unchanged (the same swupdate arguments and update scripts, root_a and root_b, the same lpgpr attributes).
- Units: xochitl's drop-in gains `CoredumpFilter=0x11`, nothing light mode relies on.
- Bootloader: a new U-Boot build (2025.04-ge5f45eb01208); full mode keeps the slot's previous bootloader, which has to start the 6.18 kernel (device test; VERIFIED 2027-01-01, below).
- Keystore: homekey unchanged; the OP-TEE images in `/lib/firmware` changed (device test of full mode's home unlock; VERIFIED 2027-01-01 without a passcode, below).

On the tablet (VERIFIED 2027-01-01, a Paper Pro updated from 3.29.1.0 to 3.30.0.121 through its own updater, the private main of that day):

- Full install from the base image: `Continue? [Y/n]` (the engine check passed), the plan's `stock_base=unreviewed 3.30.0.121`, exit 0 in 871 s; 3.29's U-Boot in `mmcblk0boot0` starts reMarkable's 6.18.37 kernel in full mode, boot acknowledged.
- Without a reMarkable passcode: the data partition opens with 3.29's OP-TEE and 3.30's homekey (`OMK_STORAGE_STATE=data`), the output is full size (1234x925 logical), the first-run screens and the desktop fill the panel, the PIN lock unlocks.
- With a reMarkable passcode: on stock 3.30 the SSH host key lives in `/home/root/.dropbear` (`etc-dropbear.mount` is ordered after `home.mount`), and the home waits for the passcode, so over USB and Wi-Fi port 22 accepts but no SSH banner comes until the passcode is typed on the reMarkable's lock screen. Users unlock the reMarkable first, then connect.
- Full mode with a passcode: the first screen is the passcode pad at full size (`OMK_STORAGE_ASK=passcode`). systemd 259's `systemd-ask-password` needs `/run/systemd/ask-password` before it reads the keyring; `omarkable-storage` now creates it in the unlock's `/run` (merged 82ae2ed). The right passcode was refused on the tablet (2027-01-01, twice, each counted by the key store): the pad, the hand-over and homekey pass it byte for byte (checked with a recorder and a fake PKCS#11 module), but full mode on root_a starts through mmcblk0boot0, which still holds 3.29's imx-boot (U-Boot 2025.04-gcaca3f2591c5, OP-TEE 4.8 0f992e9626996f8e), while the reMarkable OS 3.30 starts through mmcblk0boot1 (U-Boot ge5f45eb01208, OP-TEE 4.8 0c61cd7129875b4e). The PKCS#11 TA is built into OP-TEE, and 3.30's stores the passcode in a way 3.29's cannot check. `omarkable-storage` now compares the running OP-TEE's revision with the reMarkable slot's `tee.elf` and, when they differ, hands no passcode to the key store; the first screen says the files are safe and how to fix it, with Skip (docs/storage.md section 4a). The fix: the installer copies the reMarkable OS's own `imx-boot` into full mode's boot partition after one question (default yes), for a pinned `imx-boot` only (docs/bootloader-align.md section 4a); with it the passcode opened the files on the tablet (bootalign2, 2027-01-01). Turning the passcode off in the reMarkable OS does not help: full mode's no-passcode login is refused too ("Error loading from keystore: Operation not permitted", 2027-01-01).
- Kernel: full mode on 3.30 runs reMarkable's 6.18.37 kernel until reMarkable publishes its source, so what lives in omarkable's kernel (charging while asleep, Bluetooth sleep, the USB drive, `omarkable-gpu`) is not on 3.30 yet.

## Older releases (CHECKED 2027-01-01, off the tablet)

The production releases before 3.29.1.0 that a tablet with automatic updates off may still run: 3.29.0.153, 3.28.0.172, 3.27.3.0, 3.27.1.0, 3.27.0.97 and 3.26.0.68, each fetched from reMarkable's bucket with `fetch-stock.sh` (signature and payload hashes checked) and compared with 3.29.1.0 by `stock-compat.py`. Older ones (3.20.0.92 to 3.25.1.1) were not checked. None of them has been started with omarkable on a tablet.

- Display engine: every entry point the bridge uses is there. 3.28.0.172 and 3.29.0.153 have the ABI 3 swapBuffers (Qt 6.10.3); 3.26.0.68 to 3.27.3.0 have ABI 4, with `EPContentType` (Qt 6.8.2), which the bridge detects and calls with the content type (checked with the bridge against a stand-in engine that has only that overload). The refresh modes (Pen, Mono, Animation, UI, Content, Sleep) and the ghost-control modes are named in the same order in all of them. The bridge needs glibc 2.34; these releases have 2.39 or newer.
- The installer: on each one it asks the untested-release `Continue? [Y/n]` with the display check passed. `install-full.sh plan`, run on a fake tablet built from each release's own os-release, kernel release, fitImage, display engine and updater arguments, accepts it (`stock_base=unreviewed`, every capability there, nothing written).
- Kernel: each release has its own 6.12.49 build, none the one omarkable's kernel was built beside, so full mode gets reMarkable's own kernel and the installer says so; `--kernel omarkable` is refused with the reason. What omarkable's kernel adds (charging while asleep, the USB drive, Wake on LAN's magic-packet filter, the Bluetooth recovery, FUSE) is not there. Updating the reMarkable to 3.29.1.0 before installing gets it.
- Boot: every fitImage has the configurations `conf-freescale_ferrari-rev-c` to `-f`, and every U-Boot from 3.26.0.68 to 3.30.0.121 starts `conf-freescale_ferrari-rev-%c` from `/boot/fitImage`. reMarkable's `update-bootloader.sh` is the same file in all of them: root_a's bootloader in `mmcblk0boot0`, root_b's in `mmcblk0boot1`, at 33 KiB, at most 3,111,936 bytes. The SRK table is the same.
- Home unlock: 3.29.0.153's homekey is 3.29.1.0's file; the older ones ask for the passcode the same way (`userpin`), so the unlock takes the same path: the passcode pad shows only when homekey asks for it.
- Base image: starting with 1.0.1355, the published base image has `min_remarkable_os=3.26.0.68`. After asking `Continue? [Y/n]`, the installer now uses the base image by default on these releases. Images before 1.0.1355 had `min_remarkable_os=3.29.1.0` and offered only the on-tablet method (about 29 minutes, about 14 with light mode already installed).

Tests: `tests/host/run.sh t_older_releases` (3.29.0.153, 3.28.0.172, 3.27.3.0; with `OMK_TEST_STOCK_DIR=DIR` it puts each release's real os-release and display engine from `DIR/VERSION/root` on the fake tablet).
