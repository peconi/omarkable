# Installing omarkable

> [!WARNING]
> **omarkable comes "as is" with no warranty of any kind. You use it at your own risk. The omarkable contributors are not responsible for a tablet that no longer starts, damage to your tablet, lost notebooks or other data, any effect on your tablet's warranty or on support from reMarkable, or any other loss caused by using omarkable. Most problems can be undone, but recovery is not guaranteed. Back up your notebooks before you turn on Developer Mode or install omarkable.**
>
> **Turning on Developer Mode erases the tablet once.** Before you turn it on, make sure your notebooks have synced to the reMarkable cloud or that you have exported them to your computer.
>
> Read the [full disclaimer](disclaimer.md) and [Recovery](recovery.md) before you install.

This page explains the host installer, `./install-omarchy.sh`, and the uninstaller, `./uninstall-omarchy.sh`: what you need, what each step does, every option, every exit code, and how to undo it. What to do when something goes wrong: [recovery.md](recovery.md).

Status: light mode and full mode install from this computer, and `./uninstall-omarchy.sh` takes either or both off again; the whole round trip ran on a Paper Pro on 2026-12-25 (section "Verified" at the end).

## What you need

- A reMarkable Paper Pro (11.8 inch color screen, Type Folio keyboard). Other models are refused: the Paper Pro Move, the Paper Pure and the reMarkable 1 and 2 use different hardware.
- Developer Mode on the tablet: Settings > General > Paper tablet > Software > Advanced > Developer mode. Turning it on erases the tablet once, so sync your notebooks to the reMarkable cloud first.
- A USB-C cable that carries data (some cables only charge).
- Wi-Fi on the tablet with internet access: the install downloads packages on the tablet itself.
- A Mac or a Linux computer with `git` (to get the code), `ssh`, `curl`, `tar` and the usual basic tools. macOS has all of them (it offers to install `git` with Apple's command line tools the first time you run it). Debian or Ubuntu: `sudo apt install git openssh-client curl tar coreutils`.
- About 4 GB free on the tablet for a first light install (the installer checks and tells you how much is free), and a battery of at least 30% or a charger.

## Quick start

```
git clone https://github.com/peconi/omarkable.git
cd omarkable
./install-omarchy-light.sh
```

Or run `./install-omarchy.sh` and choose the mode when asked (light is the default). To see what would happen without changing anything, add `--dry-run`. Full mode: `./install-omarchy-full.sh` (section "Full mode"). Undo: `./uninstall-omarchy.sh --light`, `--full` or `--all` (section "Undo").

## What the installer does, step by step

1. **Checks this computer**: the tools above, and that this copy of omarkable has the files to install. It prints the version it installs (`omarkable version to install: 1.0.612`, see [Versions](#versions)) and writes it to `VERSION` at the top of the checkout.
2. **Waits for the tablet** at `10.11.99.1`, the address the tablet always has on the USB-C cable. Connect the cable and wake the tablet; the installer waits up to 3 minutes (`--wait`) and explains Developer Mode if nothing answers. With a reMarkable passcode set (reMarkable OS 3.30), unlock the reMarkable on its own lock screen first: until the passcode is typed there the tablet accepts the connection but SSH never answers (on 3.30 the reMarkable's SSH host key lives in its encrypted home, which opens only with the passcode). On the first connection it pins the tablet's SSH identity in `~/.ssh/omarkable_known_hosts`, so a different device answering later is refused.
3. **Sets up the SSH key** `~/.ssh/omarkable_ed25519` (created if missing, used only for the tablet). The first time, it asks for the tablet's root password once. Find it on the tablet: Settings > General > Help > About > Copyrights and licenses; the General Information section shows the user (root) and the password. You type it into the hidden prompt; if it is wrong you are asked again (three tries). The password is never stored, logged or put on a command line: it reaches ssh for that one login through a helper's environment. The installer then adds the key to `/home/root/.ssh/authorized_keys` on the tablet (other keys there stay untouched) and checks that key login works, so you are never asked again; the uninstaller and updates use the same key. A fresh computer needs nothing beforehand: no key, no `--key`. `--key FILE` uses another key (created the same way if missing), for example one the tablet already trusts; full mode accepts only the keys the reMarkable side had when full mode was installed.
4. **Checks the tablet**: the model must be the Paper Pro (`reMarkable Ferrari`), Developer Mode, the reMarkable OS version against the installer's tested list (`OMK_SUPPORTED_OS_VERSIONS` in `host/device.sh`: 3.29.1.0 and 3.30.0.121, both tested on a tablet; a release outside the list gets one warning and `Continue? [Y/n]`, section "Developer Mode, reMarkable updates and new releases"), free space on `/home`, the battery (at least 30% unless charging), and the tablet's Wi-Fi: if the tablet is offline you are told to join Wi-Fi on the tablet (Settings > Wi-Fi) and the installer checks again when you press Enter.
5. **Asks for confirmation**, then **downloads the Arch Linux ARM root** (`ArchLinuxARM-aarch64-latest.tar.gz`, about 800 MB) once into `~/.cache/omarkable/` (or `$XDG_CACHE_HOME/omarkable/`), resuming an interrupted download, and checks it against the MD5 published next to it. A copy that already matches is not downloaded again.
6. **Copies the tarball to the tablet** as `/home/root/omarkable/cache/alarm-aarch64.tar.gz`, under a temporary name until its MD5 is checked on the tablet. Skipped when the tablet's copy already matches.
7. **Copies the omarkable files** (`device/`, `rootfs/`, `bridge/dist/`, `bridge/device/`, `branding/dist/`, `apps/`, `full/` in full mode, and the `VERSION` file) to `/home/root/omarkable/payload/` with tar over SSH. They are unpacked next to the old copy, checked file by file against checksums computed on your computer, and only then swapped in. Skipped when the tablet already has exactly these files.
8. **Records the tablet's Wi-Fi state** in `/home/root/omarkable/state/network.env` (for later updates) and **runs the installer on the tablet**: `sh /home/root/omarkable/payload/device/install-light.sh`. After a successful install the computer side records the tablet's details in `~/.config/omarkable/tablet.env`.

Running the installer again is safe: what is already in place is checked and skipped, and the password is not asked again.

## Full mode

`./install-omarchy-full.sh` (the same as `./install-omarchy.sh --full`) puts omarkable on the tablet's spare A/B system slot and starts it; the reMarkable OS stays on the other slot. Design and safety: [full-mode.md](full-mode.md).

**Two methods.** The full install offers "Download the base image" (the default once a mirror is configured and offers an image for the tablet's reMarkable OS; 13 minutes measured for the 1.4 GB image v1.0.736 already on the computer, 15 for the earlier 1.8 GB image, plus about 3 minutes when the tablet is online for Omarchy's update and the software the image leaves out; the installer's estimate assumes a 10 MB/s download: about 15 minutes for the 1.4 GB image) and "Install on the tablet" (29 minutes measured from a plain reMarkable tablet, about 14 with light mode already installed). Both were timed on the test tablet on 2026-12-28 (section "Verified"). When no mirror answers or none has an image for the tablet's reMarkable OS, the installer says so and installs on the tablet. Details, the audit and the signed index: [images.md](images.md).

**The kernel.** Full mode starts omarkable's own kernel (built from reMarkable's published source of the same release, with VPN, loop devices, USB storage and network adapters, the tablet as a USB drive, security keys; [full-mode.md](full-mode.md) section 14). On a release whose reMarkable kernel is not the one omarkable's kernel was built beside (3.30 runs reMarkable's 6.18 kernel, omarkable's is 6.12.49 from 3.29.1.0's source), the installer starts reMarkable's own kernel and says so, until reMarkable publishes that kernel's source. `--kernel stock` installs reMarkable's own kernel instead, byte for byte. Either way the reMarkable OS keeps its own kernel on its slot, and a full-mode start that fails falls back to it. omarkable's kernel comes from the GitHub release of github.com/peconi/omarkable-kernel that `full/kernel-pin.env` names: the installer downloads `fitImage` and the modules tarball once over https (`https://github.com/peconi/omarkable-kernel/releases/download/<tag>/`) into `~/.cache/omarkable/kernel/<tag>`, or takes them from the folder in `OMK_KERNEL_DIR`, and checks their sizes and sha256 against `full/kernel-pin.env` before anything is copied. If the https download fails and `gh` is installed and logged in, it tries `gh release download`. The kernel of an installed system can be changed later without reinstalling: `omarkable-kernel` in full mode, `install-full.sh kernel` on the reMarkable side ([recovery.md](recovery.md) section 11).

It runs steps 1 to 4 above (unless `--kernel stock`, step 1 also finds or downloads the kernel files and checks them), then:

5. **Light mode**: full mode's system is a slimmed copy of light mode's, so light mode is installed first when it is not (with its own confirmation). A running light-mode session is refused (end it with `omarkable stop`), so no file changes during the copy.
6. **The reMarkable's automatic updates**: while they are on, the installer explains that the reMarkable updater writes every new release into the slot full mode uses, and asks you to type `OFF` (recommended: `[General] AutoUpdate=false`, the old value recorded on the tablet) or `KEEP`.
7. **Copies the omarkable files** with `full/`, and (unless `--kernel stock`) the two kernel files to `/home/root/omarkable/full/kernel/<tag>` (each renamed into place only after its sha256 matched on the tablet).
8. **Builds full mode's image** on the tablet (`full/install-full.sh prepare --kernel stock|omarkable --execute`, about 7 minutes on the test tablet, allow up to 30, writes only under `/home/root/omarkable/full`; asks "Build it now?" first). The image carries its own SSH host key, made for this image. It ends with the room left in the slot's budget for packages you add in light mode before a full install: `You have N MiB left for packages you add in light mode before installing full mode.` (376 MiB on a fresh 1.0.1290 install, 2675 of 3051 MiB used; about 350 MiB of packages by name, 700 MiB with their dependencies, went over it). Over the budget it stops and names what to remove (exit code 20).
9. **Shows the plan** of the slot write (`install-full.sh plan --kernel ...`: the image's kernel, the five-source slot identity, counters, the image, what is backed up) and asks you to type `FULL`.
10. **Writes the slot**: `install-full.sh install --execute --plan-id ID --confirm "ERASE root_b"` (backup of the slot first, verified; write; read-back; tree check on a read-only mount). Then it reads full mode's SSH host key from the install record on the tablet, over the already pinned connection, and pins it in `~/.ssh/omarkable_known_hosts` under the name `omarkable-full`.
11. **Puts full mode's home on the data partition**: `install-full.sh storage` (plan, then `--execute --plan-id ID --confirm "HOME root_b"`, covered by the typed `FULL`): `/home/omarkable/full-home/omk` on the reMarkable's 48 GB data partition, seeded from the slot's `/home/omk` and verified, and `OMK_STORAGE=data` in the slot, so the 4 GB slot holds only the system ([storage.md](storage.md)). A refusal leaves the home in the slot with a warning.
12. **Switches**: `install-full.sh switch` (plan, then `--execute --plan-id ID --confirm "BOOT root_b"`); the tablet restarts into full mode.
13. **Waits for full mode** over USB (up to 7 minutes, `--wait`), checked against its pinned key only, then for its boot acknowledgement: `omarkable-boot-ok` clears the slot's error counter once SSH, the USB network and the panel work. Without it the tablet returns to the reMarkable OS by itself, and the installer stops with exit code 17 and points at [recovery.md](recovery.md). Then it reports which kernel full mode runs (`uname -r`).

**How long it takes with base image v1.0.736** (VERIFIED on the test tablet on 2026-12-28 in the afternoon, reMarkable OS 3.29.1.0, from a fresh clone at v1.0.746, after `./uninstall-omarchy.sh --all` (213 s), the backup skipped, the 1409 MB image already in the computer's cache): full mode acknowledged its start after 776 s (12.9 minutes): the copy to the tablet 2.4 (9.7 MB/s), the tablet's own pieces and the slot image 5.2 (unpacking 2.0 of them), writing the slot with its read-back 2.4, the home and the data apps 1.5, the launcher, the switch and the first start 1.1. Then, online, the installer ran Omarchy's update (63 s) and installed what the image leaves out, 1Password, its CLI and Claude Code, on the data partition (117 s): exit 0 after 957 s (16.0 minutes). `omarkable update` there needs the public repository (it says so and goes on). The first-run wizard took about a minute by keyboard, and `omarkable update --yes` 37 s to the current main. Details: [install-speed.md](install-speed.md) section 8.

**How long it takes** (VERIFIED on the test tablet after `./uninstall-omarchy.sh --all` on 2026-12-28, reMarkable OS 3.29.1.0, from a fresh clone, the backup of the spare slot skipped as the installer suggests): the image method 15.3 minutes with the image in the computer's cache (the download took 60 s more): the copy to the tablet 3.3, the tablet's own pieces and the slot image 6.1, writing the slot with its read-back 2.3, the home and the data apps 1.8, the launcher, the switch and the first start 1.3. The on-tablet method 28.8 minutes with the Arch Linux ARM tarball in the cache: light mode 15.9 (the tarball copy included), full mode's image 6.7, writing the slot 2.6, the home 2.0, the launcher, the switch and the first start 1.1; with light mode already installed about 14 (13.5 measured on 2026-12-29 with 1.0.1290 after light mode took 15.9, the image build 7.1 of them). The installer prints the same numbers: about 30 minutes (or about 14) in the method question, about 7 minutes (allow up to 30) at step 8. Backing up the spare slot first adds about 5 to 14 minutes (304 s for an omarkable root_a and 830 s in another run, both 2027-01-01), so a reinstall that backed it up took 1010 s; the step that writes the slot says about 8 to 17 minutes with the backup and about 3 without it. Full mode answers about 20 seconds after the restart either way. Before the install-speed changes (two installs on 2026-12-27, reMarkable OS 3.29.1.0, the Arch Linux ARM download already in the computer's cache: exit 0 in 38 minutes from a plain reMarkable tablet, and in 35 minutes on a rerun after a failed first try whose root was already extracted): light mode about 15 minutes (13.4 on a rerun over an extracted root), copying the files and the kernel under a minute, full mode's image (step 8) 7 to 7.5 minutes, the backup of the spare slot 8.5 to 8.7 minutes, writing it with the read-back and tree check 2.6 minutes, the home on the data partition 1.9 minutes, the launcher seconds, the switch and the first start about a minute (full mode answers about 20 seconds after the restart). With light mode already installed, about 21 minutes.

When full mode already runs and its home is still in the slot, the installer shows `omarkable-storage setup`'s plan and asks you to type `HOME` to move it (Enter keeps it; `OMK_CONFIRM_HOME=HOME` without a terminal).

The typed answers (`OFF`/`KEEP`, `FULL`) are never given by `--yes`. A script or test without a terminal can supply them as `OMK_AUTO_UPDATE=off` and `OMK_CONFIRM_FULL=FULL` in the environment; never set them for someone else's tablet. When the tablet already runs full mode, the installer checks it and says how to install a newer version (Reboot into reMarkable, then run it again).

Log in to full mode with its own identity:

```
ssh -i ~/.ssh/omarkable_ed25519 -o HostKeyAlias=omarkable-full -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1
```

## Options

| Option | What it does |
| --- | --- |
| `--light` | Light mode: beside the stock reMarkable OS, in `/home/root/omarkable`; a reboot returns to the stock software. |
| `--full` | Full mode: the spare A/B system slot (section "Full mode"). Asks you to type `OFF`/`KEEP` and `FULL` (never answered by `--yes`). Exit code 14 if this copy has no `full/install-full.sh`. |
| `--method image\|tablet` | Full mode only: `image` downloads the latest signed base image for the tablet's reMarkable OS from the image mirrors (`host/image-mirrors.conf`; the first mirror, then the next on a missing index, a bad signature or a bad download), and the tablet adds only its own pieces (a new SSH host key, machine-id and pacman keyring, reMarkable's files from its running slot, Wi-Fi, your key); light mode is not needed. `tablet` builds the system on the tablet from light mode's (today's path). Both are shown with their estimated times; the default is `image` whenever a mirror offers an image for this tablet, otherwise `tablet`. After an image install the installer runs `omarkable update` and Omarchy's update in full mode when it has internet (never fatal). [images.md](images.md) |
| `--bootloader-align yes\|no\|ask` | Full mode only: when full mode's bootloader differs from the reMarkable OS's (after a reMarkable update), copy the reMarkable OS's own into full mode's boot partition, so the reMarkable passcode opens your files there. `ask` (the default) asks once before FULL, default yes; `yes` copies without asking; `no` copies nothing and is remembered on the tablet for later switches. A run with `--yes` copies only with `yes`. Only a bootloader omarkable lists byte for byte (`full/lib/imx-boot.sha256`) is copied; `OMK_BOOTLOADER_ALIGN` does the same for scripts. [bootloader-align.md](bootloader-align.md) |
| `--kernel stock\|omarkable` | Full mode only: the kernel it starts. `omarkable` (the default) is omarkable's kernel from the pinned release (section "Full mode"); `stock` is reMarkable's own. With any other mode it is a usage error (2). `OMK_KERNEL_DIR=DIR` takes the kernel files from DIR instead of downloading them. |
| `--uninstall` | The same as `./uninstall-omarchy.sh --light`. |
| `--update` | Sends this copy's version to an installed tablet and installs it with the tablet's own updater (section "Updating"). Takes only `--host`, `--key`, `--dry-run` and `--yes`. |
| `--download-only` | Only downloads and checks the root tarball; no tablet needed. |
| `-n`, `--dry-run` | Changes nothing on this computer or the tablet. When key login already works it still runs the read-only tablet checks, and runs the tablet installer in its own dry-run mode (`OMK_DRY_RUN=1`) if the tablet already holds the current files. |
| `-y`, `--yes` | Answers yes to confirmations (and picks light mode when no mode is given). It never answers the password prompt, the Wi-Fi recheck or a typed confirmation (`FULL`, `OFF`/`KEEP`, and the uninstaller's words); on a reMarkable OS version that is not on the tested list it answers the one `Continue? [Y/n]` after the warning. It leaves `~/.ssh/config` alone unless `--ssh-alias` is given too. |
| `--ssh-alias` | Adds the `ssh omarkable` alias (below) without asking. Without it an install asks, default yes. `./install-omarchy.sh --add-key --ssh-alias` adds it for the system the tablet runs now (light mode's reMarkable side or full mode) without a reinstall. |
| `--host HOST` | Another address for the tablet (for example its Wi-Fi address after `rm-ssh-over-wlan on`). The first connection then trusts the tablet's identity over the network; prefer the cable. |
| `--key FILE` | Another SSH key (created if missing). |
| `--add-key [FILE]` | Adds your own SSH public key `FILE` to root's logins on the system the tablet runs (the reMarkable side, or full mode's `/root/.ssh`). Without `FILE` it lists the keys found (below) and asks about each, default no. A private key is refused. With `FILE` it then asks whether the lock screen's Forgot PIN? lines should name that key (`Name ~/.ssh/NAME in the lock screen's Forgot PIN? help as your key? [Y/n]`; Enter or `--yes` records it in `state/install.env`, later installs keep it). |
| `--wait SECONDS` | How long to wait for the tablet (default 180; 0 checks once) and, in full mode and the uninstaller, for a restart (default 420). |
| `--allow-untested-os` | Answers the untested-release question with yes, like `--yes` does (kept for scripts). Every reMarkable OS release installs, light mode and full mode's on-tablet build alike: on one that is not on the tested list the installer says so in one warning (whether the display check passed or could not run), asks `Continue? [Y/n]` (Enter goes on, `n` stops before anything is written), and only a release whose display engine lacks an entry point the bridge needs is refused ([compat.md](compat.md)); full mode's own checks on the tablet then refuse only a missing capability. |
| `-v`, `--verbose` | More detail. Normal output hides the tablet's Wi-Fi network name (`Wi-Fi: connected (name and address hidden ...)`) and the addresses on your own network (`WIFI-ADDRESS`, `WIFI-GATEWAY`, `HOST` for a `--host` address), so a log can be pasted into an issue; `--verbose` shows them. The USB address `10.11.99.1` is always shown. |
| `-h`, `--help` | Usage and exit codes. |

## Exit codes

| Code | Meaning | What to do |
| --- | --- | --- |
| 0 | Done, or nothing to do. | |
| 1 | Unexpected error. | Rerun with `--verbose` and report the output. |
| 2 | Wrong command-line option. | See `--help`. |
| 3 | A tool is missing on this computer. | Install what the message names. |
| 4 | The tablet does not answer, or answers but refuses SSH (Developer Mode off). | Cable, wake the tablet, Developer Mode. |
| 5 | SSH login or key problem: wrong password three times, or the tablet's identity changed. | After a reset or OS update: `ssh-keygen -R 10.11.99.1 -f ~/.ssh/omarkable_known_hosts`, then rerun. |
| 6 | Not a reMarkable Paper Pro. | omarkable supports only the Paper Pro. |
| 7 | reMarkable OS version refused: its display engine lacks an entry point the bridge needs, or you answered n to `Continue? [Y/n]` on an untested version. | See "A reMarkable OS omarkable does not support yet" below. |
| 8 | Not enough free space on the tablet. | Free the amount the message names. |
| 9 | Battery below 30% and not charging. | Charge, or connect power. |
| 10 | Download or checksum failed (the root tarball, or omarkable's kernel files against `full/kernel-pin.env`). | Check this computer's internet; rerun to resume. |
| 11 | Copying files to the tablet failed. | The old files on the tablet are kept; check the cable and rerun. |
| 12 | The installer on the tablet failed. | Its message is shown above; nothing is left half-enabled. |
| 13 | You said no (or a confirmation got no answer). | |
| 14 | This copy of omarkable has no full mode (`full/install-full.sh`). | Update your copy, or use light mode. |
| 15 | Uninstall failed or was partial. | Rerun the uninstaller; [recovery.md](recovery.md) section 7. |
| 16 | The tablet has no internet connection. | Join Wi-Fi on the tablet and rerun. |
| 17 | Full mode did not start (the tablet went back to the reMarkable OS, or does not answer after the restart), or did not acknowledge its start. | [recovery.md](recovery.md) sections 3 and 4. |
| 18 | The tablet runs the other system for this command (light mode or `--light` while full mode runs). | Go back to the reMarkable OS first (Reboot into reMarkable), or use `--full`/`--all`. |
| 19 | The SSH key file is not on this computer while the tablet runs full mode (full mode takes only a key login); the message names the file. | Name your key with `--key FILE`. No key left: go back to the reMarkable OS (Reboot into reMarkable) and rerun; there it makes a new key with the tablet's password. |
| 20 | Full mode's system does not fit its slot (`install-full.sh prepare` exit code 7): the packages you installed in light mode that take the most room are named above the line `The full-mode system is too large for its slot. Remove the packages listed above and run the install again.` Nothing outside `/home/root/omarkable/full` was changed. | Remove them in light mode's terminal with the command printed above, then run the install again. |
| 130 | Interrupted (Ctrl-C). | Rerun to finish. |

## Safety and privacy

- Light mode never changes the stock reMarkable system: everything goes into `/home/root/omarkable/` on the tablet, and a reboot returns to the stock software.
- The computer side of the installer never stops the reMarkable app and never remounts the system read-write. Only full mode's switch (after your typed `FULL`) and the uninstaller's way back from full mode (after your typed `reMarkable`) restart the tablet.
- Full mode writes only the inactive system slot, after a verified backup of it, and the reMarkable OS stays on the other slot ([full-mode.md](full-mode.md)).
- The tablet's password is typed into a hidden prompt and handed to `ssh` for one login through a small helper that reads it from that one process's environment: it is never on a command line, in a file or in a log, and it is forgotten right after the key is added.
- The key, the pinned identities (the reMarkable OS's under `10.11.99.1`, full mode's under `omarkable-full`) and the cache stay on your computer: `~/.ssh/omarkable_ed25519`, `~/.ssh/omarkable_known_hosts`, `~/.cache/omarkable/`, `~/.config/omarkable/tablet.env`.
- The installer uses `-F /dev/null`, so your own `~/.ssh/config` does not affect it.

## Your tablet key

- The installer makes `~/.ssh/omarkable_ed25519` (Ed25519, no passphrase, used only for the tablet) and adds it to root's logins on the tablet with the root password, once. It stays in `~/.ssh` on purpose: it survives deleting or cloning this repository again, and it never sits in a folder people zip, share or push. Every install ends with `Your tablet key: ~/.ssh/omarkable_ed25519 (keep it; it is how you get root on the tablet, e.g. to reset a forgotten PIN)`.
- The install records the key's name and fingerprint on the tablet (`state/install.env`, read by the lock screen's Forgot PIN? lines) and on this computer (`OMK_SSH_KEY` and `OMK_SSH_KEY_FINGERPRINT` in `~/.config/omarkable/tablet.env`).
- The `ssh omarkable` alias: after you confirm the install, the installer asks `Add it to ~/.ssh/config (a marked Host block; the uninstaller removes it)? [Y/n]` (Enter adds it; no answer does not; `--yes` adds it only with `--ssh-alias`). A full install asks at the same point but writes the full-mode block only once full mode answers after its restart; until then, and after a refused or failed install, the block stays as it was. The block goes at the top of `~/.ssh/config`, between `# >>> omarkable ssh alias (light mode)` (or `full mode`) and `# <<< omarkable ssh alias`: `Host omarkable`, `HostName 10.11.99.1`, `User root`, `IdentityFile` the tablet key, `IdentitiesOnly yes`, `UserKnownHostsFile ~/.ssh/omarkable_known_hosts`, `HostKeyAlias` the identity the installer pinned (`10.11.99.1` for the reMarkable side, `omarkable-full` for full mode), `StrictHostKeyChecking yes`, and a closing `Host *` so the rest of the file applies to every host as before. `ssh omarkable` then reaches the tablet whatever `~/.ssh/known_hosts` holds for `10.11.99.1`, and the lock screen's Forgot PIN? lines say `ssh omarkable omarkable pin reset`. A rerun changes nothing; a full install points an existing block at full mode without asking; your own `Host omarkable` and a `~/.ssh/config` that is a symbolic link are left alone (the installer prints the block). `./uninstall-omarchy.sh` removes the block when it removes the mode the block reaches, or with `--all`, and leaves the rest of the file as it was.
- Full mode accepts keys only, never the root password: losing every key that is in root's `authorized_keys` locks root out of full mode (light mode and the reMarkable side still work). On the tablet, `omarkable keys list` shows the keys (number, type, size, fingerprint, comment; the installer's is marked) and `omarkable keys remove N` takes one away (asks first, keeps `authorized_keys.omk-bak`, never removes the last one).
- The repository refuses keys: `.gitignore` keeps the usual names out (`*_ed25519`, `*_ecdsa`, `*_rsa`, `*_sk`, `id_*`, `*.key`, `*.pem`, `*.ppk`, `keys/`), and `tools/check-no-keys.sh` (run by `tools/test-all.sh`) fails on any private key block in a file that could be committed, whatever its name.

### Your own keys

After you confirm the install (and with `--add-key` later), the installer looks for your public keys: `~/.ssh/id_ed25519.pub`, `id_ecdsa.pub`, `id_ed25519_sk.pub`, `id_ecdsa_sk.pub` (FIDO security keys), `id_mldsa44_ed25519.pub`, `id_rsa.pub` when it has 3072 bits or more, and the keys `ssh-add -L` offers. An RSA key under 3072 bits is not offered, but the installer names it, says why and prints the command that adds it anyway (`./install-omarchy.sh --add-key ~/.ssh/id_rsa.pub`): a key you name with `--add-key` is added whatever its size (the tablet's SSH server accepts 2048-bit RSA), with a note that an ed25519 key or RSA with 3072 bits or more is safer. It lists each with its type, size and comment and asks `Add ... to the tablet? [y/N]`; only a `y` adds it. `--yes` never adds one (it says so), and it never reads or sends a private key. Keys added on the reMarkable side go along into full mode when you install it, like the installer's key.

## SSH and post-quantum safety

Checked 2026-12-27 against the OpenSSH release notes and on a tablet in full mode.

- Key exchange: full mode runs OpenSSH 10.6p2. Its default key exchange is the hybrid post-quantum `mlkem768x25519-sha256` (ML-KEM-768 with X25519), which protects a recorded session against decryption by a future quantum computer. VERIFIED from a Mac with macOS's own OpenSSH 10.3p1: `ssh -vv` printed `kex: algorithm: mlkem768x25519-sha256`.
- The installer puts the post-quantum hybrids its own ssh knows (`ssh -Q kex`: `mlkem768x25519-sha256`, `sntrup761x25519-sha512`) at the head of ssh's list with the `^` form, after checking the option with `ssh -G`; full mode's sshd does the same (`KexAlgorithms ^mlkem768x25519-sha256,sntrup761x25519-sha512` in `full/overlay/etc/ssh/sshd_config.d/10-omarkable.conf`; `sshd -T` on the tablet shows them first, then the classic ones). They are preferred, not required: Ubuntu 22.04 (OpenSSH 8.9) and Debian 12 (9.2) have no ML-KEM, so pinning it alone would lock those computers out. OpenSSH 10.6's sshd logs a warning for a session without post-quantum key exchange (`WarnWeakCrypto`, on by default).
- Signatures: OpenSSH 10.6 added the hybrid post-quantum signature `ssh-mldsa44-ed25519` (ML-DSA-44 with Ed25519), and full mode's sshd accepts it for user keys. macOS 27's own OpenSSH 10.3p1 can neither make nor use such a key, and the reMarkable side's sshd is reMarkable's, so the installer key stays Ed25519, the strongest type every side supports. A computer with OpenSSH 10.6 or newer can add an `ssh-mldsa44-ed25519` key of its own to full mode with `--add-key`. The signature only matters while you log in; what a quantum computer could break later is the recorded session, and that is the key exchange above.
- archlinuxarm.org serves the tarball and its MD5 over plain HTTP. The MD5 check catches a damaged download, not a deliberately altered one; if that matters to you, check the GPG signature published next to it (`ArchLinuxARM-aarch64-latest.tar.gz.sig`) yourself.
- reMarkable's display software, waveforms and firmware are never downloaded or shipped by this project: the tablet-side installer uses the copies already on your tablet, and they never leave it.

## Undo

```
./uninstall-omarchy.sh --light     # light mode (typed REMOVE)
./uninstall-omarchy.sh --full      # full mode: back to the reMarkable OS, its slot restored (typed reMarkable, RESTORE root_b)
./uninstall-omarchy.sh --all       # both
./uninstall-omarchy.sh --all --dry-run
```

What `RESTORE root_b` puts back depends on whether the install kept a copy of the spare slot (the installer asks `Keep an exact copy of root_b first? [y/N]`, and suggests no):

- with that copy: the reMarkable release the slot held before omarkable, checked by sha256 as it is written back;
- without it (the default): a copy of the reMarkable slot the tablet runs now (`source=running` in the plan), so both slots end on the same reMarkable release, the one running now, not the earlier one.

`--all` from full mode took 3.4 minutes on the test tablet on 2026-12-28 with a backup of the spare slot to write back (203 s: the restart 31, the restore 89, the light removal 23), and 3.1 minutes without one (186 s: root_b rebuilt as a copy of the running reMarkable slot in 108 s).

What each mode does, what stays, and every failure state: [recovery.md](recovery.md), section 2. `--full` and `--all` end with a question about full mode's own files in `/home/omarkable` on the data partition: type `REMOVE DATA` to delete them, Enter keeps them (the default; `OMK_CONFIRM_REMOVE_DATA` without a terminal, never `--yes`). Options: `--dry-run`, `--host`, `--key`, `--wait`, `--verbose`; `--yes` answers none of its typed questions (`OMK_CONFIRM_REMARKABLE`, `OMK_CONFIRM_RESTORE`, `OMK_CONFIRM_REMOVE` supply them without a terminal). Exit codes as above (13 declined, 15 partial, 17 no answer after a restart, 18 `--light` while full mode runs, 19 the key file is not on this computer).

- A plain reMarkable again, with reMarkable's own software freshly installed on one or both slots (omarkable taken off first): `./reMarkable-clean-wipe.sh --dry-run`, then `./reMarkable-clean-wipe.sh` (the release reMarkable's own update service offers the tablet, fetched by the tablet itself) or `./reMarkable-clean-wipe.sh --image FILE [--both]` with a file from reMarkable ([recovery.md](recovery.md), section 13, with its exit codes).
- Leaving light mode without removing it: restart the tablet.
- Your key on the tablet: delete its line (ending in `omarkable`) from `/home/root/.ssh/authorized_keys`.
- This computer: delete `~/.ssh/omarkable_ed25519*`, `~/.ssh/omarkable_known_hosts`, `~/.cache/omarkable/` and `~/.config/omarkable/`.

## Developer Mode, reMarkable updates and new releases

Turning on Developer Mode erases the tablet (a factory reset, reMarkable's [developer mode article](https://support.remarkable.com/s/article/Developer-mode)). A reset tablet has automatic updates on (the factory default), so once it is on Wi-Fi it downloads the newest release of its channel and installs it at the next restart. reMarkable's article does not say the setup forces an update; what decides the version is that default and the channel: on 2026-12-31 the newest Paper Pro release was 3.29.1.0, and 3.30 (3.30.0.121, reMarkable kernel 6.18) went only to tablets in reMarkable's beta program (Settings > General > Software > Beta, tied to the reMarkable account).

omarkable works on any reMarkable OS release that has what full mode needs (the installer checks). Tested on 3.29.1.0 (production) and 3.30.0.121 (beta). On a release outside the installer's tested list (3.30.0.121 included for now), it warns once and asks `Continue? [Y/n]`: Enter goes on, `n` stops before anything is written (exit code 7), `--yes` answers yes. What it checks on such a release ([compat.md](compat.md)):

- Light mode: goes on when the release's display engine has every entry point the bridge uses (the installer says so: "not yet tested ..., swapBuffers ABI 3"). 3.30.0.121 has them.
- Full mode: goes on when every stock capability full mode needs is there; the plan says `stock_base=unreviewed` and that the release was not yet started on a tablet. When the release runs another reMarkable kernel than the one omarkable's own kernel was built beside (3.30 runs 6.18.37, omk8 is 6.12.49 from 3.29.1.0's source), the installer uses reMarkable's own kernel and says so; `--kernel omarkable` is refused there. A first start that fails goes back to the reMarkable by itself.

On reMarkable OS 3.30 (3.30.0.121, tested on a tablet on 2027-01-01):

- Kernel: 3.30 runs reMarkable's own 6.18 kernel, so omarkable's fixes for charging while asleep and Bluetooth sleep wait until reMarkable publishes its kernel source; so do the tablet as a USB drive and Graphics acceleration, which need omarkable's kernel.
- Passcode: if you use a reMarkable passcode, unlock your reMarkable on its own lock screen before running the installer so your computer can reach it over USB. On 3.30, full mode opens your files with a passcode only through the same bootloader as the reMarkable OS: the installer asks `Use the same bootloader as your reMarkable OS for full mode? [Y/n]` before FULL and copies it on yes (`--bootloader-align yes|no|ask`, [bootloader-align.md](bootloader-align.md) section 4a). Without the copy, full mode uses none of your 7 tries, even if you turned the passcode off again; choose Skip on the "Files are safe. Rerun the installer" screen to start with a temporary home folder, and run the installer again to fix it. Where full mode does start through the same boot files, the first screen is the passcode pad; omarkable stops asking after 3 wrong passcodes, because the reMarkable locks after 7 in a row.

On an older reMarkable OS (3.26.0.68 to 3.29.0.153 checked off the tablet, not yet started on one; [compat.md](compat.md#older-releases-checked-2027-01-01-off-the-tablet)): the installer asks the same `Continue? [Y/n]`, full mode gets reMarkable's own kernel of that release (no charging while asleep, USB drive or Graphics acceleration), and from 1.0.1355 the install uses the base image by default (its `min_remarkable_os` is 3.26.0.68; earlier images started at 3.29.1.0). Updating the reMarkable to 3.29.1.0 first gets omarkable's kernel.

### A reMarkable OS omarkable does not support yet

When the installer refuses a release (exit 7, a `BLOCKED:` line in full mode), the message names the missing piece. What you can do:

1. Use light mode if it is accepted (it never changes the reMarkable system), and wait for an omarkable update that supports the release (each new reMarkable release is checked off the tablet, [compat.md](compat.md)).
2. To stay on a release omarkable supports, switch automatic updates off (Settings > General > Software > Version) and leave the beta program before you turn on Developer Mode or right after the reset, before the tablet downloads an update.
3. Going back to 3.29.1.0 from a newer release: reMarkable's own update channel does not offer a downgrade, and its USB recovery (`rm_recover`) installs the newest release. The community tool [codexctl](https://github.com/Jayy001/codexctl) installs a chosen release through the tablet's own updater (`codexctl download 3.29.1.0 --hardware rmpp`, then `codexctl install <file>`), which writes the inactive slot and its bootloader the way a reMarkable update does. It is not supported by reMarkable and omarkable has not tested a downgrade with it; a tablet with full mode installed must first leave it (`./uninstall-omarchy.sh --full`), because the inactive slot is omarkable's.

## Updating

An installed tablet updates itself: `omarkable update` on the tablet, or Omarchy menu > Update > omarkable ([Updates](guide/updates.md)). From this computer, `./install-omarchy.sh --update` sends this checkout's version to the tablet over the cable or Wi-Fi and installs it with the tablet's own updater (`tools/push-update.sh`; `--host`, `--key`, `--dry-run` and `--yes` apply). How it works: [update.md](update.md).

## Versions

One number names an omarkable version everywhere: the build number. A release is a build we publish, and its
number is the build number: the release tagged `v1.0.870` is build 870, and every screen shows it as
**omarkable 1.0.870** (`omarkable version`, About this tablet and `fastfetch`, Settings > Update, the update
menu, the installers). The beta releases `v1.0` to `v1.0.7` keep their names; numbers only go up, so every
comparison still holds (1.0.870 is above 1.0.7, and every tablet compares builds, never release names).

Behind the short number sits the whole version, `vTRAIN.N-SHA7`, for example `v1.0.612-3eae645`, shown
only where details belong (`omarkable version --long`, the Build line of About, the Details row of
Settings > Update and of the update menu, `--verbose` on the computer):

- `TRAIN` is the file `TRAIN` at the top of the repository (`1.0`). It changes only when the owner says so.
- `N` is `git rev-list --count HEAD` of the commit that was installed, plus the number in the file `NBASE` at the top of the repository when there is one (written into the public repository by each publish, docs/publishing.md, so a public build shows the same number as the development build of the same source and keeps growing past the beta builds): it grows with every commit and is the only part that moves.
- `SHA7` is that commit's short hash. `-dirty` follows it when tracked files had uncommitted changes (untracked files do not count).

`tools/version.sh` prints it for a checkout (`--train`, `--n`, `--sha`, `--id` for `1.0.612`, `--json`, `--strict` refuses a dirty tree, `--write FILE`). A copy without `.git` (a release download) reads its own `VERSION` file instead.

The tablet has no `.git`, so the version travels as one file, the only source on the tablet:

1. The host installer writes the line to `VERSION` at the top of the checkout (ignored by git) and pushes it with the payload: `/home/root/omarkable/payload/VERSION`. The dev loop (`device/omk-sync.sh`) pushes the same line for the checkout it syncs.
2. `install-light.sh` copies it into the root as `/usr/local/share/omarkable/VERSION` and prints `installing omarkable 1.0.612; installed now: <the previous version>` and, at the end, `installed omarkable 1.0.612`. Full mode's slot is built from that root, and `install-full.sh` records the version in the install marker `full/state/installed-root_b.env` (`omarkable_version=`, shown by `install-full.sh status`).
3. Every reader on the tablet uses that file: `omarkable-version` (both modes, inside the root: `--pretty` for `omarkable 1.0.612`, `--long` for `omarkable v1.0.612-3eae645`, `--id`, `--sha`, `--json`), `omarkable version [--long]` (inside the root, and in light mode on the reMarkable side), the About screen and `fastfetch` (the OS row, `omarkable 1.0.612 on Arch Linux ARM`, in bold, and the Build row under it, `v1.0.612-3eae645`), `neofetch` (fastfetch under that name while neofetch itself is not installed) and `/etc/os-release` in the omarkable root (`PRETTY_NAME="omarkable 1.0.612"`, `VERSION="1.0.612 (3eae645)"`, `VERSION_ID=1.0.612`, `BUILD_ID=3eae645`), which `omarkable-version --write-os-release` writes at setup, at every install and sync, and after pacman replaces it. The reMarkable side's own `/etc/os-release` is never written (the writer refuses it).

## For developers

- `tests/host/run.sh` runs the whole flow against fake `ssh`, `scp`, `curl`, `ssh-keygen` and checksum tools that act like the tablet (fresh install, rerun, dry runs, every refusal, password retries, resume, uninstall, full mode), once with BSD-style and once with GNU-style tools, under every bash it finds (macOS bash 3.2 and bash 4 or newer). `-k` keeps the work folder. The fake tablet runs either the reMarkable OS or full mode (`devcfg/os`), each with its own host key and tree; `tests/host/fakes/install-full.sh` answers with the real `install-full.sh` command line, plan ids, typed phrases and markers (the real script's logic is tested by `full/tests/test-install-full.sh`). Cases cover the full install, `--yes` without typed answers, the environment answers, light mode installed first, the automatic fallback (17), a foreign full-mode key (5), a failing prepare, dry runs, the kernel choice (`--kernel omarkable` with its files checked, copied and passed on, the stock default, a wrong file, the download with a fake `gh` and its cache, no `gh`), and every uninstall path; the real `device/uninstall-light.sh` runs once against a sandbox, and the real `device/omk-sync.sh` once against a fake full-mode tablet (the push carries `install-full.sh`, the kernel pin, the slot library, `omarkable-kernel` and the checkout's version as `share/VERSION`; `device/omk-apply.sh _slot-files` installs them as `prepare` lays them out, and a second run changes nothing).
- The scripts that run on the tablet for the installer live in `host/remote/` (POSIX sh, BusyBox tools); `device/` belongs to the tablet-side install.
- Interface for the tablet-side scripts: `install-light.sh` and `uninstall-light.sh` get `OMK_YES=1` with `--yes` and `OMK_DRY_RUN=1` with `--dry-run`; `uninstall-light.sh` gets `OMK_UNINSTALL_ALL=1` from `--all`. `full/install-full.sh` is driven with its own command line (`prepare --kernel K --execute`, `plan --kernel K`, `install|switch|uninstall --execute --plan-id ID --confirm PHRASE`, `--auto-update off|keep`); the host reads `PLAN_ID=`, `target_slot=`, `NOTHING_TO_DO:`, `OMK_FULL_REBOOT_QUEUED` and `OMK_FULL_UNINSTALLED` from its output and `host_key_ed25519=` from `full/state/installed-root_<slot>.env`, and puts omarkable's kernel files in `full/kernel/<tag>/` (names and sha256 from `full/kernel-pin.env`). `host/remote/full-check.sh` prints `kernel_release=` in full mode. `/home/root/omarkable/state/network.env` holds `OMK_WIFI_IP`, `OMK_WIFI_ADDR`, `OMK_WIFI_GATEWAY`, `OMK_WIFI_SSID`, `OMK_CONNECTIVITY`, `OMK_INTERNET` and `OMK_NET_CHECKED_AT`.

## Verified

2026-12-25, the project's Paper Pro (reMarkable OS 3.29.1.0) on a Mac over the USB cable, `--key` pointing at the key the tablet already trusted. The full round trip, in this order; the complete command output was kept by the maintainers, screenshots are grim inside the session (the maintainers' screenshots). Times are UTC.

| Step | Command | Result |
| --- | --- | --- |
| a) full mode back to the reMarkable OS, 03:10 | `ssh omk-full omarkable-reboot-to-remarkable --yes` | printed the automatic-update warning and `next start: root_a (boot partition 1)`; 50 s later `root=/dev/mmcblk0p2`, Codex Linux 3.29.1.0, xochitl active, `swu_applied=0`. Kernel wake lock taken for the agent's work. |
| b) uninstall everything, 03:13 | `./uninstall-omarchy.sh --all --dry-run`, then `printf 'RESTORE root_b\nREMOVE\n' \| ./uninstall-omarchy.sh --all` | dry run changed nothing. The real run pushed the payload, showed `install-full.sh uninstall`'s plan (`target_holds=omarkable`, `source=backup .../root_b-1.img.gz e29476f2...`, `PLAN_ID=4b5733c71baaf03f`), took the typed `RESTORE root_b`, wrote the backup back with a sha256 read-back, checked the slot read-only, put AutoUpdate back (`previous=absent`: key removed) and removed `full/`. The light step then stopped with exit code 15: an overlayfs work dir left by an earlier pen test held a character device the removal did not match. Fixed (every non-directory is removed now, test red first), rerun: `full mode is not installed`, typed `REMOVE`, `/home/root/omarkable: gone`, exit 0. |
| b) checked by hand, 03:18 | `grep . /sys/devices/platform/lpgpr/*`, `mmc extcsd read`, root_b mounted `ro,noload`, `dd \| sha256sum` | `root_part=a`, both counters 0, `swu_applied=0`, `PARTITION_CONFIG: 0x08`; root_b holds reMarkable 3.28.0.172 (the release that was there before omarkable) and its sha256 is `e29476f2087646f5...`, exactly the slot's sha256 recorded when full mode was first installed; no `AutoUpdate` key in `xochitl.conf`; `/home/root/omarkable` absent; xochitl active. A third `--all` run: nothing to remove, exit 0, nothing left behind. |
| c) fresh light install, 03:20 to 03:38 | `git merge origin/main` (already up to date at 8418014), `./install-omarchy-light.sh --yes` | exit 0 in about 18 minutes: tarball from the cache, root extracted, `setup-chroot.sh`, apps (bluetooth, defaults, fastfetch, localsend, pen), the off-screen sway test. The root has sway, quickshell (Omarchy Shell), omarchy 4.6.3, brave-bin, claude-code, xournalpp, aerc, yazi, lazygit, btop, neovim, tmux; 5176 MB. |
| c) light session, 03:39 | `omarkable start --timeout 600`, `omarkable exec grim /tmp/rt-light.png`, `omarkable stop` | session active, xochitl stopped, the transient unit file `/run/systemd/transient/omarkable-session.service` present (what the uninstaller checks); the panel showed the first-run wizard's welcome screen (`roundtrip-c-light-session.png`); after the stop xochitl active, no unit, no mount left. |
| d) full install, 03:40 to 04:00 | `OMK_CONFIRM_FULL=FULL OMK_AUTO_UPDATE=off ./install-omarchy-full.sh --yes` | `Type OFF ...: off (from OMK_AUTO_UPDATE)`; prepare in about 7 minutes (stage 3008 MiB of the 3051 MiB budget, image 2938 MiB used, Wi-Fi network converted, the slot's own SSH host key made); plan `PLAN_ID=83f74cb605e14e88`, `Type FULL ...: FULL (from OMK_CONFIRM_FULL)`; install: backup `root_b-1.img.gz` (227776 KiB, slot sha256 `e29476f2...` again), write, read-back, tree check, AutoUpdate off (`previous=absent` recorded); `pinned full mode's SSH identity as omarkable-full`; switch (`OMK_FULL_REBOOT_QUEUED`); `full mode answers at 10.11.99.1`, `boot acknowledged: root_b runs omarkable, its error counter is 0`; exit 0. |
| e) full mode, 04:00 | over the pinned alias: `/etc/os-release`, `/proc/cmdline`, lpgpr, `mmc extcsd read`, `systemctl`, `journalctl -u omarkable-boot-ok`, `ssh-keygen -lf` | `NAME="omarkable"`, `root=/dev/mmcblk0p3`, `root_part=b rootb_errcnt=0 swu_applied=1`, `PARTITION_CONFIG: 0x10`, `running` with no failed unit, `boot-ok: root_b acknowledged`, startup 16.3 s, `panel ready: 58 display interrupts`, 703 MiB of 1962 used; the host key's fingerprint on the tablet (`SHA256:pg9hBasI...`) is the one the installer pinned before the restart. |
| e) the GUI | grim as `omk` on `wayland-1` | first start: the first-run wizard (`roundtrip-e-full-firstrun.png`); with its window closed, the Omarchy Shell bar (menu, apps, workspaces 1 to 5 with the dot on 1, clock, weather, LocalSend, Wi-Fi, front light 39 %, battery 100 %, settings) over the logo wallpaper (`roundtrip-e-full-desktop.png`); `omarkable-grid apps`: Terminal, Omawrite, KOReader, Xournal++, Brave, Files, Mail, LocalSend, Settings, About this tablet, btop++, Neovim, uuctl, Zathura (`roundtrip-e-full-app-grid.png`). The grid was closed and the wizard opened again, so the tablet was left in full mode with the session on the first-run welcome screen (`roundtrip-e-full-final-state.png`). |
| e) reruns from full mode | `./install-omarchy-full.sh`, `./uninstall-omarchy.sh --all --dry-run` | "installed and running on root_b (boot acknowledged: yes) ... Nothing to do", exit 0; the dry run says it would restart into the reMarkable OS first and changes nothing, exit 0. |

2026-12-28, the same tablet and Mac, a fresh clone of `main` (later `wip/installtest` with the fixes below), the installers with `--key`; every run timed from the transcript (the full timetable: [install-speed.md](install-speed.md) section 8).

| Step | Command | Result |
| --- | --- | --- |
| uninstall from full mode | `./uninstall-omarchy.sh --all` (reMarkable, RESTORE root_b, REMOVE DATA, REMOVE) | exit 0 in 203 s; the notebooks byte for byte as before (file list and content hashes) |
| install, image method | `./install-omarchy-full.sh` (Enter at the method question: the base image; OFF; y; n to the backup; FULL) | the first three runs stopped and were fixed with tests that failed first: setcap cannot store capabilities on the reMarkable's /home, the image stores every file as root (a temporary home at the first start), BusyBox `chown -R` follows symlinks ([images.md](images.md) section 7). The fourth: exit 0 in 915 s, the home on the data partition, no failed unit |
| first start | taps on the panel: PIN 111111, PC style, reMarkable key, English (US), right hand, New York | about 70 s; the summary showed every answer |
| update | `omarkable update --yes` (over a read-only deploy key, before the repository was public) | 32 s, v1.0.605 (the image) to v1.0.692 |
| uninstall again | `./uninstall-omarchy.sh --all` | exit 0 in 186 s (no backup: root_b copied from root_a), notebooks unchanged |
| install, on the tablet | `./install-omarchy-full.sh --method tablet` (y, OFF, y, n, FULL) | exit 0 in 1728 s, no failure |

Not covered by this run: `--full` on a tablet without light mode (light mode installed first; covered by the host tests only), the automatic fallback after a failed full-mode start (tests and section 11 of full-mode.md), `uninstall --full` without a backup (copying the running slot; device tests only), and a password bootstrap (the key was already trusted).

