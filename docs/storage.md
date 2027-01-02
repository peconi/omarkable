# Storage: full mode's home and large apps on the reMarkable's data partition

Owner: full mode's storage (`full/lib/omk-storage.sh`, `full/overlay/usr/bin/omarkable-storage`, `full/overlay/etc/systemd/system/omarkable-storage.service`, `install-full.sh storage`). Labels: VERIFIED (read or run on the tablet, stock OS 3.29.1.0, full mode on omarkable's kernel `6.12.49-omarkable-3.29.1.0`), DESIGN (decided, built, not yet run on a tablet), UNKNOWN.

## 1. Why

Full mode's system lives in a 4 GiB root slot (`root_b`). Its session user's home lived there too, and grew: on 2026-12-25 the slot was 98 % full (118 MB free) with `/home/omk` at 746 MB, mostly the reMarkable sync's mirror of a real library (314 MB), its download cache and Brave's cache (334 MB in `~/.cache`) and Brave's profile (94 MB). The tablet has a 48.7 GB data partition (`mmcblk0p5`, the reMarkable's `/home`, 34 GB free) that full mode did not use. Now the home lives there.

## 2. What it does

- At every start, `omarkable-storage.service` (beside `omarkable-session.service`, which waits for it before it reads the home or starts any app and stops before it; [full-mode.md](full-mode.md) section 4a) opens the data partition with the reMarkable's own key, mounts it at `/run/omarkable/data` (`rw,nosuid,nodev,noatime`) and binds `omarkable/full-home/omk` to `/home/omk`, `omarkable/full-cache/pacman` to `/var/cache/pacman/pkg` and each large app in `omarkable/full-apps/` to its normal path (section 11). On the reMarkable side the same directory is `/home/omarkable/full-home/omk`. All of full mode's mounts are made by this one unit, so a later unlock step can be ordered before it.
- At shutdown it unmounts both binds and the partition and closes the mapping, so the reMarkable OS finds its home as it left it. A busy mount is left to systemd's final unmount, which kills what holds it first.
- `/etc/omarkable/storage.env` in the slot (`OMK_STORAGE=data`) switches it on; without the file the home stays in the slot (installs made before this feature).
- Nothing else on the data partition is written: not xochitl's notebooks (`root/.local/share/remarkable`), not light mode's root (`root/omarkable`), not the partition itself (never formatted, resized or checked from full mode; the reMarkable OS checks it with `fsck` at its next start, as it does at every start).

| On the data partition | Mode | Seen in full mode as |
| --- | --- | --- |
| `omarkable/.omarkable-data` | 0644 root | the marker: a directory without it is never written or removed |
| `omarkable/full-home/omk/` | 0700 omk | `/home/omk` |
| `omarkable/full-cache/pacman/` | 0755 root | `/var/cache/pacman/pkg` |
| `omarkable/full-drive/drive.img` | 0700 root (the folder) | the USB drive (Settings > USB > Drive, exFAT), mounted at `~/Drive` in Network mode ([usb.md](usb.md) section 6) |
| `omarkable/full-apps/<path>` | as the package made it (root) | `<path>`: `/opt/brave-bin`, `/opt/1Password`, ... (section 11) |

## 3. How full mode opens the data partition (VERIFIED)

The reMarkable OS opens it at every start with four units (`data.mount`, `tee-supplicant.service`, `keystore.service`, `homecryptor.service`, read on root_a): p1 is mounted at `/data` (`rw,sync,data=journal,journal_checksum`), `tee-supplicant` serves OP-TEE's secure storage from `/data/tee`, `homekey load` logs in to the OP-TEE PKCS#11 token `device-token`, reads the wrapped home key and loads it into the kernel keyring as the CAAM trusted key `homekey`, and `dmsetup create` maps p5 with `capi:xts(aes)-plain64 :32:trusted:homekey` (`homekey unload` then drops it from the keyring; dm-crypt keeps its own copy).

Full mode does exactly that, from the reMarkable slot mounted read-only, inside a private mount namespace (`unshare -m`, so every mount of the unlock vanishes with it):

1. Mount the reMarkable slot (the root slot this system did not start from) `ro,noload` at `/run/omarkable/storage-stock`, with fresh `proc`, `sys`, `devtmpfs` and two small tmpfs.
2. Mount p1 there exactly as the reMarkable's fstab does, and start the stock `tee-supplicant` in a chroot.
3. In one session keyring (`keyctl session`): the stock `homekey load`, then `dmsetup create omarkable-rmhome` with the reMarkable's own table, then `homekey unload`.
4. Stop the supplicant and unmount p1 and the slot (the namespace ends).

What it never runs: `keystore init` (it can initialize a token) and `homecryptor` (it encrypts a plain ext4 partition in place and can provision a new key). It refuses to touch p5 when `blkid` sees a plain filesystem on it (the reMarkable would encrypt that in place), and it mounts the mapping only when `blkid` reads `TYPE=ext4 LABEL=home` and `dumpe2fs` records no errors.

