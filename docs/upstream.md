# Tracking upstream Omarchy

Owner: upstream. Files: `upstream/omarchy` (git submodule), `upstream/status.sh`, `upstream/patches/`, this document. Facts checked on 2026-12-24.

## Summary

omarkable runs as much of upstream Omarchy as the hardware allows, so we track upstream three ways at once, the way the two existing Omarchy ports do:

1. **Source pin**: `upstream/omarchy` is a git submodule of `https://github.com/omacom/omarchy` pinned to the release tag that Omarchy's own aarch64 pacman repository serves. Today that is **v4.6.3, commit 470ba00c2fc2** (`pkgs.omarchy.org/stable/aarch64/omarchy.db` lists `omarchy 4.6.3-1`, VERIFIED). Every statement in our docs about "what upstream does" cites a file at this pin.
2. **Patch queue**: `upstream/patches/NNNN-*.patch`, applied in name order on top of the pin. Empty for now.
3. **Binary packages**: upstream's own `[omarchy]` repository (`https://pkgs.omarchy.org/stable/$arch`, signed by the key in `omarchy-keyring`) together with its pinned Arch Linux ARM snapshot (`https://arm-stable-mirror.omarchy.org/$arch/$repo`). The `omarchy` package installs the same tree the submodule holds into `/usr/share/omarchy`, so the source pin and the installed package are the same version when both follow stable.

`upstream/status.sh` prints where we stand:

```
$ upstream/status.sh
upstream:            https://github.com/omacom/omarchy.git (branch quattro)
pinned:              v4.6.3 470ba00c2fc2
latest release:      v4.6.3 470ba00c2fc2
  behind release:    0 commits
upstream quattro:    870a6bf42cdd
  behind quattro:    817 commits
  release-only:      196 commits in the pin that quattro does not have
pkgs.omarchy.org:    omarchy 4.6.3-1 (stable/aarch64)
  pin matches the aarch64 repository
local patches:       0 (upstream/patches/, applied in name order)
```

Upstream cuts each release on its own branch (`v4-6-3` holds the v4.6.3 tag) from an older point of `quattro`, its default branch, and cherry-picks fixes onto it. So "behind quattro" counts development commits that have not shipped in any release yet, and "release-only" counts the release branch's own copies of fixes. The number that matters for us is "behind release": 0 means we run what stable users run. `--offline` skips the fetch, `--no-repo` skips the repository check.

## Why a submodule and not a copy

- GitHub shows `upstream/omarchy @ 470ba00` linking straight to the upstream commit, so anyone can read exactly which Omarchy we build on.
- The tree is not vendored: our repository stays small, and upstream's license (MIT) and history stay in upstream's repository.
- A bump is one reviewed commit that changes one line (the gitlink); `git diff` of the submodule between two pins is the changelog we have to read.
- Clone with `git clone --recurse-submodules`, or run `git submodule update --init upstream/omarchy` in an existing checkout. Nothing at install time needs the submodule: the tablet gets Omarchy from the `[omarchy]` repository. The submodule is for reading, diffing and making patches.

## How the other ports do it

