# Base images: build, audit, sign, publish, install

A base image is the device-independent part of full mode's system slot, built once on a build host so a tablet does not have to build it. The host installer downloads the latest one for the tablet's reMarkable OS, and the tablet only adds its own pieces. Owner decisions of 2026-12-27; the measurements behind them are in [install-speed.md](install-speed.md).

Status: DESIGN plus VERIFIED host tests (`bash tools/tests/test-image.sh`, the base-image cases of `sh full/tests/test-install-full.sh`), one real image built and audited on the build VM and published on both mirrors (section 7), and VERIFIED installed from the mirrors on the test tablet on 2026-12-28: exit 0 in 15.3 minutes with the image already downloaded (section 7). A copy of image v1.0.764-04ce08b with its signed index is on the public repository's v1.0 GitHub release, the installer's last-resort source (section 5), VERIFIED by an anonymous download on 2026-12-28. Since 2027-01-01 every significant release ships its own image (docs/publishing.md); the current one is v1.0.1290-7d9c90b (section 7).

## 1. What is in a base image, and what never is

Built FROM SCRATCH (`tools/image/build.sh`), never from a tablet's root slot or light-mode root:

1. A fresh Arch Linux ARM root from the aarch64 tarball (`ArchLinuxARM-aarch64-latest.tar.gz`, checked against the MD5 archlinuxarm.org publishes; its sha256 goes into the build record).
2. Upstream Omarchy's packages and omarkable's payload, installed exactly as light mode installs them: `rootfs/setup-chroot.sh`, then every `apps/*/install.sh` in name order, in a chroot.
3. Full mode's device-independent steps, from `full/install-full.sh base-image` (the same functions `prepare` runs): the keep list and the leave-out lists (`full/keep.txt`, `slim-paths.txt`, `slim-packages.txt`), the packages a booted system needs, the overlay, the panel bridge binary (omarkable's own build), the masked and enabled units.

`install-full.sh base-image` refuses any source root without the marker `build.sh` writes into the root it extracted itself (`var/lib/omarkable/base-image-build`), and always refuses `/home/root/omarkable/root`, so a tablet's light-mode root can never become an image.

Never in an image (removed by `do_base_scrub`, then checked by `base_clean_check` and by `tools/image/audit.sh`):