Each failed key login counts against the token (OP-TEE's PKCS#11 TA saves the counter before it checks the PIN and locks the token after 7 failures; `docs/encryption.md` section 4.2). So a failed unlock is recorded in `/var/lib/omarkable/storage/unlock-failed` and not tried again at the next start until `omarkable-storage retry`; every start of the reMarkable OS logs in successfully and resets the counter.

Read-only probe on the tablet in full mode (2026-12-25, before anything was written; p1 imaged to the computer first, sha256 `7d414b66...`):

| Check | Result |
| --- | --- |
| Kernel pieces | `/dev/tee0`, `/dev/teepriv0`, `trusted_caam_*` in `/proc/kallsyms`, `trusted.source=caam` on the command line, `optee: revision 4.8 (cb1f9310041b556d)` |
| Token list with the stock `pkcs11-tool` (no login) | slot 0 `device-token` and slot 1 `user-token`: `login required, rng, token initialized, PIN initialized, user PIN to be changed`; slot 2 uninitialized; no new TEE devices appear when the supplicant starts |
| `homekey load` | rc 0, `trusted: homekey` in the session keyring |
| `dmsetup create --readonly` with the reMarkable's table | `ACTIVE (READ-ONLY)`; `blkid`: `LABEL=home TYPE=ext4`; `dumpe2fs -h`: state clean, the stock feature set, 12756983 blocks, 9015448 free (34 GB), last mounted on `/home` |
| After the login | token flags unchanged (no `user PIN count low`) |
| Afterwards | `homekey` revoked in the keyring, no supplicant left, p1 mounted nowhere |

### 3.1 Time at start (VERIFIED, 2026-12-29)

The unit used to take about 6.1 s at every start (unit start to done, 6.09 s; `systemd-analyze blame` read 5.3 s on 2026-12-25), half of it fixed waits. Since v1.0.6 it takes 3.0 s (3.13, 3.02, 3.02 s in the measured runs; 3.0 s in all 7 starts with the change, and the unlock succeeded every time):

- The unlock goes on as soon as `tee-supplicant` holds `/dev/teepriv0` open (checked every 0.05 s, at most the old 2 s, then 0.2 s to settle) instead of a fixed 2 s: 2.01 s to 0.22 s in a trace.
- The cleanup waits for the supplicant's exit (at most the old 1 s) instead of a fixed `sleep 1`: 1.01 s to about 0.05 s.
- The check for a stray process of the unlock reads every process's root with one `ls -ln` instead of one `readlink` per process: 0.98 s to about 0.03 s.

Method: full mode on the USB cable with a PIN set, one `systemctl reboot` per run from the unlocked desktop (build v1.0.830-f224ed9, the code of private main dea4f33), the unit's times from systemd's own timestamps on the tablet's CLOCK_BOOTTIME; the traces ran the script under `set -x` with `$EPOCHREALTIME` (a copy, removed after the run). On its own this did not bring the lock screen sooner (the session's start is CPU-bound at that point); together with the lock screen's earlier start the restart command to the lock screen went from 28.50 s to 24.79 s, median of 3 ([hardware.md](hardware.md) section 5.4). Still in the 3.0 s: `homekey` and `dmsetup` 0.66 s and the app binds 0.74 s (one `mountpoint` check per entry); the unit itself starts about 4.5 s after the kernel (after `basic.target`).

## 4. When it cannot be opened (DESIGN, tested offline)

The start never hangs and never stops the desktop:

- Every step has a time limit (the whole unlock 60 s, `homekey load` 25 s, the service 150 s).
- On any failure (unlock refused or timed out, a wrong filesystem, recorded errors, no home on the data partition) the session gets a temporary home: a 256 MB tmpfs on `/home/omk`, seeded from `/etc/skel` and a few small config files (`/var/lib/omarkable/storage/skel`), with `STORAGE-NOT-MOUNTED.txt` saying why. The real home stays untouched wherever it is.
- A temporary home always has a sway file and a foot file that include omarkable's defaults, the same two lines `setup-chroot.sh` writes for every user. Before 2027-01-01 a temporary home without a saved copy (a new install whose first unlock failed, before `setup` had saved one) had no sway file: sway started on its own default config, without the output line of `/etc/omarkable/session.conf`, kept the headless default of 1280x720 (wlroots `backend/backend.c`) and the bridge drew that into the top-left corner of the panel. A user on reMarkable OS 3.30.0.121 reported exactly that ("the desktop drew only in the top-left quarter of the panel") together with the failed unlock of section 4a. The display engine was not the cause: its 3.30.0.121 build differs from 3.29.1.0's only in the build id and the debug-link checksum (24 bytes), and it allocates a fixed 1620x2160 buffer (stride 1632 pixels) in both; the panel nodes of the device trees (`display-info` 1620x2160, the cumulus panel timings) are the same.
- `/run/omarkable/storage.state` records `OMK_STORAGE_STATE=data|slot|fallback` and the reason; the bar shows "temp home" (below); `omarkable-storage status` explains.
- The session script runs `omarkable-storage ensure-home` before the desktop: if the service did not finish (killed by its time limit), it mounts the temporary home itself.

## 4a. A reMarkable Passcode (reMarkable OS 3.30 and Newer)

