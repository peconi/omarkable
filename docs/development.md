# Development on your own tablet

How to test new versions of omarkable on your own Paper Pro without losing your own setup each time. The dev loop itself (`tools/dev.sh tablet`, `device/omk-sync.sh`) is in [AGENTS.md](../AGENTS.md) ("Dev loop on a real tablet").

## Keep your pairings between test installs

`tools/dev/devstate.sh` is a developer tool, not a product feature. A release test starts from a clean install and stays clean: nothing is ever restored unless you ask. While you develop, it keeps your own Bluetooth pairings, Wi-Fi networks, reMarkable cloud pairing, files and (optionally) session settings on your computer, so a reinstall does not mean pairing and adding everything again. It works with full mode. VERIFIED on a Paper Pro in full mode on 2026-12-28: a save converted from a backup and a `restore --dry-run` against the tablet (host tests: `bash tests/host/test-devstate.sh`).

A developer tool, not a product feature. A release test starts from a clean install and stays that way; in dev, `tools/dev/devstate.sh` keeps your own Bluetooth pairings, Wi-Fi networks, reMarkable cloud pairing, files and (optionally) session settings on your computer, so a reinstall does not mean pairing and adding everything again. Full mode only.

1. `tools/dev/devstate.sh save --host omk-full` copies Bluetooth (`/var/lib/bluetooth`: the adapter and its paired devices with their link keys), Wi-Fi (iwd's network files in `/var/lib/iwd`), rmsync (the cloud pairing in `~omk/.config/omarkable/rmsync`, not the mirror) and files (`~omk/Documents`, `~omk/Drive`, KOReader's settings and reading positions without its cache) into `~/.config/omarkable/devstate/<UTC time>/`. `--only bluetooth,wifi,rmsync,files,settings` picks parts; settings (session.conf, the theme, the wallpaper picks) are saved only when named. `--name NAME` names the set; `--from-root DIR` saves from an unpacked backup laid out like the tablet's `/`. Expected last line: `devstate: saved: <folder>`.
2. `tools/dev/devstate.sh list` shows each set with names and counts only (devices, networks, file counts, theme): never a key, passphrase or token.
3. `tools/dev/devstate.sh restore [SET] --host omk-full` (default: the newest set; Bluetooth, Wi-Fi and rmsync) shows what would change, then asks before it writes (`--dry-run` stops there, `--yes` skips the question). It stops bluetoothd, puts the pairings back (root, 0700 and 0600) and starts it again; writes the Wi-Fi files (0600; iwd loads them from `/var/lib/iwd` by itself, no restart); puts the cloud pairing back for `omk` and prints `omarkable-rmsync status` with anything token-like redacted. Files and settings come back only with `--only`: files owned by `omk`, settings only through the product's own commands (`omarkable-theme`, `omarkable-display`) in the running session; the keyboard style, which has no setter without the PIN, is only reported (`omarkable-firstrun --reconfigure`). Expected last line: `devstate: restored: <parts>`.
4. Pairings belong to the Bluetooth adapter's address: a set saved on another tablet is refused (exit 4) unless `--force-adapter`, which moves them onto this tablet's adapter (the devices may still need pairing again).

The sets hold secrets (link keys, Wi-Fi passphrases, the cloud token): folders 0700, files 0600, refused inside a git repository (`OMK_DEVSTATE_DIR` moves the store). Never copy a set into the repository, an issue or a log. Exit codes: 0 done, 1 failed, 2 usage, 3 no full-mode tablet, 4 another adapter. Tested by `bash tests/host/test-devstate.sh`.

## Keeping saved state out of the repository

- The store is `~/.config/omarkable/devstate/` (or `OMK_DEVSTATE_DIR`), outside any checkout; `devstate.sh` refuses to save into a folder inside a git work tree.
- `.gitignore` lists `devstate/` and `*.devstate`.
- `tools/check-no-keys.sh` (run by `tools/dev.sh test` and before every commit) fails on any saved tablet state in the tree, ignored or not: a path through a `devstate/` folder or ending in `.devstate`, a set's manifest (its first line is `omarkable-devstate-set`) under any name, or an archive holding a tablet's `/var/lib/bluetooth`, `/var/lib/iwd` or rmsync pairing.
