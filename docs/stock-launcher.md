# The reMarkable-side launcher: back to omarkable without a computer

Status: VERIFIED on the operator's Paper Pro (stock 3.29.1.0, full mode on omarkable's kernel), 2026-12-25: installed, triggered by the chord, full mode back with one armed attempt, three times (section 9). With `--persist` (the owner's decision, section 5) it starts by itself at every reMarkable start: proven across a real restart of the reMarkable side (section 9, round 3). The full installer puts it in place by default.

Full mode has a one-tap way from omarkable to the reMarkable OS (Reboot into reMarkable in the power menu, `omarkable-reboot-to-remarkable`). The way back needed a computer running `install-full.sh switch` over SSH. The launcher closes that gap with the Type Folio: a key chord in the reMarkable OS runs the same switch.

Labels: VERIFIED means read or run on the operator's Paper Pro (stock 3.29.1.0) or read in a project's own repository; DESIGN means not built; UNKNOWN means not established.

## 1. Using it

1. In the reMarkable OS, with the Type Folio attached, hold **Ctrl + Alt + the reMarkable key** together (either Alt works), let go.
2. The front light dims once: armed.
3. Within 5 seconds, hold the same three keys again.
4. The front light dims twice: the switch runs. About a minute later omarkable is on the screen.

If the front light dims four times instead, the switch was refused and nothing changed (for example: omarkable is not installed, or a reMarkable update is waiting). The reason is in the launcher's log on the reMarkable side: `journalctl -u omarkable-stock-launcher`.

It works after every reMarkable start, including each return from omarkable, once installed with `--persist` (the full installer does that by default, section 2).

Right after the reMarkable OS has started, the launcher waits until it has run for about 2 minutes before it switches (the reMarkable's own start check runs at 60 s, and the switch needs it done, docs/full-mode.md section 3). The tablet stays awake meanwhile.

Typing is not affected: the launcher only reads the keyboard; the reMarkable OS still gets every key. The three keys together type nothing.

The other way, inside omarkable, the same chord twice within 5 s runs Go to reMarkable with the same front-light feedback (`omarkable-remarkable-chord`, docs/guide/keyboard.md).

## 2. Installing and removing it

The full installer (`./install-omarchy-full.sh`) installs it with `--persist` after it has written omarkable's slot and before it restarts into it: the step "The way back from the reMarkable OS", with the plan and the phrase `STARTUP root_a` (the typed FULL covers it, as it covers the other phrases). `OMK_STOCK_LAUNCHER=0 ./install-omarchy-full.sh` leaves it out. A refusal only warns: full mode works without the launcher. A rerun of the installer after a reMarkable update puts it back (section 4).

By hand, from a computer, on the reMarkable side (as for every full-mode write: a plan, its id, a typed phrase):

```sh
ssh root@10.11.99.1                                  # the reMarkable side
sh /home/root/omarkable/payload/full/install-full.sh launcher install --persist
#   ... the plan: startup_unit=absent ..., the root_a steps ...
#   PLAN_ID=0123456789abcdef
sh /home/root/omarkable/payload/full/install-full.sh launcher install --persist --execute --plan-id 0123456789abcdef --confirm "STARTUP root_a"
#   OMK_LAUNCHER_INSTALLED: ... (now and after every reMarkable start: the startup unit is on root_a)
sh /home/root/omarkable/payload/full/install-full.sh launcher status
#   unit_state=active, startup_unit=present (... matches the payload; link present), keyboard=/dev/input/event4 (rM_Keyboard), the last log lines
```

Without `--persist` it is the runtime unit alone (phrase `LAUNCHER root_b`), which lasts until the reMarkable OS restarts.

While the reMarkable's automatic updates are on, `install` needs the decision every switch needs: `--auto-update off` (recommended) or `--auto-update keep`, on both commands. The launcher passes it to every switch it runs.

Removing: `launcher remove`, then the same `--execute --plan-id ID --confirm "REMOVE LAUNCHER"`. Expected: `OMK_LAUNCHER_REMOVED`; the startup unit and its link are off root_a and `/etc/systemd/system` there lists exactly what it listed before the install (checked against the listing `install --persist` recorded). `./uninstall-omarchy.sh --full` (that is `install-full.sh uninstall`) does the same as its first step, before anything is copied from root_a, and removes the launcher's files with the rest of `full/`.

What `install` writes, all listed in the plan:

| What | Where | Lasts |
| --- | --- | --- |
| the launcher script, sha256 read back | `/home/root/omarkable/full/launcher/omarkable-stock-launcher` (the data partition) | until `launcher remove` or uninstall |
| the automatic-update decision | `/home/root/omarkable/full/launcher/launcher.env` | the same |
| the unit, sha256 read back, then `daemon-reload` and start, checked running a moment later | `/run/systemd/system/omarkable-stock-launcher.service` | until the reMarkable OS restarts |
| `--persist`: how the running root's `/etc/systemd/system` looked before (for `remove`), with the root it was read on (`root=root_a 3.29.1.0`); a later `--persist` on another root or release records again | `/home/root/omarkable/full/launcher/startup.env`, `startup-before.list` | until `launcher remove` or uninstall |
| `--persist`: the same unit file (1187 bytes, mode 0644), sha256 read back | `/etc/systemd/system/omarkable-stock-launcher.service` on root_a, the running reMarkable root | until `launcher remove`, uninstall or a reMarkable update |
| `--persist`: its wants link (what `systemctl enable` writes), read back | `/etc/systemd/system/multi-user.target.wants/omarkable-stock-launcher.service` -> `/etc/systemd/system/omarkable-stock-launcher.service` on root_a | the same |

If the unit does not stay up, or a root_a step fails, `install` takes everything back (root_a included) and exits 6.

## 3. How it stays safe

- **The same switch.** On the second chord the launcher runs `install-full.sh switch` as a dry run and performs exactly that plan: the plan id the dry run printed and the phrase it asked for (only `BOOT root_a` or `BOOT root_b` is accepted). Every check of a computer-driven switch applies (install marker, the slot read-only against its manifests, either kernel, no staged update, the automatic-update decision), and so does the arming: the omarkable slot's error counter at 2, `swu_applied=1`, the EXT_CSD read-back, the 90 s watchdog. A start that fails returns to the reMarkable OS by itself (docs/full-mode.md sections 2 and 5).
- **Confirmation.** The typed phrase that installs the launcher is the owner's consent; the chord twice within 5 seconds is the confirmation for each switch. A chord held down counts once (key repeats are ignored), and after a switch has started further chords do nothing.
- **The stock start cannot depend on it.** The unit has no `Before`, `Requires`, `RequiredBy` or `OnFailure`, names nothing the reMarkable OS needs, is only wanted by `multi-user.target` (a failed wanted unit fails nothing), orders itself after `home.mount` (where its script lives) and starts only while its script exists (`ConditionPathExists`): with omarkable removed from `/home` the reMarkable starts as if the file were not there. It runs at `Nice=10` and blocks in `read()` while no key is pressed.
- **One file on the stock root, nothing else.** Without `--persist` nothing is written there (the unit lives in `/run`, RAM). With `--persist` the unit file and its link go to root_a and nothing else: the root is reached through a second mount of it (a bind mount of `/` at `/run/omarkable-full/stock-root`, which carries no `/etc` overlay), that mount alone is remounted read-write while `/` keeps its own read-only flag (checked in mountinfo before the first write), the two paths are written and read back, then root_a is remounted read-only and checked, and `find -newer` over the whole root confirms that nothing else changed. The script stays in `/home`. No stock file is changed or replaced.
- **Wake lock.** During a switch it holds a kernel wake lock with a 300 s timeout, so an idle suspend cannot freeze the switch halfway.
- **Never in full mode.** It exits at once when `/etc/os-release` is not the reMarkable OS's.

## 4. A reMarkable update

An update writes a new reMarkable root into the other slot (omarkable's, if automatic updates were left on: docs/full-mode.md section 6) and starts it, so the reMarkable then runs from a root without the startup unit; the launcher's files stay in `/home` and do nothing. The reMarkable OS starts as it always does. `launcher status` then says `startup_unit=absent`. The next full install (`./install-omarchy-full.sh`) or `launcher install --persist` puts the unit on whichever slot the reMarkable runs from. After an update `install-full.sh switch` itself refuses a slot installed from another stock release, and so does the launcher.

## 5. Why a file on the stock root, and the owner's decision

VERIFIED on the operator's tablet (stock 3.29.1.0, root_a mounted read-only from full mode, 2026-12-25):

- The stock root is mounted read-only (`/dev/root / auto ro` in its `/etc/fstab`).
- `/etc` is an overlay whose upper layer is RAM: `var-volatile-etc.service` runs `/sbin/mount-copybind /var/volatile/etc /etc`, and `/var/volatile` is a `tmpfs` in `/etc/fstab`. `/var/lib` is the same (`var-volatile-lib.service`). Everything written to `/etc` at runtime is gone after a restart.
- What the stock OS keeps in `/home` is data, never code: bind mounts of `/home/root/.dropbear` (SSH host keys), `.bluetooth`, `.journal`, `.config/NetworkManager/state`; NetworkManager's connection files; xochitl's settings. No stock unit has an `EnvironmentFile`, `ExecStart` or script path in `/home` or `/data`, and `user@0.service` (root's user manager, which would read `~/.config/systemd/user`) only starts with a PAM login, and its linger flag would live in the RAM-backed `/var/lib`.
- Vellum, the Paper Pro family's package manager, documents the same: "Paper Pro family root filesystems are read-only; `/etc` uses an overlay that resets on reboot"; its packages that need a unit at boot remount the root read-write (`mount-rw`) and must be re-enabled after every OS update. xovi-tripletap's `enable.sh` does exactly that on the Paper Pro (`mount -o remount,rw /`, `umount -R /etc`, copy the unit into `/etc/systemd/system`).

So anything that starts by itself at every reMarkable start has to be a file on the stock root. Every arrival on the reMarkable side from omarkable is a fresh start, so without that file the launcher must be installed again (over SSH) after each return before the chord works.

The owner's decision (2026-12-25, 12:05 EST), asked "allow one small startup file on reMarkable's system partition so the shortcut survives restarts?": "yes, that'd be good to be able to switch in a jiffy". It is the one documented exception to AGENTS.md hard rule 3, BUILT as follows:

- **What:** one unit file, `/etc/systemd/system/omarkable-stock-launcher.service` on the running reMarkable root (the unit text of `full/stock-launcher/omarkable-stock-launcher.service`, which carries `[Install] WantedBy=multi-user.target`), and its `multi-user.target.wants` link. Written by `install-full.sh launcher install --persist` (phrase `STARTUP root_a`), removed by `launcher remove` and by `install-full.sh uninstall` (first step), each read back.
- **Effect:** the chord works after every reMarkable start, with no computer at all (VERIFIED, section 9, round 3).
- **What else changes on root_a (VERIFIED):** its ext4 superblock records each read-write mount: the vendor image had `Mount count: 0` and no last mount time; after five windows on 2026-12-25 it read `Mount count: 5` with the time of the last one, `Filesystem state: clean`. So root_a is no longer byte-identical to the vendor's image even after `remove`; it is file-identical in `/etc/systemd/system`, which `remove` checks. That matters for `uninstall --from running`, which copies root_a into omarkable's slot: uninstall removes the unit first, so the copy carries no omarkable file, but the copy is not the vendor's image byte for byte (the slot backup from before omarkable, the default source, is).
- **Risk:** a crash during the read-write window (about 0.1 s for install and 1.2 s for remove on the tablet) leaves root_a with a journal to replay, which ext4 does at the next mount; whether reMarkable's updater ever applies deltas against the running slot is UNKNOWN (it writes whole images to the other slot as far as read, docs/full-mode.md section 6). An update drops the unit (nothing breaks), and the next install puts it back.
- **A trap found on the tablet:** after `remove` deleted the two paths, the remount read-only failed three times with "mount point is busy". The `/etc` overlay keeps the lower files that systemd's `daemon-reload` looked up in the dentry cache, and a removed file pinned that way counts as in use, so the kernel refuses a read-only remount. `echo 2 > /proc/sys/vm/drop_caches` released them and the same remount succeeded; `remove` now does that before each retry (VERIFIED: remount read-only 1.2 s after read-write, the kernel log shows `drop_caches: 2` in between). A remount read-only that still fails is reported (exit 6); root_a is read-only again after the next restart in any case.
- **Without it:** `launcher install` (no `--persist`) works for one reMarkable session at a time.

## 6. Options considered

| Option | What it needs on 3.29.1.0 | Verdict |
| --- | --- | --- |
| (a) xovi + AppLoad: a "Boot omarkable" app inside the reMarkable OS | `LD_PRELOAD` into xochitl (asivery/xovi, LGPL-3.0; AppLoad, GPL-3.0; qt-resource-rebuilder from asivery/rm-xovi-extensions, GPL-3.0), activated per start by `/home/root/xovi/start` or, to survive a restart, by xovi-tripletap (GPL-3.0), which writes the stock root as above | Rejected tonight. Same stock-root write for persistence, plus code injected into the vendor UI and tied to the xochitl build: AppLoad issue #87 (open, 2026-11-26) reports "v0.5.3 on 3.29 crash-loops xochitl", and four failed xochitl starts in 10 minutes drop the tablet into emergency mode, which reboots it. Nothing of it is vendored or downloaded. |
| (b) a small unit that watches an input chord and runs the switch | a unit file (runtime now, root_a for persistence) and a POSIX sh script reading evdev with BusyBox `dd` and `hexdump` | **Chosen.** No third-party code, nothing injected into the vendor UI, the exact switch path. Type Folio chord rather than the power key: the power key suspends the reMarkable OS, which would freeze the watcher between presses. |
| (c) a marker in the reMarkable data (a notebook named "Boot omarkable") | the same unit, polling xochitl's metadata read-only | Possible later as the pen-only trigger (open the notebook to switch); needs a check of when xochitl writes `lastOpened`. Same persistence limit. DESIGN. |
| (d) something reMarkable offers | Developer Mode gives root SSH; no boot menu, no slot switch in the UI, no user startup hook (U-Boot autoboots the selected slot; docs/full-mode.md section 2) | None exists. |

## 7. Files

| File | Role |
| --- | --- |
| `full/stock-launcher/omarkable-stock-launcher` | the watcher: `run` (the unit) and `status` |
| `full/stock-launcher/omarkable-stock-launcher.service` | the unit text (the runtime unit and the startup unit on root_a) |
| `full/stock-launcher/install-launcher.sh` | `install-full.sh launcher status\|install [--persist]\|remove`: plan, id, phrase, read-back, the root_a window |
| `full/install-full.sh` | one function and one dispatch line hand `launcher ...` to the script above; `uninstall` asks it whether the startup unit is on root_a and removes it first |
| `host/full.sh` | `omk_full_launcher`: the full installer's step that runs `launcher install --persist` |
| `full/stock-launcher/tests/test-stock-launcher.sh` | offline tests |

How the watcher reads the keyboard: the Type Folio is the input device named `rM_Keyboard` (it exists only while the Folio is attached; the watcher waits for it and re-opens it after a detach). An aarch64 `input_event` is 24 bytes (seconds, microseconds, type, code, value, little-endian); the watcher keeps the event node open on one file descriptor and reads each batch with `dd bs=480 count=1`, formatted by `hexdump -v -e '24/1 "%02x" "\n"'`, so it costs two short processes per key batch and nothing while idle. The chord's keys are `KEY_LEFTCTRL` (29, or `KEY_RIGHTCTRL` 97), `KEY_LEFTALT` (56, or `KEY_RIGHTALT` 100) and `KEY_RIGHTMETA` (126, the reMarkable key; `KEY_LEFTMETA` 125 for other keyboards). The 5 second window uses the kernel's event timestamps.

## 8. Tests

`sh full/stock-launcher/tests/test-stock-launcher.sh`, 58 checks: the watcher against recorded key events and a fake `install-full.sh` (double chord within 5 s performs exactly the dry run's plan, one chord or two chords 6 s apart or two of the three keys or ordinary typing do nothing, a held chord with key repeats counts once, either Alt, a refused dry run, a plan with another phrase, a failed switch, the wait after a fresh start, the recorded automatic-update decision, one switch per run, nothing outside the reMarkable OS, the blinks and the restored front light, the wake lock); `install-full.sh launcher` against a fake tablet (status, the plan writes nothing, wrong plan id and phrase, install with read-back, nothing written outside `/home/root/omarkable` and `/run`, remove, nothing to remove, a unit that does not stay up is taken back, the refusals, the slot's own copy of the installer); `install --persist` and `remove` against a fake stock root that the fake `mount` really makes read-only outside the window (P1 to P10: the plan names root_a and its own phrase and writes nothing, the runtime phrase does not perform it, exactly the unit and its link appear, read-only again with the second mount gone and `/` never remounted, the order of the steps, status, a second install writes nothing, remove reads back as before, remove when the overlay pins the removed files, a failed write is taken back, a remount read-only that stays busy is reported, a mount command that makes `/` writable is refused before the first write, uninstall's plan removes the unit before it copies root_a, uninstall's step and its refusal without the full-mode lock, uninstall's nothing-to-do once root_a is clean); static checks of the unit (S2b: only `WantedBy=multi-user.target`, after `home.mount`); `sh -n` and shellcheck. Against main's `install-full.sh` (before the dispatch line) the 11 dispatch, plan, install and remove checks fail with "unknown argument: launcher"; against the code before `--persist` the 15 new checks failed (41 passed, 15 failed); P5b and P10 each failed before their fix. `bash tests/host/run.sh` covers the full installer's step (`full-install`, `full-launcher-optional`, `full-launcher-refused`, the unit gone after `uninstall-full-keeps-light`); those cases failed on the installer before the step.

## 9. Verified on the tablet

2026-12-25, the operator's Paper Pro, stock 3.29.1.0 on root_a, full mode on root_b with omarkable's kernel (`6.12.49-omarkable-3.29.1.0`, recorded in the slot), over USB; nobody at the tablet, so the chord was written into the Type Folio's event node with `full/stock-launcher/tests/inject-chord.sh` (the kernel passes such writes through the input core like real key presses; the reMarkable OS received them too and stayed active). All VERIFIED.

| Step | Command or action | Result |
| --- | --- | --- |
| The way to the reMarkable side | the power menu's command as `omk`: `sudo -n /usr/bin/omarkable-reboot-to-remarkable --yes` (10:38:00 UTC) | `next start: root_a (boot partition 1)`; SSH on the reMarkable side 38 s later, `root=/dev/mmcblk0p2`, xochitl active |
| Install | the payload's `install-full.sh` (main plus the dispatch line) and `full/stock-launcher/`; `launcher install` (plan `9fc97fa0eda4e1d7`, no BLOCKED line), then `--execute --plan-id ... --confirm "LAUNCHER root_b"` | `OMK_LAUNCHER_INSTALLED`; `unit_state=active`, `keyboard=/dev/input/event4 (rM_Keyboard)`, journal `watching /dev/input/event4 ...`; one `dd bs=480 count=1` waiting in `read()` |
| BusyBox | `hexdump -v -e '24/1 "%02x" "\n"'`, `sleep 0.3`, `/bin/sh` | 48 hex digits per event, fractional sleep works, `/bin/sh` is bash |
| One chord | `inject-chord.sh 1 1` | `omarkable chord seen: hold it once more within 5 s`, one blink; nothing else; xochitl active |
| Round 1 | `inject-chord.sh 1 2` at stock uptime 81 s | 10:39:35 `chord confirmed`, two blinks, `waiting 41 s for its start checks`; the switch dry run (plan `e4f6949ddac59102`, `slot_kernel=omarkable ...`, `would write: lpgpr rootb_errcnt=2`), then `performing plan e4f6949ddac59102 (BOOT root_b)`, the runtime masks, `next start: root_b (boot partition 2)`, the 90 s watchdog, `OMK_FULL_REBOOT_QUEUED`, `exit=0` at 10:40:45 |
| Full mode back | SSH as `omk-full` | 10:41:01; `uname -r` `6.12.49-omarkable-3.29.1.0`, `root=/dev/mmcblk0p3`; the kernel's `lpgpr: root partition b, part-a-errcnt 0, part-b-errcnt 3`: the switch armed 2 and SPL counted this start, so one attempt; `boot-ok: root_b acknowledged` 10:41:06; `rootb_errcnt=0 swu_applied=1`; `systemctl is-system-running` `running`; desktop up (`screenshots-2026-12-24/p4-launcher-full-1.png` in the private project) |
| Restart drops the runtime unit | the menu command again (10:41:40), then on the reMarkable side | `systemctl is-active omarkable-stock-launcher` `inactive`, `/run/systemd/system/omarkable-stock-launcher.service` gone, the files in `/home/root/omarkable/full/launcher` still there; the previous session's launcher log intact in the reMarkable's persistent journal (`journalctl -b -1 -u omarkable-stock-launcher`) |
| Round 2 | `launcher install` again (plan `af4a9e915f4d52dd`, `launcher_files=present runtime_unit=absent`), execute, then `inject-chord.sh 1 2` at stock uptime 49 s | the launcher waited for 125 s of uptime and switched; the reMarkable side went away between 10:44:26 and 10:44:31; full mode acknowledged 10:44:43 with `part-b-errcnt 3` at start and `rootb_errcnt=0` after, session active, desktop up (`p4-launcher-full-2.png`) |

Timings: chord to restart 70 s in round 1, of which 41 s were the wait for the reMarkable's start check and 13 s the switch's dry run (it mounts root_b read-only and checks the kernel manifests); queued restart to acknowledged full mode 21 s. Afterwards the tablet was left in full mode, desktop up; the launcher's files stay on the reMarkable side (inert until `launcher install` runs again), and the payload's earlier `install-full.sh` was kept as `/home/root/omarkable/install-full.sh.before-bootapp`.

### Round 3: the startup unit across a restart (2026-12-25, `wip/persist`)

Full mode on omarkable's kernel (`6.12.49-omarkable-3.29.1.0`), stock 3.29.1.0 on root_a, `AutoUpdate=false`, over USB, nobody at the tablet. The payload's `full/` was replaced with the branch's (the earlier one kept as `/home/root/omarkable/full-payload.before-persist`). All VERIFIED.

| Step | Command or action | Result |
| --- | --- | --- |
| The way to the reMarkable side | `omarkable-reboot-to-remarkable --yes` in full mode (17:54:08 UTC) | SSH on the reMarkable side 27 s later; root_a before: `Mount count: 0`, `Last mount time: n/a`, `Filesystem state: clean`; `mount` is util-linux, `find` BusyBox, no `unshare`, `debugfs` absent; default target `multi-user.target`; `home.mount` mounts `/dev/mapper/home-encrypted-disk` |
| Plan | `launcher install --persist` | `startup_unit=absent startup_link=absent wants_dir=present`, the root_a steps, `PLAN_ID=b341c53a60c7925e`, phrase `STARTUP root_a`; the read-only bind mount came and went |
| Install | `--execute --plan-id b341c53a60c7925e --confirm "STARTUP root_a"` | `OMK_LAUNCHER_INSTALLED` in 7 s; kernel log `re-mounted ... r/w` at 95.12 s and `ro` at 95.25 s; `/` stayed `ro` in mountinfo; root_a `Mount count: 1`, `clean`; read through a separate read-only bind: the unit 1187 bytes, mode 0644, sha256 `f1b33b582429629b27874c4e978a4efb7c2fd326cd7a710cabff89ccee7b2376` (the payload's), the link to `/etc/systemd/system/omarkable-stock-launcher.service` |
| Remove, first try | `launcher remove` (plan `b33eb7c97fc3963a`), execute | both paths gone, then the remount read-only failed three times ("mount point is busy"); exit 6. By hand: `echo 2 > /proc/sys/vm/drop_caches`, then `mount -o remount,ro /` succeeded (section 5, the trap). `/etc/systemd/system` on root_a then matched the 94-line listing recorded before the install |
| Remove with the fix | install again (window 3), then `launcher remove` with the fixed script | `re-mounted r/w` at 382.22 s, `drop_caches: 2` in the kernel log, `ro` at 383.44 s, exit 0, the listing check passed, `startup_unit=absent`, the launcher's files gone. Once, right after an install, the execute refused with "the state changed while planning" and no reason printed (the reason is now printed; cause UNKNOWN); the same plan ran on the next call |
| Install, final | plan `c21b7a55694ef2dc`, execute | 7 s, root_a writable from 423.03 s to 423.15 s, `Mount count: 5`, `clean` |
| Restart of the reMarkable side | `systemctl reboot` on the reMarkable side (18:01:31 UTC) | SSH back 21 s later; the launcher `active` from the boot itself: `FragmentPath=/etc/systemd/system/omarkable-stock-launcher.service`, `UnitFileState=enabled`, no unit in `/run/systemd/system`; started at 5.33 s (after `home.mount` at 5.20 s, xochitl active at 4.23 s), `watching /dev/input/event4` at 5.50 s |
| The chord | `inject-chord.sh 1 2` at stock uptime 138 s (18:03:58 UTC) | the boot's own launcher (the same PID as at 5.50 s): `chord seen`, one blink, `chord confirmed`, two blinks (18:03:57 on the tablet's clock); the switch dry run, `performing plan 68d6c5d438a7422e (BOOT root_b)` at 18:04:11, `OMK_FULL_REBOOT_QUEUED`, `exit=0` at 18:04:26 |
| Full mode back | SSH as `omk-full`, polled every 2 s | desktop up (`panel-ready`, `boot-ok`, `omarkable-session` active) 56 s after the chord; `root=/dev/mmcblk0p3`, `6.12.49-omarkable-3.29.1.0`, the kernel's `part-b-errcnt 3` at start (one attempt), `boot-ok: root_b acknowledged` at 19.8 s, then `rootb_errcnt=0`, `systemctl is-system-running` `running`; the agents' wake lock re-armed |

Chord to desktop: 56 s with the reMarkable OS up for more than 2 minutes (14 s switch dry run, 15 s switch, 28 s restart and start to the desktop); a chord in the first 2 minutes after a reMarkable start adds the wait up to 125 s of uptime (section 1).

Not run: a failed omarkable start after a launcher switch (it is the same armed switch, whose fallback is covered by `full/tests` and docs/full-mode.md section 5); a real person's hands on the Type Folio (the keys were injected); the front light blinks seen by eye; `install-full.sh uninstall` on the tablet with the startup unit present (its plan and its step are covered by the offline tests P8 and P9; the step is the same removal `launcher remove` ran on the tablet); a reMarkable update dropping the unit.

**After a reMarkable update** (freshuser U1, 2027-01-01): the record of `/etc/systemd/system` belongs to the root it was read on (slot and release, `root=` in `startup.env`). `install --persist` on another root records that root's own unit set; `remove` (and the uninstaller's step) compares the whole folder only with a record of the running root, and otherwise checks the launcher's own paths: the unit and its link are gone, and no file named `*omarkable*` is left in `/etc/systemd/system`. Before, the record of the first install stayed, and the first uninstall after an update failed on the new release's own files (3.30's `timezone-sync.timer` and friends against 3.29's list). Tests P11 to P13 (P11, P11b and P12 failed before the fix).