What the reMarkable does (VERIFIED by disassembly of stock 3.30.0.121 `homekey`, `pincode-rs`, `xochitl`, `libp11.so.3`, `libckteec.so.0.1.0`, `libsystemd-shared-259.so`, and `/usr/sbin/wait-for-home`, plus `qemu-aarch64` emulation of real `pincode-rs`, `homekey`, and `systemd-ask-password` 259.5 against a fake PKCS#11 library; device re-test pending):

- `homekey load` enumerates the key store's slots and asks for the user's passcode when slot 1 (`user-token`) is initialized and its PIN is not "to be changed". On 3.29.1.0 it is "to be changed", so `homekey` logs in with the built-in PIN `none` and asks nothing; a user on 3.30 with a passcode has the passcode set there.
- No cryptographic transformation is applied to the typed passcode before it reaches OP-TEE's PKCS#11 `user-token`. In `xochitl`, `PinKeyboard.qml` emits ASCII digits `'0'`..`'9'`, `PincodeDialog.qml` concatenates them, `PasscodeHandler::verifyCurrentPasscode` forwards the `QStringView` unchanged to `PincodeBackendCli::checkPincode`, which formats `"{}\n"` and pipes it to `/usr/bin/pincode-rs login` (and similarly `init` / `change`). `pincode-rs` strips the trailing newline (`line.pop()`) and passes the raw UTF-8 digit bytes verbatim to `C_Login` / `C_SetPIN` on `user-token` (verified under `qemu-aarch64`: `"123456\n"` sends 6 bytes `313233343536`). When `/run/systemd/ask-password/ask.*` exists, `pincode-rs login` caches those same raw bytes in root's user keyring (`KEY_SPEC_USER_KEYRING`, `@u`) as `user` key `userpin` (60 s timeout), and `xochitl` runs `/usr/sbin/wait-for-home`, which runs `touch /run/systemd/ask-password/` to wake `systemd-ask-password` and `systemctl start home.mount`.
- `homekey` (`0x1e40`) links `@u` into `@s` (`keyctl_link(-4, -3)`), runs `systemd-ask-password --accept-cached --keyname=userpin --id=homekey --timeout=0`, strips the trailing newline, revokes `userpin` from `@u`, and calls `PKCS11_login` (`libp11.so.3`) -> `C_Login` (`libckteec.so.0.1.0`) with those exact raw bytes.
- Why the earlier keyring-only handoff failed on the tablet: in systemd 259.5 (`libsystemd-shared-259.so`), `ask_password_auto` (`0xb6120`) delegates to `ask_password_agent` (`0xb5410`) when stdin is not a tty and `--no-agent` is absent. `ask_password_agent` calls `open_mkdir_at_full("/run/systemd/ask-password/")` (`0xb560c`) BEFORE calling `ask_password_keyring` (`0xb5630`). Because the unlock namespace mounts a fresh empty `tmpfs` at `$m/run`, `/run/systemd` does not exist, so `open_mkdir_at_full` fails immediately with `ENOENT` ("Failed to open directory '/run/systemd/ask-password/'") before ever checking `@s` or `@u`. Earlier arm64 host tests missed this because `/run/systemd` already existed on the host. Conversely, once `/run/systemd/ask-password` exists, `ask_password_agent` checks `@s` and `@u` (via `homekey`'s `keyctl_link(@u, @s)`) BEFORE waiting for an agent, so any stale `userpin` key left in `@u` would be read instead of the agent's reply and spend one of the token's 7 tries.

- The key store checks a passcode only inside the OP-TEE build that stored it (tablet, 2027-01-01). The PKCS#11 TA is an early TA built into OP-TEE (`CFG_IN_TREE_EARLY_TAS pkcs11/fd02c9da-...`, no `/lib/optee_armtz` in either root), and OP-TEE comes with imx-boot from the eMMC boot partition the tablet starts through. A reMarkable update writes its imx-boot only into the updated slot's boot partition, so full mode on the other slot keeps the older one: on the test tablet full mode (root_a, `mmcblk0boot0`) ran 3.29's OP-TEE 4.8 `0f992e9626996f8e` and the reMarkable OS 3.30 (root_b, `mmcblk0boot1`) ran `0c61cd7129875b4e`, whose TA adds PBKDF2 key derivation and marks the user token with a flag 3.29's does not know (`0x10000000`). The right passcode, delivered byte for byte, was refused and counted as wrong.

What full mode does (`full/overlay/usr/bin/omarkable-storage`, tests in `full/tests/test-storage.sh`):

- Before any passcode reaches the key store, `omarkable-storage` compares the running OP-TEE's revision id (`/sys/class/tee/tee0/revision`, else the kernel's `optee: revision` line) with the reMarkable slot's `/usr/lib/firmware/tee.elf`, which names its own. Only when the slot's image names the running one is a passcode handed over; otherwise (another build, or either side unknown) `unlock` exits 8 before `homekey` runs (no try spent), the state says `OMK_STORAGE_PASSCODE_CHECK=unavailable` with the reason "a passcode was set, so full mode's older bootloader can't unlock the data partition. Your files are safe and untouched and still open in reMarkable OS. Rerun the installer on your computer to copy the reMarkable OS bootloader, or run install-full.sh bootloader align in reMarkable OS. Your home folder is temporary.", and the first screen shows it in short (section 4a.1) with Skip instead of the pad. At a start without a passcode the same check runs when `homekey` asks.
- Turning the passcode off in the reMarkable OS does not help (tablet, 2027-01-01, 3.30.0.121): the user token keeps 3.30's flag `0x10000000` after the passcode is turned off, `homekey` then logs in with the built-in PIN without asking, and 3.29's OP-TEE refuses it ("Error loading from keystore: Operation not permitted", "failed to log in to token"; one login counted). Since then full mode no longer tries that login: see the next bullet. So on a release whose OP-TEE differs from full mode's, once a passcode has been set, full mode cannot open the files until it starts through the reMarkable OS's own bootloader ([bootloader-align.md](bootloader-align.md), being tested). The files are untouched either way and the reMarkable OS opens them as usual.
- At every start (no passcode given) on another OP-TEE than the slot's (or either side unknown), `omarkable-storage` reads the user token's flags first, without a login: the stock `pkcs11-tool --module /usr/lib/libckteec.so.0 --list-token-slots` in the reMarkable root (in every release from 3.26.0.68 to 3.30.0.121). That list calls only `C_GetSlotList`, `C_GetSlotInfo` and `C_GetTokenInfo` (OpenSC's `pkcs11-tool.c`: no session, no `C_Login` without `--login` or `--pin`), and OP-TEE's PKCS#11 TA changes a PIN counter only inside a PIN check (`check_user_pin`, `check_so_pin` in `ta/pkcs11/src/pkcs11_token.c`), so the read costs none of the 7 tries. When `user-token` carries `other flags=0x10000000` (a passcode was set, whether it is still on or was turned off again), `unlock` exits 8 before `homekey` runs: no login, no failed-unlock mark, the same state (`OMK_STORAGE_PASSCODE_CHECK=unavailable`) and first screen as with a passcode. Without the flag (never set) `homekey` runs as before, which opens the files on 3.30 (VERIFIED on dev330's tablet). A list that cannot be read leaves the unlock as it was (logged). With the slot's own OP-TEE nothing is read and nothing changes. Tested offline with fake token lists (`full/tests/test-storage.sh`, "token flags"); not yet on a tablet.
- At every start (no passcode given), `$m/run/systemd/ask-password` is not created and any stray `userpin` key in `@s`/`@u` is purged. When `homekey` does not ask (3.29.1.0), nothing changes. When it asks, `systemd-ask-password` fails at once (`Error retrieving PIN`, exit 5) before any token login (0 of 7 tries spent), the desktop starts on a temporary home with reason "the reMarkable asks for its passcode to open the data partition: sudo omarkable-storage unlock", and no failed-unlock mark is written.
- `sudo omarkable-storage unlock` reads the passcode from the terminal without echo (or one line on stdin), never as an argument. It makes one attempt: the passcode goes on a pipe into the unlock namespace (`_unlock-ns`) and into a one-shot ask-password agent (`_askpass-agent`), never in argv, the environment, a file, or a log. Before starting `homekey`, `unlock_ns` purges any stale `userpin` key from `@s` and `@u` and creates `$m/run/systemd/ask-password`. `_askpass-agent` watches for `ask.*` with `Id=homekey`, sends one `AF_UNIX` `SOCK_DGRAM` datagram `+<passcode>` to the `Socket=` path inside the chroot, and exits. Afterwards the agent is reaped, `$m/run/systemd/ask-password` is removed, and `@s`/`@u` are purged of any `userpin` key. On success the data partition is open and a transient unit (`omarkable-storage-switch`) stops the desktop and the lingering user manager (it works in the home), takes the temporary home away, binds the real home and starts both again, so the command may run from a terminal in that desktop; a temporary home still busy is never bound over, the state stays `fallback` and says to restart. A passcode the token refuses is reported ("did not accept that passcode"); nothing retries by itself, because the token locks after 7 wrong ones in a row.
- At most 3 wrong passcodes through `unlock`, counted in `/var/lib/omarkable/storage/passcode-tries` (a number, never the passcode; on disk so that restarts cannot add up to the reMarkable's 7): a wrong one exits 6 with a line `left=N`, and once 3 are counted `unlock` refuses before it reads or tries anything (exit 7) until `omarkable-storage retry`, after the passcode has opened the reMarkable OS once (only that resets the token's own count). The right passcode clears the count. So the reMarkable always keeps at least 4 of its 7.
- The state file says when the reMarkable asks: `OMK_STORAGE_ASK=passcode` and `OMK_STORAGE_PASSCODE_LEFT=N` (written only then; a release whose homekey never asks gets neither).

### 4a.1 The Passcode Pad (The First Screen)

While the state says `OMK_STORAGE_ASK=passcode`, the lock screen's first window at the session start is the passcode pad (`omarkable-lock` runs `omarkable-firstrun-ui passcode` under its own guard and sway mode, so nothing opens over it; before the first-run wizard `omarkable-firstrun` runs `omarkable-lock --passcode`, the pad alone):

- "Enter your reMarkable passcode": the PIN pad's keys at the same columns and sizes, digits only (the pad, or the Type Folio's digits, Backspace and Return), masked dots, Delete, Unlock in the pad's empty corner; no submit by itself, because every wrong passcode counts. The on-screen keyboard stays away while it shows, even before a passphrase lock, which gets it back afterwards.
- Unlock runs `sudo -n /usr/bin/omarkable-storage unlock` (the one NOPASSWD rule for it in `/etc/sudoers.d/20-omarkable-full`) with the passcode on stdin only: never an argument, the environment or a file. The screen says "Unlocking..."; the switch then restarts the desktop on the real home, where the PIN lock asks as usual. If the restart does not come within 90 s, the pad says to restart the tablet.
- A wrong passcode: "Wrong passcode. N tries left."; after the third, the capped screen explains `retry`, and Continue goes on to the temporary home. A start with 3 already counted shows the capped screen at once.
- While the key store cannot check a passcode here (`OMK_STORAGE_PASSCODE_CHECK=unavailable`, section 4a): no pad and no try. The first screen says "Files are safe. Rerun the installer" and "Full mode's older bootloader can't open files once a passcode is set. Files are safe. Rerun the installer on your computer or run install-full.sh bootloader align in reMarkable OS. Skip uses a temporary home folder." Skip goes on to the temporary home. It gives no advice to turn the passcode off, because that does not help (section 4a).
- Skip: a note that the home is temporary and how to open the files later (`sudo omarkable-storage unlock`), Back or Continue. The pad is answered once per start (a mark in the session's runtime directory, which is memory): a wake does not ask again.
- The copy went through Astra (2027-01-01). Host tests: `full/tests/test-storage.sh` (the cap, the state, the count with no passcode), `device/tests/test-firstrun-screens.py` (the screens, keys, dots, tries, skip, no leak), `device/tests/test-display.py` LockScreenOnTop (the order, once per start, no pad on 3.29.1.0, the keyboard). Not yet on a tablet on 3.30.

### 4a.2 What Waits for the Unlock

The computer's installer ends with `omarkable update --system` and `omarkable-left-out` (1Password, Claude Code) while full mode's first screen still waits for the passcode. Both need the data partition: pacman's downloads and the large apps live there (section 11), so on a 3.30 install the update stopped at its free-space check and the data-apps hook refused the left-out apps. Now, while the files are locked (`omarkable-storage locked`: the home belongs on the data partition and the state is not `data`, as on the pad or a temporary home), each command keeps a job instead (`omarkable-storage after-unlock add system [refresh] | left-out`, root only: one file per job in `/var/lib/omarkable/storage/after-unlock/`, a fixed command each, never a command line from the caller), prints "Your files are locked. This runs after you unlock with your reMarkable passcode." and exits 0 (where the key store cannot check a passcode, the state's `OMK_STORAGE_PASSCODE_CHECK=unavailable`, it says instead that the installer must copy the reMarkable OS's bootloader first). Adds and the runner's take of a job hold one file lock (`after-unlock/.lock`), so two adds at once never drop a refresh; the runner holds a kernel lock (`flock` on `/run/omarkable/after-unlock.lock`), so a crashed runner or a reused PID never skips a run; a job whose command finds the files closed again keeps itself and is logged as waiting again, not as finished (review bootcheck5 L4, L5). A user's `omarkable update --system` asks sudo for the PIN to keep the job.

- Once the files are open (the unlock's switch to the real home, or any session start with the home on the data partition, through `ensure-home`), the jobs start once in the background as the transient unit `omarkable-after-unlock`: it waits up to 120 s for a network route, then runs `omarkable-update system --yes [--refresh]`, then `omarkable-left-out --yes` (the installer's order), each with its output in the journal and in `/var/log/omarkable/after-unlock.log`. A job's file is removed before it runs, so it runs once. A job asked for again while the runner runs (the add's own start of the unit is refused then), with the files still open, runs in the same run: the runner makes another pass, at most 3 in all, then logs that it waits for the next unlock or session start (review bootcheck6 L-B1).
- A job that fails is not run again by itself: the desktop shows a notification as the session user ("The system update did not finish" or "Some apps could not be installed", the command's own last line, the log, and the command to run again). The commands keep their own failure records as before (the update's history, the left-out list).
- `omarkable-storage status` shows `after_unlock: ...` while jobs wait. A tablet whose files open at start (no passcode) never keeps a job, so nothing changes there; light mode has no `omarkable-storage`.
- The copy went through Astra (2027-01-01). Host tests: `full/tests/test-storage.sh` (after the unlock), `device/tests/test-update.sh` and `tools/tests/test-image.sh` (the two commands while locked and open). Not yet on a tablet.

- Tailscale (section 11.6) waits too: `tailscaled.service` is skipped at start while its state is locked, and the unlock's switch starts it when it is enabled.

What a device test must show (a tablet on 3.30 with a reMarkable passcode, full mode starting through the reMarkable OS's own OP-TEE; never the owner's tablet on 3.29): the boot's `storage.log` has `Error retrieving PIN` and `asks for the reMarkable passcode`, `status` names `omarkable-storage unlock`, `/var/lib/omarkable/storage/unlock-failed` is absent; `pkcs11-tool --module /usr/lib/libckteec.so.0.1.0 --list-token-slots` in the stock root shows `user-token` without "user PIN count low" before and after; `sudo omarkable-storage unlock` with the right passcode opens the partition and the desktop comes back on the real home; `keyctl show @u` and `keyctl show @s` as root list no `userpin` afterwards; `journalctl -b` and `storage.log` do not contain the passcode; the reMarkable OS still opens its home with the same passcode afterwards. On another OP-TEE than the slot's, a token whose passcode was ever set (on, or turned off again) gets no login at all: `storage.log` has `shows a passcode was set (flag 0x10000000` and `no login: a passcode was set`, no `homekey` line, the state `OMK_STORAGE_PASSCODE_CHECK=unavailable`, no `unlock-failed` mark, and `pkcs11-tool --list-token-slots` in the reMarkable root shows no `user PIN count low` afterwards.

## 5. Moving an existing home: `omarkable-storage setup` and `free-old`

In full mode, as root (the plan first, then the plan id and the typed phrase, like every write of the installer):

```sh
sudo omarkable-storage setup                     # the plan
sudo omarkable-storage setup --execute --plan-id ID --confirm "HOME root_b"
sudo omarkable-storage free-old                  # the plan
sudo omarkable-storage free-old --execute --plan-id ID --confirm "FREE root_b"
```

`setup` stops the desktop, refuses while any process of `omk` still runs, marks the copy incomplete, copies the slot's `/home/omk` and package cache with `rsync -aHAX --numeric-ids --one-file-system`, and verifies before anything uses the copy: the same file count and bytes, the same type, mode, owner, size and time for every entry, and the same sha256 for the token and state files (`~/.config/omarkable`, `~/.local/state/omarkable`: the reMarkable sync's `rmapi.conf` token, its author id, its state). Only then it writes `storage.env`, binds the new home and starts the desktop. A home already on the data partition is never overwritten by the slot's copy. The old copy stays in the slot.

