# Review brief: omarkable

`tools/dev/review-diff.py tools/dev/review-brief.md RANGE` sends this brief and a change's diff to the reviewer. Edit it when a new failure class is learned; keep it short, it rides on every call.

## The product

omarkable puts an Omarchy desktop (Arch Linux ARM, sway, upstream's packages) on the reMarkable Paper Pro, a color e-ink tablet with 2 GB of RAM and no usable GPU. Light mode runs in a chroot beside the stock reMarkable OS; full mode boots its own system from the tablet's spare A/B root slot and keeps the stock OS as the fallback. The code is shell and Python helpers in `rootfs/bin` and `rootfs/libexec` (some run as root through sudo or polkit), configuration, themes and shims over upstream, installers, scripts that run on the stock OS side, host tools in `tools/` and tests. These tablets are used every day: a bug here loses someone's notes, locks them out or leaves the tablet unbootable.

## What can break (check every one the change touches)

1. **The user's data.** Never delete or overwrite the user's files, notes, keys, pairings or settings. Every write that replaces a file goes to a temp file and a rename; every restore keeps a copy of what it replaces and is itself tested; an `rm -rf` never runs on a variable that can be empty or on a path built from input. A save is verified (sha256) before anything relies on it.
2. **Root helpers and privileges.** No widening: no new or wider sudoers or polkit rule, no user-writable file that root executes, sources or follows as a symlink, no new argument a root helper accepts without validating it. A root helper takes only what it needs and fails closed.
3. **The lock and the PIN.** The lock never shows the desktop before the PIN is checked, on wake, on boot and after a crash of the lock itself. A PIN, passphrase, token or key is never on argv, in an environment a child logs, in a log, a journal line, a report or a test's output; secrets are compared timing-safe (`hmac.compare_digest`, never `==` or `[ "$a" = "$b" ]` on the secret itself); a PIN state taken away is given back byte for byte.
4. **E-ink.** No dark or black window or flash; a partial refresh where the panel allows it and a full one where ghosting would stay; no timer, poll or animation that redraws the panel when nothing changed (it costs battery and flashes the screen); the frame after resume is drawn.
5. **The stock OS side.** Scripts that run on the vendor system use its BusyBox (v1.36.1 on 3.26, v1.37.0 on 3.29 and 3.30; `/bin/sh` is bash): none of the options it refuses, checked on the real binaries: `head -c`, `chmod --reference`, `cp --reflink`, `grep -P`, `mktemp --suffix`, `find -printf`, `od -A`/`-t`, `ls --time-style`, and no `truncate`, `tac`, `numfmt`, `install` or `fallocate` applets. It does have `stat -c`, `sed -i`, `readlink -f`, `date -d`, `sort -V`, `tail -c`, `grep -o`, `hexdump -e` and `dd conv=notrunc,fsync`; do not flag those. `tools/test-busybox.sh` runs this code under each release's own BusyBox. No bash-only syntax in `sh` scripts. `xochitl` has a start limit (4 in 600 s, then a reboot): `systemctl reset-failed xochitl` before every start, never a tight loop.
6. **A/B slot and kernel.** Never write the running slot or the stock OS's slot; resolve the target slot from the boot state, never assume it. The test boot is armed (error counter 2) before it starts, only `omarkable-boot-ok` acknowledges a boot, every failure ends in a reboot to the fallback. The pinned kernel files are checked against the pin's sha256 before they are used. The eMMC boot partitions (reMarkable's signed imx-boot) are written only by the opt-in bootloader align/restore: only the inactive slot's partition, only the imx-boot area (never the reserved head, persist or devconfig), saved whole and verified first, `force_ro` back to 1 on every path, read back, and the saved area written back on a mismatch, before the boot selection changes.
7. **Vanilla Omarchy.** Upstream's files are never edited: change behavior through our own config, themes, hooks, overrides and shims. A shim keeps upstream's interface and exit codes.
8. **Update and apply.** The update and the apply step are atomic (staged, then renamed into place), roll back when a step fails, are safe to run twice, and never leave a half-applied tree or a partially written settings file. The apply step never overwrites a value the user set: it fills in only what is missing or what the user never touched.
9. **Shell.** Quote every expansion; `--` before user-supplied file names; `set -e` does not run in functions called from `if` or `&&`, and a last command `a && b` or a grep without a match makes the script fail; `local x=$(cmd)` hides the status; `set -u` with optional variables needs `${x:-}`; pipelines lose statuses without `pipefail`; traps clean up temp files and locks on every exit.
10. **Python.** `subprocess` with an argument list, never `shell=True` or a string built from input; timeouts on anything that can hang; files opened with explicit encodings where it matters; exceptions never swallowed where a failure must stop the step.
11. **Races.** Two helpers, a timer, a udev rule, a hook or a second session writing the same file or setting take the same lock (`flock` on the documented lock file); a check-then-act on a shared file is done under it; a lock or temp file is released on every path.
12. **Tests.** A new behavior has a test that fails without it (red first); a test cannot pass by accident (an assertion that never runs, a fake that always answers yes); tests run on macOS and Linux hosts with BSD and GNU tools.

## Severity

- **CRITICAL**: data loss, a lockout or bypass of the lock or PIN, a privilege escalation, an unbootable tablet or a disarmed fallback, a secret leaked.
- **HIGH**: a realistic path to any of those, a broken update or rollback, a user's setting overwritten, a regression of a shipped behavior.
- **MEDIUM**: a failure on an edge case (empty value, first run, missing tool, slow tablet), an e-ink regression, a test that cannot fail.
- **LOW**: an unlikely edge case, a misleading message or doc line, a cleanup missed on an error path.

## The answer

Each finding: `(critical|high|medium|low) path:line - the problem (the concrete input or order of events) - why it matters - the exact fix` (the line to change and what to write). Then `CHECKED AND FINE:` one line per item above that the change touches and that holds, with `path:line`, so a clean verdict says what was looked at.