| Never in the image | Made or copied on the tablet instead (`prepare --from-image`) |
| --- | --- |
| SSH host keys | a new ed25519 host key, pinned by the computer before the first start |
| machine-id (an empty file in the image) | a new machine-id |
| the pacman keyring (no master key, no trust database) | `pacman-key --init` and `--populate archlinuxarm` on the tablet; Omarchy's public packaging key ships as a file and is added and signed locally after its fingerprint is checked (`40DFB630FF42BCFFB047046CF0134EE680CAC571`) |
| Wi-Fi networks | converted from the reMarkable's NetworkManager keyfiles to iwd |
| authorized_keys | copied from the reMarkable side's `/home/root/.ssh/authorized_keys` |
| settings, logs, shell histories, caches, daemon state | the first-run wizard; nothing else |
| reMarkable's files: kernel, modules, firmware, waveforms, the display runtime | copied from the running reMarkable slot, as `prepare` does (`do_copy_stock`, `do_collect_vendor`, the stock manifest); omarkable never redistributes them |
| the kernel choice | `kernel_apply` on the tablet (omarkable's pinned kernel from its GitHub release, or `--kernel stock`) |
| the time zone (UTC in the image) | the reMarkable's own zone |

File capabilities travel as a list (`usr/lib/omarkable/full/base-caps.txt`, from `getcap -r`), because the stock BusyBox tar unpacks no extended attributes; the tablet puts them back with the image's own `setcap`.

## 2. Format

The image is a gzip-compressed tar of the base tree: `omarkable-base-VERSION-aarch64.tar.gz` (GNU tar format, sorted names, numeric owners, file times clamped to `SOURCE_DATE_EPOCH`, `gzip -n`), so rebuilding the same inputs gives the same bytes where the package mirrors serve the same packages. The stock reMarkable kernel has no loop device, so a tablet cannot mount an ext4 image file to add its own pieces; it unpacks the tar into the stage instead and builds the slot image there with the tested `mke2fs -d`, then the unchanged `plan`, typed FULL, `install` (write, read-back sha256, tree check) and `switch`. Writing a ready ext4 image straight to the slot and personalizing the mounted slot would save about 4 more minutes; that is a follow-up that needs its own safety review (it writes a mounted slot from the reMarkable side).

The signed index is plain text (no JSON tool needed on a computer), `index.txt` beside the images:

```
format=1
signed_utc=2026-12-27T22:00:00Z
image version=v1.0.605-eab0acd channel=stable file=omarkable-base-v1.0.605-eab0acd-aarch64.tar.gz sha256=<64 hex> size=<bytes> tree_kib=<KiB> created=<UTC> min_remarkable_os=3.29.1.0 tested_remarkable_os=3.29.1.0 sources=<URL>
```

One `image` line per image; any version may have one. `index.txt.sig` is its detached signature, `ssh-keygen -Y sign` with the namespace `omarkable-image` (ssh-keygen is on every Mac and Linux computer, so nothing is installed to check it). The public key is pinned in `host/image-signers` (an allowed signers file, identity `omarkable-images`). The private key never enters the repository (`~/.config/omarkable/image-signing_ed25519` on the publishing computer).

## 3. Build

On a Linux build host (never the operator's Mac), as root:

```sh
sudo tools/image/build.sh all --work /var/tmp/omarkable-image
```

Two kinds of builder run the same script, the same steps and the same audit:

1. **Native arm64, the preferred builder.** An arm64 Linux host runs the root's programs itself: no qemu, no binfmt. omarkable's is an RK3588S board (8 cores, 16 GB, 128 GB eMMC) running Arch Linux ARM, its pacman on Omarchy's stable channel like the tablet's root. It needs bash, tar, gzip, curl, md5sum, sha256sum, rsync, util-linux (`unshare`) and python3 (the owner check); on Arch Linux ARM all of them come with `base`, `rsync`, `curl` and `python`. The build record says `builder=aarch64 native`.
2. **x86_64 under qemu-user, the fallback.** It needs qemu-user binfmt for aarch64 (`sudo apt install qemu-user-static binfmt-support`), and every program of the root runs emulated, about four times slower in the package steps (section 7). The build record says `builder=x86_64 qemu-user`.

- The chroot runs in a private mount namespace (`unshare -m --propagation private`) with fresh proc, sysfs, devtmpfs, devpts and tmpfs instances on a private self-bind of the root, so nothing propagates back to the build host's own `/dev`, `/proc` or `/sys`. This is the same on both builders.
- On a shared host it runs under `nice -n 19`, `MAKEFLAGS=-j4` (`--jobs N`), and waits before each heavy step while the load is 6 or more.
- Version from `tools/version.sh` (or `--version`), `SOURCE_DATE_EPOCH` from the commit time of HEAD. A build host without the repository's history gets the tree by `git archive` and both values on the command line (`SOURCE_DATE_EPOCH=$(git log -1 --format=%ct) ... --version $(tools/version.sh)`).
- `--proprietary leave-out` (the default) or `include`: section 4b.
- Outputs in `WORK/out`: the archive, its `.sha256`, `build-VERSION.env` (version, channel, sha256, size, the tarball's sha256, the builder, what was left out, the seconds of each phase as `time_download_extract_s`, `time_setup_chroot_s`, `time_apps_s`, `time_base_image_s`, `time_archive_s`, `time_audit_s`, `time_sources_owners_s`), `audit-VERSION.txt`, `sources-VERSION.txt` (section 4b) and `owners-VERSION.txt`.
- Every build runs the audit; a finding deletes the archive and fails the build. Every build also runs the owner check (`tools/image/owners.py`): each path a package installed must keep the uid and gid its package's mtree record gives, and `/home/omk` with everything in it must be omk's; a difference fails the build (the first image stored every file as root, section 7).

## 4. Audit

`tools/image/audit.sh [--patterns FILE] [--allow FILE] ARCHIVE|DIR` fails on a machine-id, SSH host keys, any private key, a pacman keyring, authorized_keys, Wi-Fi networks, daemon state and omarkable settings, logs, shell histories, a filled package cache, reMarkable's files, personal app data in a home folder (reMarkable cloud, browser profiles, messengers, password managers, ssh, gnupg, keyrings), and every pattern of the leak scanner's pattern file over all file names and over the text files of `/etc`, `/root`, `/home`, `/var`, `/srv`, `/opt`, `/usr/local` and `/usr/lib/omarkable`. The pattern file holds the owner's names, network names and identifiers, so it is private and never in this repository: `build.sh` passes it when `OMK_AUDIT_PATTERNS` (and `OMK_AUDIT_ALLOW`) name it. Without it only the built-in checks run, and the report says so.

## 4b. Software that is not free, and the source offer

Decided by the owner on 2026-12-28: third-party software we may not pass on (1Password, 1password-cli, Claude Code and the like) stays out of the base image; DOOM1.WAD goes in (section 4c).

What is not under a free license, from the package metadata of the default set (`pacman -Si` on `[omarchy]` aarch64, 2026-12-28) and the app installers, is listed in `packages/proprietary.txt`:

| Name | App installer | License in its metadata |
| --- | --- | --- |
| claude-code | apps/defaults | LicenseRef-claude-code (Anthropic's commercial terms) |
| 1password | apps/defaults | LicenseRef-1Password-Proprietary |
| 1password-cli | apps/defaults | custom (1Password's terms) |
| aeblfdkhhhdcdjpifhhbdiojplfjncoa.crx (a file: 1Password's Brave extension from the Chrome Web Store) | apps/defaults (brave-setup.sh step 7) | LicenseRef-1Password-Proprietary |

DOOM1.WAD is not free software either (id Software's shareware terms, Debian non-free), but those terms let everyone copy and pass on the unmodified file, so it is not in the list and the image carries it (section 4c).

Every other `[omarchy]` name of the default set is under a free license (omarchy, omarchy-settings, omarchy-nvim, folio, plain, omaview, cliamp and omawrite MIT, omawrite's fonts OFL-1.1; quickshell LGPL-3.0-only; omarchy-keyring GPL-3.0-or-later; openai-codex and herdr Apache-2.0; brave-bin MPL2, BSD and Chromium's BSD-style license), and so is every Arch Linux ARM package (the sources manifest lists each license).

`tools/image/build.sh --proprietary leave-out` (the default; `OMK_IMAGE_PROPRIETARY`) passes these names to every app installer as `OMK_LEAVE_OUT`, so apps/defaults installs the rest of the default set. The image lists them in `/var/lib/omarkable/image-left-out.txt`, and the build refuses a root that still holds one. `--proprietary include` builds the image as a tablet install would, with them in it.

On the tablet: after the first start the computer's installer runs `omarkable-left-out --yes` in full mode when the tablet is online (`host/full.sh`, after `omarkable update` and Omarchy's update). It runs the apps' own installers again, as root and without the list, so the packages come from `[omarchy]`, exactly as the on-tablet install fetches them. The large ones land on the data partition, not the slot: `omarkable-storage` binds an empty data-partition directory over `/opt/1Password` and `/usr/lib/claude-code` at every start, so pacman installs into it, and its pacman hook moves the `op` file there after the transaction (docs/storage.md section 11). After a reinstall that kept full mode's data (an uninstall without REMOVE DATA, or the reMarkable's own update over full mode's slot, then an install), the data partition still holds the earlier install's `/opt/1Password` and `/usr/lib/claude-code`, which the new slot's pacman does not own and would refuse as conflicting files; `omarkable-left-out` sets the files of each such directory (a package it installs that is not installed) aside inside it, lets pacman install into the empty directory, deletes the old copy once the package is installed, and puts it back unchanged when the install failed before writing there. Offline, the installer says to run `sudo omarkable-left-out` later. The starter library is not affected: the books seed in `/usr/local/share/omarkable/books` (CC0 and public domain) stays in the image. `omarkable-left-out --check` also compares the default app set (apps/defaults: `default.txt` and the `default` rows of `omarchy-repo.txt`) with the installed packages, whatever the install method, and `omarkable-left-out --yes` installs what is missing with the defaults installer. Names that installer found in no configured repository (`/var/lib/omarkable/apps-defaults.skipped`) do not count. Before 2027-01-02 it read only `image-left-out.txt`, which an install on the tablet never writes, so it said "nothing left out" on a tablet without Tailscale and the GitHub and 1Password CLIs.

The source offer: every build writes `sources-VERSION.txt` next to the image (`tools/image/sources.sh manifest`), one line per installed package:

```
package name=bash version=5.3.20-1 base=bash repo=core license=GPL-3.0-or-later upstream=https://www.gnu.org/software/bash/ source=https://sources.archlinux.org/sources/packages/bash-5.3.20-1.src.tar.gz packaging=https://gitlab.archlinux.org/archlinux/packaging/packages/bash/-/archive/5.3.20-1/bash-5.3.20-1.tar.gz
```

The repository comes from the package databases of the fresh root (core, extra, alarm, omarchy). `source` is Arch Linux's complete source package (the upstream tarballs and patches) for core and extra, where its sources archive keeps one (VERIFIED 2026-12-28: it keeps only some, cross toolchains and the like, not bash or sway); `packaging` is the PKGBUILD tree the binary was built from (Arch Linux's packaging git at the version's tag; Arch Linux ARM's `PKGBUILDs` repository, `alarm=`, for its own packages and for the ones it changes, a pkgrel with a fraction; Omarchy's `omarchy-pkgs` for `[omarchy]`).

`tools/image/sources.sh fetch sources-VERSION.txt DEST` tries `source`, then `packaging` (plus Arch Linux ARM's own PKGBUILD for a fractional pkgrel; where it keeps none, the package is a plain rebuild of Arch Linux's and the report says so), and downloads them into `DEST/<repo>/<base>-<version>/` with `DEST/SHA256SUMS` and `DEST/fetch-report.txt` (ok or MISSING per package base; exit 1 when something is missing); `--only NAME,...` takes a subset, `--allsource` also runs `makepkg --allsource` in each packaging tree (an Arch host, not as root). The script uploads nothing itself. The sources of the published image v1.0.764-04ce08b are on both mirrors in `sources/v1.0.764-04ce08b/`, and a GitHub release that carries an image names that folder and a written offer in its notes (docs/publishing.md). The index already has a `sources=` field for its URL (`tools/image/index.sh add --sources URL`).

The published sources folder also holds a `SOURCES.txt` (what the folder holds, and the written offer for the upstream sources it does not carry). `tools/image/sources.sh offer VERSION [--date YYYY-MM-DD]` prints that offer's section: requests go to the public repository's issues (https://github.com/peconi/omarkable/issues), the same contact as the release notes' offer, named once in the script as `OFFER_CONTACT`. omarkable has no mail address, so neither offer gives one.

## 4c. DOOM in the image

The image carries a working DOOM tile without omarkable's public release: the shareware `DOOM1.WAD` v1.9 (unmodified, sha256-pinned by `apps/doom/install.sh`, from Debian's `doom-wad-shareware` package, with that package's copyright file beside it as `doom1.wad.copyright`) and omarkable's Chocolate Doom build.

The DOOM installer downloads the binary from omarkable's release, which did not exist before the repository was public (the second image's `apps_failed=doom` was that 404). So the image builder hands it the pinned build instead: `tools/image/doom.sh find WORK` takes `WORK/doom/chocolate-doom-linux-arm64` (or `OMK_DOOM_BIN`) with `chocolate-doom-3.1.1.tar.gz` beside it, both checked against the pins in `apps/doom/install.sh`, and the installer checks the binary again. The pinned bytes come from `apps/doom/build.sh` on the x86_64 build host (Ubuntu's aarch64 cross compiler, the same sha256 in three build folders); a native build on the arm64 board with its own GCC gives other bytes (VERIFIED 2026-12-28: `442561...804a` with GCC 16.1.1) and is refused, so copy the build host's `out/` folder to the board's `WORK/doom/` before a build. Without it the DOOM app fails and the build log says why.

Chocolate Doom is GPL-2.0-or-later: `tools/image/doom.sh record` puts its source tarball next to the sources manifest (`OUT/chocolate-doom-3.1.1.tar.gz`) and one line into it:

```
app name=chocolate-doom version=3.1.1 app=doom license=GPL-2.0-or-later upstream=https://www.chocolate-doom.org/ source=chocolate-doom-3.1.1.tar.gz sha256=1edcc412... build=apps/doom/build.sh
```

`sources.sh fetch` copies it into `DEST/omarkable/chocolate-doom-3.1.1/` after its sha256 check. An image that carries Chocolate Doom without that tarball fails the build; the build record names it in `sources_apps=`.

## 5. Publish (omarkable: its two mirror servers; forks: your own servers)

A release does all of this in one command: `tools/publish-public.sh --execute` runs `tools/image/release.sh all` (bake on the builder from a fresh clone of the public commit, publish, attach to the GitHub release, verify as a user; docs/publishing.md, "The base image of every release"). Its steps run by themselves too (`tools/image/release.sh --help`). The pieces it uses:

```sh
tools/image/publish.sh --tested-os 3.29.1.0 /path/to/out v1.0.605-eab0acd             # dry run: prints every step
tools/image/publish.sh --execute --tested-os 3.29.1.0 /path/to/out v1.0.605-eab0acd   # does it
```

The config is private, outside the repository: `~/.config/omarkable/publish.conf` (or `OMK_PUBLISH_CONF`):

```
target mirror-a HOST-ALIAS:/images [method=auto|rsync|ssh] [ssh_path=/ABS/PATH] [url=https://...]
target mirror-b HOST-ALIAS:/images [method=auto|rsync|ssh] [ssh_path=/ABS/PATH] [url=https://...]
ssh_config /path/to/the/private/ssh/hosts.conf
sign_key ~/.config/omarkable/image-signing_ed25519
builder BUILD-HOST-ALIAS                      # release.sh: the native arm64 builder (passwordless sudo for build.sh)
builder_work /var/tmp/omarkable-image         # build.sh --work there (WORK/doom: the pinned Chocolate Doom build)
audit_patterns /path/to/leak-scan/patterns.tsv   # and audit_allow: copied to the builder for the audit, removed after
```

A reMarkable release that passed the compat check and started once on a tablet joins the newest image's tested list with one command: `tools/image/release.sh add-tested-os VERSION --execute` (`tools/image/index.sh tested`, then `tools/image/publish.sh --add-tested-os VERSION`: the mirrors' index with the release added, signed again and switched exactly like a publish, no image uploaded; then the GitHub copy of the index and the installer's pick checked). The index's `tested_remarkable_os` of a new release's image carries over the newest image's list.

Two transports, chosen per target: `method=rsync`, `method=ssh`, or `auto` (the default: rsync when `rsync --list-only HOST:PATH/` answers, else ssh when `ssh HOST true` does; rsync is preferred on purpose: resumable uploads and checksums compared on the server); `--rsync` or `--ssh` forces one for every target. omarkable uses rsync; ssh works wherever a plain ssh login does. `ssh_path` names the folder for the plain commands when it differs from PATH (an rrsync account roots rsync at its folder while plain commands take absolute paths: omarkable's mirrors are `HOST:/images` for rsync and `/var/www/html/omarkable/images` for ssh); `url` is the folder's public URL, which the ssh method uses to read the index and to check uploads where a server runs no `cat` or `sha256sum`.

- ssh: every step is ONE ssh call running ONE plain command with absolute paths (no shell syntax, no `echo` or `scp`), so the same lines run on a forced-command account that allows a fixed list of commands (omarkable's mirror account) and on any stock server's login shell. The index is read with `test -e DIR/index.txt`, then `cat DIR/index.txt` (or a GET of `url/index.txt`). A tiny probe file shows once per target whether the server runs the file verbs (`cat > PATH`, `sha256sum PATH`, `chmod 644 FILE`, `mv -f`) and is removed again. With them: `mkdir -p DIR`, `chmod 755 DIR`, `cat > DIR/NAME.partial < FILE`, `sha256sum DIR/NAME.partial` (only its first field compared with the local sha256: CP's server prints the path absolute), `chmod 644 DIR/NAME.partial`, `mv -f DIR/NAME.partial DIR/NAME` (one rename, the atomic switch); the index and its signature go up as `.partial` files, are read back, made 0644, then renamed one call each, `index.txt` first. The `.partial` name stays although CP's `cat > PATH` is atomic itself, because a stock server writes `cat > PATH` in place; the `chmod` calls, each its own call before the rename, make a server with a strict umask serve the files. Without them: a tar stream under the final names (`COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -C DIR -cf - NAME | ssh HOST 'tar -xf - -C DIR'` on a Mac, plain `tar` elsewhere), checked with `sha256sum` where it runs, else over `url=`, else with `rsync -c -n` where rsync answers, else the check is SKIPPED with a message. Tar streams take the account's umask: keep it at 022 on a fork's server so images land 0644 and folders 0755 (omarkable's mirror account forces those modes).
- rsync (omarkable's accounts are rsync-only, a forced rrsync command: no shell, scp or sftp): nothing runs on a mirror and every step is one rsync (on macOS the Homebrew rsync, `/opt/homebrew/bin/rsync`; Apple's openrsync differs): every target's `index.txt` is pulled and must be the same (or absent everywhere); the image goes to every target with `rsync -rt --chmod=D755,F644 --partial-dir=.rsync-partial` (a temporary name until complete) and is verified there without a download (`rsync -rtc -n -i` prints nothing when the remote bytes match); only when every target holds it, the new index (made from the targets' current one, signed) and its signature go to every target in ONE rsync with `--delay-updates` (never together with `--partial-dir`: through rrsync that discards the files and still exits 0), verified the same way. Any failure stops the run before an index changes. One rsync at a time per mirror; pruning old images, when it comes, uses a filtered `--delete` only, never `--delete` at the root. An image is published only when its audit report ends in `AUDIT OK`.

Hosting rules (owner, 2026-12-27): the mirrors hold only omarkable's own files (images, index, signature), never a mirror of Omarchy or Arch Linux ARM packages; every upload goes to both mirror servers; their account names, credentials and keys stay in the private config. The installer reads `https://mirror.az21.cloudpropeller.com/omarkable/images/` and `https://mirror.az31.cloudpropeller.com/omarkable/images/` (`host/image-mirrors.conf`).

GitHub as the last resort: the image, its `.sha256` and the mirrors' signed `index.txt` and `index.txt.sig` also go on the public repository's GitHub release that ships the image (GitHub takes up to 2 GiB per file). `github peconi/omarkable TAG` in `host/image-mirrors.conf` adds `https://github.com/peconi/omarkable/releases/download/TAG` after every mirror line, whatever the line order; the tag `latest` (omarkable's line since 2027-01-01, as every significant release carries its own image) reads `https://github.com/peconi/omarkable/releases/latest/download`, GitHub's Latest release, redirected to its assets; the installer reads the index and the image there exactly as from a mirror, with the same signature and sha256 checks, and curl follows GitHub's redirect to the file (`-L`). `OMK_IMAGE_MIRRORS` replaces the whole list, GitHub included. The steps are in docs/publishing.md. VERIFIED 2026-12-28: the v1.0 release carries v1.0.764-04ce08b; an anonymous `curl -L` of its four files gave a good signature with the pinned `host/image-signers` of a fresh public clone and sha256 `a2e82eb637265db232397f2230d3bdefc278f43b2b6af2ad80e383d4f92fc8ba`, the same bytes as the mirrors' index and image. Host tests: a fake github.com that redirects (`bash tools/tests/test-image.sh`, section 4b).

### For forks

1. Make your own signing key: `ssh-keygen -t ed25519 -N '' -C my-images -f ~/.config/omarkable/image-signing_ed25519`.
2. Put its public half into `host/image-signers`: `omarkable-images namespaces="omarkable-image" ssh-ed25519 AAAA...`.
3. List your servers in `host/image-mirrors.conf` (`mirror https://your.server/omarkable/images`, one per line; the installer tries them in order; name your own repository and release in the `github OWNER/REPO TAG` line, or leave it out) and in your private `publish.conf` (`target NAME HOST:/PATH` lines, the automatic choice (rsync where your server has it, else ssh) or `method=ssh`, `url=` when the server has no `sha256sum`, and `sign_key`; keep the ssh account's umask at 022).
4. Build on a Linux host (`sudo tools/image/build.sh all`), then `tools/image/publish.sh --execute --tested-os <the reMarkable OS you tested> OUT VERSION`.
5. `OMK_IMAGE_MIRRORS="URL URL"` (it replaces the whole list, the GitHub release included), `OMK_IMAGE_CHANNEL` and `OMK_IMAGE_SIGNERS` override the repository's settings for a single run.

## 6. Install from an image

`./install-omarchy.sh --full` shows both methods with their estimated times, then:

- `--method image` (the default whenever a mirror answers with a good signature and an image for this tablet's reMarkable OS): the computer reads `index.txt` and `index.txt.sig` from the first mirror, falls back to the next (the GitHub release last) on a missing index, a bad signature or no matching image, picks the highest version on the channel (`stable` by default) tested on the tablet's reMarkable OS (`--allow-untested-os`: any image whose `min_remarkable_os` is not newer), downloads it into `~/.cache/omarkable/images` (resumable; a size or sha256 mismatch falls back to the next mirror), copies it to the tablet (renamed into place only when its sha256 matches there) with `FILE.env` written from the index, then runs `install-full.sh prepare --from-image FILE --kernel K --execute` on the tablet: the archive checked again, unpacked into the stage, `base_clean_check`, capabilities restored, then only the per-device steps of section 1, the tree check and the slot image. From there everything is today's path: the plan, the typed FULL, the write with its read-back check, the home and data apps, the reMarkable-side launcher, the switch and the boot acknowledgement. After the first start, with internet, the computer runs `omarkable update --yes` and `omarkable update --system --yes` in full mode (started from the computer it runs as root, so it is the package update only; Omarchy's own steps wait for the owner's next Omarchy menu > Update > Omarchy, [update.md](update.md)); offline it says how to run them later. Neither is fatal.
- `--method tablet`: today's path, built on the tablet from light mode's system. Offered by itself when no mirror is configured, the computer is offline, or no image fits the tablet's OS.

Light mode is not needed for the image method.

Time of the image method (VERIFIED on the test tablet on 2026-12-28, reMarkable OS 3.29.1.0, image v1.0.605-eab0acd of 1809 MB; phases in [install-speed.md](install-speed.md) section 8): the download 60 s (30 MB/s on that link), the copy to the tablet with its sha256 there 197 s (9 MB/s: it is written into the reMarkable's encrypted home), the tablet's own pieces and the slot image 6.1 minutes (unpacking 2.8 of them), the write with its read-back 2.3 minutes, the home and the data apps 1.8 minutes, the launcher, the switch and the first start 1.3 minutes: 15.3 minutes from the start with the image already on the computer, about 16.3 with the download. The installer's estimate assumes a 10 MB/s download (about 18 minutes for this image at the time; 17 with the estimate below).

The third image (v1.0.736-29b56bd, 1409 MB, DOOM in, the software that is not free left out), VERIFIED the same afternoon from the computer's cache through a local signed index (`OMK_IMAGE_MIRRORS=file://...`, the mirrors hold no image pending the owner's sign-off): the copy to the tablet 145 s (9.7 MB/s), the tablet's own pieces and the slot image 5.2 minutes (unpacking 117 s), the write 2.4, the home and data apps 1.5, the launcher, the switch and the first start 1.1: the start acknowledged after 12.9 minutes; online, Omarchy's update and `omarkable-left-out` added 3 minutes (exit 0 after 16.0 minutes). The owners needed no repair (22 package files checked). The estimate (`omk_image_minutes`) now counts 11 minutes on the tablet instead of 12: 15 minutes for this image with a 10 MB/s download.

## 7. The first real image

VERIFIED 2026-12-27 on the build VM (x86_64, 8 cores; `qemu-user-static` and `binfmt-support` installed with apt for this): `sudo tools/image/build.sh root`, then `image` (the last pass as `archive`), version `v1.0.605-eab0acd`.

- `/var/tmp/omarkable-image/out/omarkable-base-v1.0.605-eab0acd-aarch64.tar.gz`: 1,809,017,553 bytes, sha256 `73f5a1a1bfe5759a4d7b83485a9cfd8e8cb31e41bea55a21eaeea6086eecb668`, 85,799 entries; 2,308 MiB stay in the slot (budget 2,601 MiB with the 450 MiB reserve), 2,559 MiB are data apps (they move to the data partition on the tablet).
- Audit with the leak scanner's patterns: `AUDIT OK` (built-in checks clean from the first run; the pattern pass needed the scanner's line rules, its loc rules with line numbers and the payload's repository paths, and certificate bundles and third-party site-packages left out).
- The stock-style BusyBox tar (1.36.1) lists the same 85,799 entries as GNU tar.
- One app installer failed, as it does on a tablet today: DOOM's binary is downloaded from omarkable's GitHub release, which does not exist yet (private repository); the build record says `apps_failed=doom`. Rebuild with `OMK_DOOM_BIN=<omarkable's chocolate-doom build>` and `tools/image/build.sh apps`, then `image`, once the binary exists.
- `tools/image/publish.sh` was first proven on both real mirrors with a small test file in a test folder (`/test-baseimage`, removed again on 2026-12-28).
- PUBLISHED 2026-12-28 01:31 UTC with the rsync method to both mirrors, after the audit was re-run on the build VM (the current `audit.sh` with the leak scanner's private patterns and allow list, and the image's own source commit eab0acd as the repository the payload is compared with: `AUDIT OK`, 85,799 entries; a re-audit must use the image's own commit, since files changed later no longer match the payload). `https://mirror.az21.cloudpropeller.com/omarkable/images/` and `https://mirror.az31.cloudpropeller.com/omarkable/images/` each serve the same `index.txt` and `index.txt.sig` (signature good with `host/image-signers`; the installer's pick for `stable` on 3.29.1.0 is v1.0.605-eab0acd) and the image (`Content-Length: 1809017553`); the copy downloaded over HTTPS from az31 has sha256 `73f5a1a1bfe5759a4d7b83485a9cfd8e8cb31e41bea55a21eaeea6086eecb668`.
- INSTALLED 2026-12-28 on the test tablet from a fresh clone with `./install-omarchy-full.sh` (the image method is the default: Enter at "Choose 1 or 2 [1]"). The first runs found three faults, each fixed with a test that failed first: setcap cannot store file capabilities on the reMarkable's /home ("Operation not supported"; the four files of `base-caps.txt` now go without them, as the on-tablet root always did); every entry of this image is owned by root (`build.sh` packed with `--owner=0 --group=0`, fixed), which put full mode on a temporary home ("omarkable/full-home/omk is not owned by omk") and dropped package groups (cups, dbus-daemon-launch-helper, wall, write), so `prepare --from-image` now puts owners and modes back from the packages' own mtree records and gives /home/omk to omk (`do_restore_owners`, 9 s on the tablet); and BusyBox `chown -R` followed the home's dangling symlinks (now `-h`). The clean run: exit 0 in 915 s, storage on the data partition, no failed unit, Wi-Fi connected; `pacman -Qkk` left 2 group mismatches of 23 (utempter, `/var/log/journal`). The image's own version (v1.0.605) runs until `omarkable update` (32 s to v1.0.692 over a deploy key, before the repository was public). A rebuild with the fixed `build.sh` gives an image that needs no owner repair.
- The ssh method (one plain command per call) was proven on both real mirrors in a throwaway folder with a throwaway signing key: the file verbs run there, so `cat > NAME.partial`, `sha256sum`, `chmod 644` and `chmod 755`, `mv -f`, the index renamed before its signature; both HTTPS URLs served the right bytes and a good signature; the folder was removed (404 after). The tar-stream branch for servers without the file verbs is covered by the host tests.

### The second image: native arm64, software that is not free left out

VERIFIED 2026-12-28 on the native arm64 board (section 3), from `wip/image2` (origin/main f444204 plus this work), one `sudo tools/image/build.sh all --jobs 8` with the leak scanner's private patterns and allow list, version `v1.0.713-dfd235b`, the same Arch Linux ARM tarball as the first image (sha256 `42a4eeaa...b319`). NOT published (the mirrors carry no image until the owner signs off).

- `omarkable-base-v1.0.713-dfd235b-aarch64.tar.gz`: 1,406,640,451 bytes (the first image: 1,809,017,553), sha256 `e58d4f753679319107e3ef94a840aa84da6bdfaeaf1010a363728fca364d6e9b`, 85,704 entries; `left_out=claude-code,1password,1password-cli,doom1.wad`, none of their files in the archive, `/var/lib/omarkable/image-left-out.txt` in it, the 9 starter books in the seed; `apps_failed=doom` as before (its binary release does not exist yet).
- `AUDIT OK` with 48 patterns. Owner check: `OWNERS OK`, 83,574 packaged paths of 681 packages with their packages' owners (two groups set by package scripts allowed, the same two the tablet's `pacman -Qkk` reports), `/home/omk` and its 116 entries owned by omk (uid 1000).
- `sources-v1.0.713-dfd235b.txt`: 681 packages (core 180, extra 477, omarchy 24). A sample `fetch` of bash, sway, omarchy and gmime3 (a fractional pkgrel): 54 s, 116 MB with the two packaging snapshots; bash and sway came as packaging trees (the sources archive has neither), gmime3 as Arch Linux's tree after the fix that reads a fractional pkgrel without an Arch Linux ARM PKGBUILD as a plain rebuild.
- Times, native (s): download and extract 25 (the tarball cached; its download took about 60 s over the board's Wi-Fi), setup-chroot 133, apps 290, base-image 52, archive 188, audit 38, sources and owners 63: 792 s, 13.2 minutes in all. An earlier run of the same day measured 129 s for setup-chroot and 581 s for the apps (more package downloads in flight).
- The first image's build under qemu-user on the x86_64 VM (8 cores; from its log files' times and the root's record, same tarball): extract about 20 s, setup-chroot 580 s, apps 1,276 s (the default set alone 917 s), base-image about 595 s; its archive and audit ran in a separate later pass, so they cannot be compared. Root, apps and base-image: about 41 minutes there against 8 minutes natively, 5 times faster; setup-chroot 4.4 times, the apps 2.2 to 4.4 times (their downloads take the same time on both).
- The first run on the board stopped at base-image: `full/keep.txt` required claude-code, which the image now leaves out; the keep list now skips what `image-left-out.txt` names (full/tests/test-install-full.sh case 31b).

### The v1.0.1290 image: the first of every release

VERIFIED 2027-01-01, the owner's decision that every significant release ships a fresh image. Built natively on the arm64 board from a fresh clone of the public commit 7d9c90b (release v1.0.1290; `tools/version.sh --strict` gives v1.0.1290-7d9c90b), `sudo tools/image/build.sh all --jobs 8` with the leak scanner's 48 private patterns (removed from the board after): 771 s (download and extract 26, setup-chroot 119, apps 284, base-image 31, archive 205, audit 39, sources and owners 64), then `sources.sh fetch` 729 s.

- `omarkable-base-v1.0.1290-7d9c90b-aarch64.tar.gz`: 1,413,661,514 bytes, sha256 `bfe5589b131274125fd8edf737fd35a67d88560babaa2ab538f00a2197e84544`, 85,877 entries; `AUDIT OK`; `OWNERS OK` (83,591 packaged paths of 682 packages, /home/omk's 116 entries omk's); `apps_failed=` none; left out: claude-code, 1password, 1password-cli and 1Password's Brave extension.
- The keep list (`release.sh keep-check` with the commit's `full/keep.txt`): every kept package installed or left out on purpose (1password, 1password-cli, claude-code), every kept path there; `?omarchy-shell` and `?koreader` are not packages of this set (KOReader is omarkable's own build under `/usr/local/lib/omarkable/koreader`, present). A tablet whose light root has 1password refused the v1.0.764 image at `prepare` ("kept package 1password is missing"); that check's tolerance for left-out packages is a separate fix.
- Sources: 634 package bases, all present after two were added by hand (`core/pacman-mirrorlist-20261124-2`, Arch Linux ARM's PKGBUILD tree from the same snapshot, as for v1.0.764; `local/folio-0.8.7-1.1`, omarkable's pinned folio rebuild: the upstream v0.8.7 source, Omarchy's PKGBUILD and a pointer to `omarkable-folio-patch`), in `sources/v1.0.1290-7d9c90b/` on both mirrors with `SOURCES.txt` and the written offer.
- Published with `tools/image/release.sh publish` (149 s: the sources and the `.sha256` to both mirrors, verified, then `publish.sh`: the image on both, verified, then the signed index, which lists v1.0.764-04ce08b and v1.0.1290-7d9c90b, both `tested_remarkable_os=3.29.1.0`) and `github` (138 s: the four files on the v1.0.1290 release, a Base image section in its notes).
- `release.sh verify` with the signers file of a fresh public clone: the same index with a good signature from az21, az31 and the v1.0.1290 release, the installer's pick for 3.29.1.0 is v1.0.1290-7d9c90b, the image downloaded from az21 and from GitHub has the index's sha256 (az31: its size); a changed index is refused. The public clone's installer functions (`omk_image_probe`, tablet OS 3.29.1.0) pick v1.0.1290-7d9c90b from az21, and from az31 alone.

## 8. Open

- Licensing (install-speed.md section 4.3): the recommended defaults are implemented (section 4b) and wait for the owner: images leave software that is not free out (`--proprietary include` flips it), and every image has its sources manifest and a script that fetches the sources. The published image's sources are on the mirrors (section 4b), and its GitHub copy's release notes carry their location and a written offer (the owner decided the leave-out default on 2026-12-28: third-party software out, DOOM1.WAD in).
- A rebuilt image with real owners exists (section 7, v1.0.712); it is not published (the v1.0.605 image was removed from the mirrors pending the owner's sign-off).
- The installer's update right after an image install: `omarkable update` needs the public repository (until then the tablet says it asks for a login), and Omarchy's update needs omarkable-update with the OMARCHY_PATH fix (newer than the image) and asks for the user's sudo password once a PIN is set.
- Direct slot images (section 2).