`free-old` removes the old copy from the slot only when the home is bound from the data partition, the recorded copy's token still matches, `omarkable-rmsync status` (as `omk`) says paired and `omarkable-rmsync sync --dry-run` finds nothing new to download (`new 0, changed 0`). It removes the files through a bind of `/` without submounts and refuses unless that directory is on the slot's own filesystem, never the data partition behind the bind.

Both are idempotent: a second run prints `NOTHING_TO_DO`.

## 6. The installer and the uninstaller

- New installs (`./install-omarchy-full.sh`): after the slot write and before the switch, `install-full.sh storage` on the reMarkable side, where the data partition is `/home`: the layout in `/home/omarkable`, the slot's `/home/omk` copied there (from a read-only mount of the slot) and verified the same way, then `OMK_STORAGE=data` written into the slot (mounted read-write while the stock updater is stopped, read back on a read-only mount). Phrase `HOME root_b`, which the host passes after the typed `FULL`. A refusal leaves the home in the slot with a warning. A second run prints `NOTHING_TO_DO`.
- An existing full mode (the installer finds it running): it reads `omarkable-storage status` and, when the home is still in the slot, shows `omarkable-storage setup`'s plan and asks to type `HOME` (Enter keeps it in the slot).
- `install-full.sh storage` refuses a slot installed before this feature (no `omarkable-storage` in it): bring the files with `device/omk-sync.sh`, then run `omarkable-storage setup` in full mode.
- `./uninstall-omarchy.sh --full` (and `--all`) asks at the end: "Type REMOVE DATA to delete them, or press Enter to keep them", naming `/home/omarkable`. The default keeps them; `--yes` never removes them. `install-full.sh storage remove` (plan, phrase `REMOVE DATA`) removes only a `/home/omarkable` that carries the marker.