- **Omamobile** (`github.com/omamobile/omamobile`, read at 5e3e875): installs upstream's `omarchy` package unchanged from `[omarchy]` and ships its changes as a patch series inside its own package `omamobile-omarchy` (`packages/omamobile-omarchy/patches/0001-*.patch` to `0048-*.patch`; `patches/omarchy` in the repository root is a link to it). A pacman hook (`libalpm/95-omamobile-omarchy-patches.hook`, triggered by any install or upgrade of `omarchy`) runs `omamobile-omarchy-patches apply`, which starts from Omarchy's pristine files (checked against pacman's mtree), applies each patch in name order with `patch --forward --fuzz=0` in a staging tree, skips a patch whose reverse applies (upstream merged it), verifies that reversing the series gives the pristine files back, and only then swaps the files in: all or nothing. The installed Omarchy version selects the series family (one for 4.5, a legacy one for 4.0.6). Its own `[omamobile]` repository comes before `[omarchy]` in `pacman.conf` for the few packages it rebuilds (Hyprland and Mesa with device patches). VERIFIED (code).
- **Omarchy A** (`github.com/OrchardLinux/omarchy-a`, read at a02339b): pins upstream in a lock file instead of a submodule (`desktop/upstream.lock`: `omarchy_url`, `omarchy_commit`, `omarchy_version=4.6.0-rc1`); its package recipe fetches that commit and installs Omarchy A's reworked files over it. Its `pacman.conf` order is `[orchard]`, then `[omarchy]` on 64-bit, then Arch Linux ARM. VERIFIED (code, `Makefile` header and `tests/test_orchard_repository.py`).

omarkable takes the submodule (the pin is visible on GitHub and diffable with plain git) and Omamobile's patch rules (name order, all or nothing, a patch upstream merged is detected and dropped).

## The patch queue

- One change per patch, `git format-patch` output made inside `upstream/omarchy` against the pinned commit, renamed to `NNNN-area-what-it-does.patch` (`0001-shell-software-backend-frame-timeout.patch`). The header says why we need it and whether it is meant for upstream.
- Applied in name order, never with fuzz: against a checkout, `git -C upstream/omarchy am --3way ../patches/*.patch` on a scratch branch; against an installed system, `patch -p1 --forward --fuzz=0 -d /usr/share/omarchy` per file in order, the Omamobile way. Upstream's `bin/` scripts are installed into `/usr/bin` and linked from `/usr/share/omarchy/bin`, so patch the link's target (Omamobile handles this the same way).
- When omarkable ships its own package of Omarchy changes, it carries this series and a pacman hook that re-applies it after every `omarchy` upgrade, all or nothing, exactly as `omamobile-omarchy` does. Until then the series is only applied in spikes.
- A patch is generic (a bug upstream has too, or a knob any low-end or GPU-less machine wants, such as the software Qt Quick backend's frame-callback timeout) or device-only (the e-ink panel, the Type Folio). Generic patches go upstream as pull requests (below) and leave the queue when a release contains them. Device-only patches stay, or better, become configuration in our own files so that no patch is needed.

## Bumping the pin

Do this when `status.sh` says the aarch64 repository serves a newer release than the pin (the tablet installs from that repository, so the source pin must not run ahead of it):

1. `upstream/status.sh` and note the repository's version, for example `4.6.4-1` means tag `v4.6.4`.
2. `git -C upstream/omarchy fetch --tags origin && git -C upstream/omarchy checkout v4.6.4`.
3. Read what changed for us: `git -C upstream/omarchy diff --stat v4.6.3 v4.6.4 -- install/ config/ default/ shell/ bin/` and the release notes (`gh release view v4.6.4 -R omacom/omarchy`). Look in particular at `install/omarchy-base.packages`, `install/omarchy-aarch64.packages`, `install/omarchy-x86_64-only.packages`, `default/pacman/aarch64/` and the shell's software-rendering code paths.
4. Re-apply the queue on a scratch branch: `git -C upstream/omarchy switch -c omk-patches v4.6.4 && git -C upstream/omarchy am --3way ../patches/*.patch`. A patch that no longer applies is refreshed (`git format-patch` again from the rebased commit, same name); a patch whose change is already upstream is deleted from the queue. Then `git -C upstream/omarchy switch --detach v4.6.4` and delete the scratch branch.
5. `git add upstream/omarchy upstream/patches` and commit as `upstream: bump Omarchy to v4.6.4 (N patches)`. `status.sh` must print `behind release: 0` and `pin matches the aarch64 repository`.
6. Re-run the native spike's package step (`spikes/omarchy-native/`) on the tablet, or the light install once it uses `[omarchy]`, before the bump lands on `main`.

Never pin an untagged `quattro` commit for a release: the aarch64 repository builds from release tags. A spike that needs an unreleased fix pins it on its own branch and says so.

## Sending fixes upstream

Later, when we have generic fixes, we create a public fork of `omacom/omarchy` under the project's GitHub account. It is used for one thing only: pull requests to upstream.

- Each fix gets a branch in the fork made from upstream's current `quattro` (upstream reviews against its default branch, not against a release), containing the one change, written to upstream's conventions (`AGENTS.md` and `CLAUDE.md` in the upstream repository; read them before the first pull request).
- The pull request text explains the problem on any machine (a GPU-less or low-memory computer, software rendering), not only on the reMarkable.
- The submodule keeps pointing at `omacom/omarchy`, never at the fork: our pin is always an upstream release, and our own changes live in `upstream/patches/` until upstream releases them. When a release contains the fix, the next bump drops the patch.
- Device-only changes never go to the fork.