## 7. The low-space guard

`omarkable-status storage` (an Omarchy Shell bar item, every 5 minutes) prints `omarkable-storage bar`: an alert glyph with the free megabytes when the slot has under 300 MB free (`89 MB`), "temp home" while the home is a temporary one, and nothing otherwise, so the bar shows nothing when all is well. The text is short because the bar's right group otherwise runs into the clock (the first, longer text "system 89 MB free" did on the tablet).

## 8. Light mode keeps its own home (decision)

Light mode's root is a directory on the same data partition (`/home/root/omarkable/root`), with its own `/home/omk` inside. The two homes stay separate, and light mode's reMarkable sync stays unpaired unless the user pairs it:

- The two roots are upgraded independently (pacman in each), so the same profile would be opened by different program versions; Chromium-based browsers refuse or damage a profile written by a newer version, and rmapi's tree cache and rmsync's state assume one writer per mirror.
- Only one mode runs at a time, so sharing would be possible, but the gain (one pairing, one mirror) is small: the account allows several paired devices, and a second mirror costs about 300 MB of 34 GB free.
- `./uninstall-omarchy.sh --light` removes `/home/root/omarkable` and never touches `/home/omarkable`; `--full` asks about `/home/omarkable` and never touches light mode's home.

## 9. Verified on the tablet (2026-12-25)

The operator's Paper Pro in full mode (omarkable's kernel, release omk3), files installed by hand from `wip/storage` (other lanes had newer files on the tablet, so no full dev-loop sync), then a round trip to the reMarkable OS and back. All VERIFIED.

| Step | Result |
| --- | --- |
| Before | root_b 98 % full: 93,573,120 bytes free; `/home/omk` 2077 files, 779,895,446 bytes; the bar showed the low-space warning (`p6-storage-low-space-bar.png`) |
| `omarkable-storage setup`, then `--execute --plan-id ... --confirm "HOME root_b"` | unlock, copy and verification in 20 s: `files=2077 bytes=779895446` on both sides, `owners, modes, sizes and times: identical (2502 entries)`, `token and state files: 15 identical by sha256`, token mode 600 owner omk; `/home/omk` bound from `omarkable/full-home/omk`, the desktop back |
| `omarkable-rmsync status` as omk | `paired: yes`, mirror 99 documents |
| `omarkable-rmsync sync --dry-run` as omk | `new 0, changed 1`: the one notebook omarkable itself had edited in place after the last sync; the same dry run against the old copy in the slot (`HOME` on a bind of `/`) gave the same line, so nothing came from the move. One `sync` (1 downloaded), then `new 0, changed 0, ... unchanged 99` |
| Way back (`omarkable-reboot-to-remarkable --yes`) | full mode's shutdown stopped `omarkable-storage` cleanly; on the reMarkable side `/home` mounted read-write without a journal recovery, `systemd-fsck`: `home: clean, 191875/9753120 files, 3933445/12756983 blocks`; xochitl active with no error lines in its journal; its document folder held the same 17 entries (2 documents) as seen from full mode before; the token flags unchanged; `optee: revision 4.8 (0f992e9626996f8e)` (a different build from the one slot b starts) |
| `install-full.sh storage` on the reMarkable side | `NOTHING_TO_DO: root_b keeps its home in /home/omarkable/full-home/omk already`; `storage remove` planned with `REMOVE DATA` (not run) |
| `install-full.sh switch`, full mode again | acknowledged (`rootb_errcnt=0`); `omarkable-storage.service` 5.4 s at start, `OMK_STORAGE_STATE=data`, p1 mounted nowhere, no supplicant left |
| `omarkable-storage free-old`, then `--execute ... --confirm "FREE root_b"` | its own checks passed (`paired`, `new 0, changed 0`); `freed: slot free space 89 MB before, 837 MB after` (93,442,048 to 878,702,592 bytes); a second run `NOTHING_TO_DO`; the bar's warning gone (`p6-storage-after-free.png`) |

Found on the tablet and fixed (each with a check that fails on the code before):

- The unlock's cleanup read a `local` variable from its EXIT trap after the function had returned (`supp: unbound variable`), so the cleanup stopped early; the private namespace and `reap_unlock` still released everything, as checked. The pid is global now.
- BusyBox's `xargs` on the reMarkable side has no `-0`: the tally counted 0 bytes there, and the manifest would have been empty on both sides. `find -exec ... {} +` now (BusyBox has it).
- `systemctl enable` makes an absolute wants link that dangles under a mount point, so the reMarkable side read "no omarkable-storage" in a slot that had it; `-L` now.
- rmapi renews the user token in `rmapi.conf` on every run, so `free-old` refused after one sync; it compares the device token line now (the long-lived credential), never printing it.
- The first bar text ("system 89 MB free") ran into the clock in the middle of the bar; it is "89 MB" with the alert glyph now.

Seen, not ours: twice during the run an SSH session from the computer left the reMarkable slot mounted read-only at `/tmp/omk-stock-ro` in full mode, which makes `omarkable-reboot-to-remarkable` (Reboot into reMarkable in the power menu) refuse with "is in use"; it was unused and unmounted again.

## 10. Not done

- No inner encryption: the home is protected by the reMarkable's hardware-bound key (the data partition) and the PIN screen lock, as `docs/encryption.md` 4.2 describes for "PIN only". The password-protected LUKS2 image of `docs/encryption.md` 4.1 would live in `omarkable/` on the same partition.
- The OP-TEE in the older bootloader copy of slot b (`mmcblk0boot1`) served the unlock above with the 3.29.1.0 `homekey`; a reMarkable update rewrites the bootloader copy of the slot it installs into (`update-bootloader.sh` writes `mmcblk0boot<other slot>` only), so after an update the two copies differ and the unlock has to be checked again on a new release (compat.md: an unreviewed release is installed on its capabilities; this unlock is one of its device tests).

## 11. The large apps on the data partition

Full mode's slot holds a lean base: the session (sway, Omarchy Shell, the panel bridge, the bar), the terminal, the core tools and the libraries everything shares. The large apps of light mode's default set live on the data partition and appear at their normal paths through bind mounts, so full mode has the same apps as light mode without filling the 4 GiB slot.

### 11.1 What lives there

`full/lib/data-apps.txt` lists them, one path per line: a directory a package owns entirely, or (marked `file`) one large file. In the slot each path is an empty directory (or an empty file) that serves as the mount point; on the data partition the files sit at the same path below `omarkable/full-apps/`.

| Path | App | Size on the data partition (tablet, 2026-12-25) |
| --- | --- | --- |
| `/opt/brave-bin` | Brave, the default browser | 400 MiB |
| `/opt/1Password` | the 1Password app (since 2026-12-26: bound before `pacman -S omarchy/1password`, which installed into it with the slot's free space unchanged; Firefox, not shipped since then, had `/usr/lib/firefox` here: removing it freed 286 MB on the data partition) | 614 MiB |
| `/usr/lib/openai-codex` | Codex | 490 MiB (package size) |
| `/usr/lib/claude-code` | Claude Code | 334 MiB |
| `/usr/lib/gcc` | the compiler's own programs (cc1, cc1plus, lto1) and libraries | most of gcc's 188 MiB (package size) |
| `/usr/include` | the C headers of every package (many owners) | 203 MiB |
| `/usr/local/lib/omarkable/koreader` | KOReader (installed by the pen apps, not pacman) | 93 MiB |
| `/usr/local/lib/omarkable/gurk` | Signal (gurk) | 43 MiB |
| `/usr/local/lib/omarkable/rmsync` | reMarkable sync (its Python environment) | 33 MiB |
| `/usr/share/xournalpp` | Xournal++'s data; the operator named it, its package is small | 2 MiB |
| `/usr/bin/gh`, `op`, `gdb`, `tailscaled`, `tailscale`, `lazygit`, `yazi` (files) | the GitHub CLI, the 1Password CLI, the debugger, Tailscale, lazygit, yazi | 41, 45, 40, 31, 24, 22, 22 MiB |
| `/usr/bin/node`, `cliamp` (files, since 2026-12-27) | Node.js (yt-dlp needs it, cliamp needs yt-dlp), cliamp the music TUI | 72, 36 MiB (on the tablet: `omarkable-storage apps` moved both, root_b free 1,544,708,096 bytes before and 1,658,077,184 after; `node --version`, `cliamp --version` and `pacman -Qk` fine) |

The rest of each package (desktop file, icons, small libraries) stays in the slot. VERIFIED on the tablet (11.5); the fresh-install path (prepare, storage) is tested offline only (`full/tests/test-install-full.sh`).

Not moved: the libraries several apps share (Qt, GTK, LLVM, Python, Folio's and Papers' dependencies), because the session needs them or a directory bind cannot hold them, static libraries other than glibc's and the GObject introspection XML (left out of the slot, as before), and LocalSend (13 MiB, its receiver starts with the desktop).

### 11.2 How the mounts are made

- The same unit as the home, `omarkable-storage.service`, after the home is bound: each listed path from `omarkable/full-apps/<path>` with `mount --bind`, then `remount,bind,suid,nodev` (the slot allowed setuid programs too: Brave's sandbox helper; never device files). Only `omarkable/` on the data partition is written, as before.
- A directory with no files in the slot and none on the data partition (an app that is not installed yet) gets an empty directory on the data partition, bound, so that pacman installs it there.
- A path whose files are still in the slot (a slot installed before this, or an app pacman installed while the data partition was closed) stays in the slot until `sudo omarkable-storage apps` moves it: plan, then `--execute --plan-id ID --confirm "APPS root_b"`; it copies, compares file count, bytes and every entry's type, mode, owner, size and time (a file: its content), binds the copy, then removes the slot's copy (a directory through a bind of `/` without submounts, never the data partition behind the bind; a file by renaming an empty file over it, so a running program keeps the old one). A second run prints `NOTHING_TO_DO`.
- At shutdown the binds go first, in reverse order, then the home, then the partition; a busy bind is left to systemd's final unmount, as with the home.
- When the data partition cannot be opened, nothing is bound: the base desktop starts on the temporary home and the bar says `temp home, no apps`; with the home bound but an installed app's path empty, it says `no apps`. `omarkable-storage status` lists every app with where it lives.

### 11.3 pacman

pacman's database stays in the slot and owns the files as before; only the bytes live on the data partition.

- A directory is written through its bind: an upgrade or a new install lands on the data partition, a removal empties the directory there.
- `/etc/pacman.d/hooks/00-omarkable-data-apps.hook` runs `omarkable-storage apps-guard` before any transaction that touches a listed path. While the home is on the data partition it refuses to write a listed directory that is neither bound nor in the slot (pacman would otherwise put it into the slot, and its database would no longer match the copy on the data partition). It unbinds a bound file the transaction replaces or removes (lazily, so a running program keeps its file), because a mount point cannot be replaced.
- `/etc/pacman.d/hooks/zz-omarkable-data-apps.hook` runs `omarkable-storage apps-post` after it: a file pacman wrote into the slot moves to the data partition and is bound again (so an upgrade of Claude Code needs its size free in the slot for a moment), and when pacman removed it, the copy on the data partition goes too.
- With the home in the slot (no `storage.env`), the hooks change nothing and pacman installs into the slot as before.

### 11.4 New installs

`install-full.sh prepare` moves the listed paths out of the image into `stage/full-apps/` (same filesystem, so a rename) and records each one's file count, bytes and sum in `stage/full-apps.env`; the image holds the empty mount points. `install-full.sh storage` (run by the host installer after the slot write, phrase `HOME root_b`) copies them to `/home/omarkable/full-apps/` and compares them with the record; it also does this on a set-up tablet whose copy differs from the image's (an older Firefox there), and refuses a slot without `data-apps.txt`, which could not bind them. The first start then binds them.

### 11.5 On the tablet (VERIFIED, 2026-12-25)

Full mode on omarkable's kernel, the files of this branch installed by hand (`omarkable-storage`, `omk-storage.sh`, `data-apps.txt`, `install-full.sh` and the two hooks; the dev loop does not carry the overlay).

| Step | Result |
| --- | --- |
| Before | slot 3,311,337,472 bytes used, 856,502,272 free; Firefox, Codex, the compiler, the debugger, Tailscale and the GitHub and 1Password CLIs missing (light mode's root has 555 packages, the slot 532) |
| `omarkable-storage apps`, then `--execute ... --confirm "APPS root_b"` | 20 s: Brave, Claude Code, the headers, KOReader, gurk, rmsync and Xournal++'s data copied, compared and bound, the slot's copies removed; lazygit and yazi moved as files; empty directories bound for Firefox, Codex and gcc. Slot 2,316,439,552 bytes used, 1,851,400,192 free. A second run: `NOTHING_TO_DO` |
| `pacman -Syu --needed openai-codex base-devel gdb tailscale 1password-cli github-cli firefox` | 404 MiB downloaded, 1,468 MiB installed; both hooks ran; lazygit's upgrade (0.68 to 0.69, a file entry) and the new gh, op, gdb, tailscale and tailscaled binaries were moved to the data partition after the transaction. Omarchy's own hook refuses a direct pacman call without `OMARCHY_ALLOW_DIRECT_PACMAN=1` |
| The build files the old slot copy left out | 19,627 headers, pkg-config, CMake and autoconf files and glibc's static libraries copied from light mode's root for packages at the same version (all were); 0 of 21,715 missing afterwards |
| Each app once | `codex --version`: codex-cli 0.180.0; `cc hello.c`: "hello from cc" (GCC 16.1.1); `firefox --headless --screenshot https://example.com`: a 1366 x 835 PNG; Brave 1.101.68, Claude Code 2.1.358, gh 2.108.0, op 2.44.0, gdb 18.1, Tailscale 1.106.6, lazygit 0.69.0, yazi 26.9.1 |
| `pacman -R firefox github-cli`, then `pacman -S` again | Firefox's directory on the data partition empty (still bound), gh's copy there removed with its slot entry; after the reinstall Firefox 286 MiB on the data partition, gh bound again; the slot's free space the same before and after; `pacman -Qk`: 0 missing files for firefox, github-cli, lazygit, claude-code, openai-codex, gcc (brave-bin's 271 missing are the locales the slot copy always left out) |
| A restart of full mode (`omarkable-reboot --yes`) | `omarkable-storage.service` 6.0 s, all 17 paths bound at start, the desktop up, the bar without a warning, `apps`: `NOTHING_TO_DO` |
| After | slot 2,667,945,984 bytes used, 1,499,893,760 free |

Not yet on the tablet: Omarchy's Folio, Papers and tldr (the default set's new names; the swap from zathura and tealdeer is in light mode's installer, and full mode gets them with `pacman -S folio papers tldr` after `pacman -R tealdeer`), and the fresh-install path (`prepare` moving the apps out of the image, `install-full.sh storage` putting them on the data partition).

### 11.6 System state kept on the data partition: Tailscale

Tailscale's node key and login (`/var/lib/tailscale`) lived in the slot, so every full-mode reinstall signed the owner out of his tailnet and added a new node (lane leftout, 2027-01-01). They now live in `omarkable/full-state/var/lib/tailscale` on the data partition (0700 root), the same path below `full-state/` (`OMK_DATA_STATE_PATHS` in `full/lib/omk-storage.sh`), bound over `/var/lib/tailscale` by `omarkable-storage boot` after the home and the apps (`nosuid,nodev,noexec`) and unbound first at shutdown.

- First start after the change: a slot copy with files and no copy on the data partition is copied to `PATH.omk-new` there, compared (file count, bytes, then every entry's type, mode, owner, size and time and every file's content by sha256), renamed into place, synced to the data partition's disk (`sync -f`, which commits its journal too), and only then removed from the slot, so the keys stay on the encrypted data partition only. Without the sync a crash in the next seconds could keep the slot's removal and lose the new copy, the only one (review bootcheck9 M1, proven on real ext4). When the sync fails, both copies stay and the log says so. An empty directory on the data partition counts as no copy: a slot copy with files is moved over it. When that removal fails, the slot's copy stays under the bind and the log says so; it is never removed after the bind, because the path then shows the data partition's copy. A copy that fails is removed and the slot's copy stays untouched and unbound.
- A slot copy that differs from one already on the data partition is never deleted: the data partition's copy is used and `storage.log` says so.
- A bind whose `nosuid,nodev,noexec` remount fails is unbound again; when it cannot be unbound either, it counts as not bound: `state-ready` says no and tailscaled does not start on it. When the data partition is open but the move or the bind failed, `state-ready` says so (not that the partition is locked) and `storage.log` says why.
- No copy anywhere (a new tablet): an empty 0700 directory is made there and bound, so the first login lands on the data partition.
- Ordering: `tailscaled.service`'s drop-in (`apps/tailscale/config/tailscaled-omarkable.conf`) has `Wants=` and `After=omarkable-storage.service` and `ExecCondition=/usr/local/bin/omarkable-tailscale state-ready`, which asks `omarkable-storage state-ready`: exit 0 when the state is bound (or the home is in the slot, `storage.env` slot), 1 while the files are locked. systemd then skips the start (inactive, not failed). With the data partition open and the state not bound yet (an update that brings this change restarts a running tailscaled), `state-ready` moves and binds it right away. The state never moves under a running tailscaled: when one runs (a `state-ready` by hand, an unlock or a retry while it is up on the slot's copy), it is stopped first, the state is moved (copy, compare, sync, bind), and its start is queued again, so no login or key change lands in the slot's copy that is then removed (smoke12 S1). One that cannot be stopped keeps its state where it is and `state-ready` says no. Inside tailscaled's own ExecCondition no daemon runs, so nothing is stopped there. The update installs the overlay's programs (`omarkable-storage`) and the slot library before the setup and the apps' installers (`device/omk-apply.sh` step 1b), so the Tailscale app's restart already asks the new helper. An older `omarkable-storage` without the command answers "unknown command" (exit 2): tailscaled then starts as before on the slot's copy, and its journal says so. This stays open on purpose: an update that stopped between the apps and the overlay, or a rollback that kept the new `omarkable-tailscale`, leaves the old helper, which never binds the state, so failing closed would leave the user without Tailscale for good; and the old helper never moves the state, so the slot's copy is the real one.
- A reMarkable passcode: tailscaled is skipped at start and starts after the unlock. The unlock's switch (`do_switch_home`) binds the state and runs `systemctl start --no-block tailscaled.service` when the unit is enabled and not running. `omarkable-storage retry` does the same once it opens the files. It never starts on an empty or old slot copy, which would log in as a new node.
- Removal: `./uninstall-omarchy.sh --full` or `--all` with REMOVE DATA removes `/home/omarkable` whole, `full-state` included; Enter keeps it for the next install.
- Tests: `full/tests/test-storage.sh` ("tailscale:" cases) and `apps/tailscale/tests/test-tailscale.py` (section 9 and the drop-in check). Not yet on a tablet.
