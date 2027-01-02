# Recovery and undo

What to do in every state omarkable can leave a reMarkable Paper Pro in, from "I want it gone" to "the screen stays dark". Nothing here needs a password: the commands use the SSH key the installer set up. Every command runs on your computer in the omarkable folder unless it says "on the tablet".

omarkable never installs a bootloader of its own and never writes the tablet's partition table, its data partition or its encrypted home as a block device. One exception is off until you turn it on: `install-full.sh bootloader align` copies reMarkable's own signed bootloader from the reMarkable OS's boot partition into full mode's, after saving it, and `bootloader restore` puts the saved one back ([bootloader-align.md](bootloader-align.md), which also lists what to do if that bootloader ever fails to start). The reMarkable OS always stays on one of the two system slots, so the tablet can always start it again (sections 3 to 6), and reMarkable's own USB recovery (section 9) is the last resort for the case where neither slot starts. To make the tablet a plain reMarkable again with reMarkable's own software freshly installed on both slots, use `./reMarkable-clean-wipe.sh` (section 13).

## 1. Which section do I need?

| What you see | Section |
| --- | --- |
| You want omarkable off the tablet, light, full or both | 2 |
| Full mode did not start after the install; the reMarkable OS is back | 3 |
| The screen stays dark or frozen after a restart into full mode | 4 |
| The tablet does not react at all (any mode) | 5 |
| A light-mode session hangs | 5 |
| `REMOTE HOST IDENTIFICATION HAS CHANGED`, or the installer says the SSH identity is not the one it pinned | 6 |
| An install or uninstall was interrupted (cable, Ctrl-C, battery) | 7 |
| A reMarkable update replaced omarkable | 8 |
| Neither the reMarkable OS nor omarkable starts | 9 |
| You need logs for a bug report | 10 |
| You want reMarkable's kernel back in full mode (or omarkable's), or full mode stopped starting after a kernel change | 11 |
| Full mode starts with a temporary home (the bar says "temp home"), or you want your full-mode files off the tablet | 12 |
| You want a plain reMarkable again: reMarkable's own software freshly installed on one or both slots, omarkable gone | 13 |
| You want to know what reMarkable itself can restore, from a tablet that starts and from one that does not | 13.3 |

## 2. Undo: `./uninstall-omarchy.sh`

```
./uninstall-omarchy.sh --light      # light mode only
./uninstall-omarchy.sh --full       # full mode only (light mode stays)
./uninstall-omarchy.sh --all        # everything
./uninstall-omarchy.sh --all --dry-run   # show the plan, change nothing
```

Every step that removes or rewrites something asks you to type a word first. `--yes` answers none of them.

| Mode | What it does | You type |
| --- | --- | --- |
| `--light` | Removes `/home/root/omarkable` on the reMarkable side. Refused while a light-mode session runs (end it with `omarkable stop`, or restart the tablet). When full mode is installed, its backup and state (`/home/root/omarkable/full/backup`, `/home/root/omarkable/full/state`) stay, because `--full` needs them. Refused while the tablet runs full mode (light mode lives on the reMarkable side). | `REMOVE` |
| `--full` | If the tablet runs full mode: restarts it into the reMarkable OS first (the same command as Reboot into reMarkable in omarkable's power menu) and waits for it. Then, on the reMarkable side, `full/install-full.sh uninstall`: puts the reMarkable OS back on the spare slot (from a backup of that slot that holds the reMarkable OS: the one of the release of the slot's bootloader, so the slot and its bootloader are one release's pair again, else the newest; what a backup holds is read from the content record written with each backup, or for an older backup from its file system (each reMarkable release from 3.26.0.68 to 3.30.0.121 is known by its own superblock, listed in `full/lib/remarkable-rootfs.list`), before anything is written; a backup whose data does not match its checksum is read a second time, and if it still does not match it is refused before anything is written and marked (as a read error when the two reads differ), and the message names `./uninstall-omarchy.sh --all --from running` (or `--full --from running`), which copies the running reMarkable slot; with no such backup, a copy of the running reMarkable slot, which is what the reMarkable updater itself would write there; a backup of an earlier omarkable system, which a reinstall makes, is never used and the plan names it), mounts the slot read-only to check that it holds the reMarkable OS, resets the slot's failed-start counter if a failed start left one, puts the reMarkable's automatic updates back to the value they had before omarkable switched them off, removes `/home/root/omarkable/full` (image, stage, backups, state), and forgets full mode's SSH identity on this computer. It never changes which slot the tablet starts. It writes the slot's bootloader copy only after `bootloader align`: from the slot's backup it puts back the bootloader saved before the align; a copy of the running slot keeps the aligned one ([bootloader-align.md](bootloader-align.md) section 4). | `reMarkable` (only when full mode runs), then `RESTORE root_b` |
| `--all` | `--full`, then `--light`, then removes `~/.config/omarkable/tablet.env` on this computer. | the words of both |

`--from running` always copies the running reMarkable slot; `--from backup` insists on a backup and is refused when none holds the reMarkable OS. Without `--from` the choice above is made for you.

It is safe to run again: what is already gone is skipped, and a second `--all` on a clean tablet says "nothing to remove". The last step reads the tablet again and reports what is left; anything left makes it exit with code 15.

Left in place on purpose: your SSH key in the tablet's `/home/root/.ssh/authorized_keys` (delete its line ending in `omarkable` by hand), the key `~/.ssh/omarkable_ed25519` and the reMarkable's pinned SSH identity in `~/.ssh/omarkable_known_hosts` on this computer, and the Arch Linux ARM download in `~/.cache/omarkable/`. Developer Mode stays on; only reMarkable's USB recovery (section 9) turns it off.

The reMarkable's automatic-update setting takes effect the next time the reMarkable OS starts (restart the tablet, or wait for its next start).

For scripts without a terminal, the typed answers can come from `OMK_CONFIRM_REMARKABLE=reMarkable`, `OMK_CONFIRM_RESTORE="RESTORE root_b"` and `OMK_CONFIRM_REMOVE=REMOVE`. Only set them for a tablet you mean to uninstall.

Without a computer: in full mode, Reboot into reMarkable in the power menu takes you back to the reMarkable OS (omarkable stays installed on its slot); light mode is never started without you, so a restart is enough to leave it.

## 3. Full mode does not start (the automatic fallback)

What happens: the installer arms exactly one attempt for the first start of full mode. If full mode does not acknowledge its start, the bootloader starts the reMarkable OS again by itself at the next restart. The acknowledgement (`omarkable-boot-ok`) needs SSH over USB and a working screen, so a start that comes up without a usable panel never counts as good. Each kind of failure leads to a restart that counts: a kernel panic restarts after 2 seconds, a hung kernel is restarted by the hardware watchdog, emergency mode restarts after 15 seconds, and a start that never becomes usable is restarted after 10 minutes by `omarkable-boot-deadline.timer`. After a good start, three failed starts in a row return to the reMarkable OS in the same way.

What you see: `./install-omarchy-full.sh` stops with exit code 17 and "full mode did not start: the tablet runs the reMarkable OS again", or the tablet simply shows the reMarkable OS after a restart.

What to do:

1. Nothing is lost. omarkable stays installed on its slot, and the reMarkable OS runs as before. Read the state (on the tablet, or over SSH):
   ```
   ssh -i ~/.ssh/omarkable_ed25519 root@10.11.99.1 sh /home/root/omarkable/payload/full/install-full.sh status
   ```
   `rootb_errcnt=3` means full mode's starts failed. Read its logs (section 10, "after a fallback").
2. Before trying again, clear the counter after reading the logs: `echo 0 > /sys/devices/platform/lpgpr/rootb_errcnt` on the tablet (the installer refuses to start while it is not 0, and says so).
3. Try again with `./install-omarchy-full.sh`, or leave full mode for good with `./uninstall-omarchy.sh --full`.

If the start that failed was the first one after a kernel change (`--kernel omarkable`, or `omarkable-kernel set`), put reMarkable's kernel back first (section 11, from the reMarkable side), then switch back to full mode.

If the switch itself never restarted the tablet, a 90-second watchdog (a transient systemd timer started by the switch) puts the reMarkable slot back; the result is the same as above.

## 4. The screen stays dark or frozen after a restart into full mode

1. Wait 10 minutes. A start that never acknowledges itself restarts by itself and falls back to the reMarkable OS (section 3).
2. If the tablet answers over USB meanwhile (`ssh -i ~/.ssh/omarkable_ed25519 -o HostKeyAlias=omarkable-full -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1`), collect the logs first (section 10). To keep it from restarting while you look, create `/run/omarkable/hold-deadline` (and `/run/omarkable/hold-emergency` if it is in emergency mode). Both are in `/run` and vanish at the next restart.
3. Go back to the reMarkable OS from there: `omarkable-reboot-to-remarkable` (type `reMarkable`).
4. If nothing answers and nothing changes after 10 minutes: hold the power button for 10 seconds (section 5). Each forced restart of an unacknowledged start counts as a failed start, so the tablet reaches the reMarkable OS after at most three.

## 5. The tablet does not react (frozen, or a hung session)

- Hold the power button for 10 seconds: the tablet turns off (reMarkable: "Pressing the power button seven to ten seconds will turn the device off"). Press it briefly to turn it on again.
- Light mode: a restart always returns to the reMarkable OS, because light mode only runs while its session runs. Without a restart: `ssh root@10.11.99.1 /home/root/omarkable/bin/omarkable stop`; the session's unit restarts the reMarkable UI whenever the session ends, also when it crashes.
- Full mode: after a good start, a forced restart starts full mode again (one counted attempt; section 3 covers what happens if it then fails).
- Keep the tablet charging while you recover it: a flat battery looks like a dead tablet.

Do not hold the button for 25 to 30 seconds and then press it again: that sequence enters reMarkable's USB recovery mode (section 9). If it happened by accident, hold the button for 7 to 10 seconds to leave recovery mode, then press it briefly to start normally.

## 6. SSH identity messages

The reMarkable OS and full mode answer at the same address (10.11.99.1) with different SSH host keys. The installer keeps both in `~/.ssh/omarkable_known_hosts`: the reMarkable's under `10.11.99.1` (pinned at the first connection over the cable) and full mode's under the name `omarkable-full`. Full mode's key is made when its system is built and read from the tablet over the already pinned connection before the first start, so it is never trusted blindly.

- `the tablet's SSH identity is not the one this computer pinned earlier` (exit 5) while the reMarkable OS runs: expected after a factory reset, a reMarkable OS update or reinstall, or turning Developer Mode on again. Forget the old identity: `ssh-keygen -R 10.11.99.1 -f ~/.ssh/omarkable_known_hosts`, then run the installer again.
- `the key ~/.ssh/omarkable_ed25519 is not on this computer` (exit 19) while full mode runs: full mode answered with its own pinned identity, but the key file is missing (full mode takes only a key login). If your key has another name, add `--key FILE`. With no key left, go back to the reMarkable OS (Reboot into reMarkable in omarkable's power menu) and run the command again: there it makes a new key with the tablet's password.
- `answers with an SSH identity that is neither the reMarkable OS's nor full mode's` (exit 5): stop and check that nothing else is connected at 10.11.99.1. After you reinstalled full mode by other means, `ssh-keygen -R omarkable-full -f ~/.ssh/omarkable_known_hosts` and install again with the installer.
- Your own `ssh root@10.11.99.1` in a terminal (with `~/.ssh/known_hosts`) complains after switching modes: use the installer's file and the alias, as shown in section 4, instead of deleting the entry.

## 7. An install or uninstall was interrupted

Rerun the same command. Every step checks what is already done.

- Light install: nothing is enabled until it finished; the reMarkable OS is unchanged.
- Full mode, `prepare` (building the image): writes only under `/home/root/omarkable/full`; a rerun rebuilds it.
- Full mode, `install` (writing the slot): the slot is backed up and the backup verified before the slot is written; the boot selection is not touched, so the tablet keeps starting the reMarkable OS. A write that stopped halfway leaves `full/state/installing-root_b.env`, and the slot is incomplete: run the installer again (it rewrites the slot), or `./uninstall-omarchy.sh --full` (it restores the backup).
- Full mode, `switch`: every change is read back and rolled back on failure; if the restart does not happen, the 90-second watchdog puts the reMarkable slot back.
- Uninstall `--full`: the backup and full mode's files are removed only after the restored slot was read back and checked, and the boot selection is never touched. Interrupted, rerun it. If it stops with "does not hold the reMarkable OS after the restore", that backup is marked as not holding the reMarkable OS in the same run, and the next run copies the running reMarkable slot instead: run it once more (or `--from running` at once).
- Uninstall after a reMarkable update: the reMarkable-side launcher's startup unit comes off the running slot, which is checked against that slot's own state before the launcher (recorded again by every install on a new reMarkable release). A record from an older release only lets the launcher's own two paths be checked, so the reMarkable release's own files never stop the uninstall.
- `another full-mode run holds /run/omarkable-full.lock`: if no `install-full.sh` runs on the tablet any more, delete the file as the message says.

## 8. A reMarkable update replaced omarkable

With the reMarkable's automatic updates on, its updater writes each new release into its spare slot, which is full mode's. After such an update both slots hold reMarkable releases and omarkable's system is gone (your reMarkable notebooks are not affected). `./uninstall-omarchy.sh --full` then finds the reMarkable OS on the slot, writes nothing to it, and only puts the automatic-update setting back and removes full mode's files. To use full mode again, install it again once omarkable supports the new release (the installer refuses an untested one).

## 9. Last resort: reMarkable's USB recovery (`rm_recover`)

Only when neither the reMarkable OS nor full mode starts after the steps above (a tablet that still starts gets reMarkable's software back with `./reMarkable-clean-wipe.sh`, section 13, and keeps Developer Mode). omarkable's tools never run it. It reinstalls the reMarkable OS from reMarkable's servers, and it turns Developer Mode off (so omarkable can only be installed again after you turn Developer Mode on, which erases the tablet). From reMarkable's documentation (developer.remarkable.com "Recovery Mode" and "Recovery command line tool for Linux hosts", support.remarkable.com "How to recover your reMarkable software", read 2026-12-25):

Enter recovery mode:

1. Make sure the tablet is powered on.
2. Connect its USB-C port to a computer (or anything that charges it).
3. Press the power button for 25 to 30 seconds.
4. Release it for a second or two.
5. Press it once for a second or two (reMarkable's support page says: press and hold for 3 seconds).
6. Release it. The screen shows nothing; the tablet now waits for the computer over USB.

Check: the computer sees USB vendor and product id `1fc9:0134` (reMarkable Paper Pro). To leave recovery mode without recovering, hold the power button for 7 to 10 seconds, then press it briefly.

On a Mac (macOS 12 or newer): download reMarkable's recovery tool for your Mac's processor from the support page, unpack the ZIP, open a Terminal in the `rm_recover` folder, allow the accessory if macOS asks, then:

```
./rm_recover discover-device   # must say status:OK; if status:FAIL, enter recovery mode again
./rm_recover restore           # reinstall the software, keeping your notebooks (or: ./rm_recover reset to erase)
```

On Linux: download `rm_recover` for x86_64 or aarch64 from developer.remarkable.com (it lists the sha256 to check), then `chmod u+x rm_recover`, `./rm_recover restore`. If it cannot reach the tablet, set up the udev rule with the `uuu` helper it downloads, as that page describes (`./rm_recover artifacts`, then `./uuu -udev` in the folder it names). On Windows the reMarkable desktop app does the same under Settings > Help > Recovery.

`restore` keeps your notebooks where it can; `reset` erases what is on the tablet (files synced to the reMarkable cloud come back after pairing). Recovery takes up to 20 minutes and needs the internet on the computer.

## 10. Logs

| What | Where | How |
| --- | --- | --- |
| Host installer and uninstaller | the terminal | rerun with `--verbose`; every tablet-side command prints between "tablet output" lines |
| Light-mode install | tablet: `/home/root/omarkable/state/logs/install.log` | `ssh root@10.11.99.1 tail -n 100 /home/root/omarkable/state/logs/install.log` |
| Light-mode session | tablet: `/home/root/omarkable/state/logs/` | `omarkable status`, `journalctl -u omarkable-session` on the reMarkable side |
| Full mode's image build | tablet: `/home/root/omarkable/full/stage/` (`packages-removed.txt`, `pacman-remove-*.log`, `left-out.txt`) | |
| Full mode's state | reMarkable side | `sh /home/root/omarkable/payload/full/install-full.sh status` (slots, counters, flags, automatic updates, what is installed) |
| Full mode, running | full mode | `journalctl -b -u omarkable-boot-ok -u omarkable-session -u omarkable-usb-gadget`, `/var/log/omarkable/session.log`, `systemctl --failed` |
| Full mode, after a fallback | reMarkable side, from full mode's slot (read-only) | `mkdir -p /run/omk && mount -t ext4 -o ro,noload /dev/mmcblk0p3 /run/omk && journalctl -D /run/omk/var/log/journal -b -1 --no-pager | tail -n 200; cat /run/omk/var/log/omarkable/session.log; umount /run/omk` (`ro,noload` never changes the slot) |
| The boot counters | either side | `grep . /sys/devices/platform/lpgpr/*` (`root_part`, `roota_errcnt`, `rootb_errcnt`, `swu_applied`, `swu_status`, `boot_flow`) |

Attach the host output, `install-full.sh status` and the relevant log to a bug report. Never attach `/home/root/.config/remarkable/xochitl.conf` (it holds your reMarkable account token) or anything from `/var/lib/iwd` (Wi-Fi passwords).

## 11. The kernel: back to reMarkable's kernel (or to omarkable's)

Full mode starts either reMarkable's own kernel or omarkable's ([full-mode.md](full-mode.md) section 14). With omarkable's kernel the slot keeps reMarkable's as `/boot/fitImage.stock`, so going back needs no download, from either side. Every change shows a plan first and needs its plan id and the typed `KERNEL root_b`; the slot's records (`kernel.env`, `kernel-manifest.sha256`) are rewritten to say exactly what it starts, and the change is checked against them before it counts.

Which kernel it is now:

```
# in full mode (over SSH with full mode's identity, or a terminal on the panel):
omarkable-kernel status
# on the reMarkable side:
ssh -i ~/.ssh/omarkable_ed25519 root@10.11.99.1 sh /home/root/omarkable/payload/full/install-full.sh kernel status
```

`slot_kernel=` names the kernel, `slot_kernel_check=ok` says the slot matches its records; anything else names what does not match.

**From full mode** (it starts, and you want the other kernel):

```
omarkable-kernel set stock          # the plan; nothing changes yet
omarkable-kernel set stock --execute --plan-id ID --confirm "KERNEL root_b"
```

It arms one attempt for the next start, changes the kernel and restarts. If that start does not come up, the tablet falls back to the reMarkable OS by itself; continue below from the reMarkable side. `set omarkable` works the same way and needs omarkable's kernel files in `/var/lib/omarkable/kernel/<tag>` (copy them there from the release, or pass `--artifacts DIR`). A full mode installed before the kernel choice has no `omarkable-kernel`; use the reMarkable side below (or, from a checkout, `device/omk-sync.sh --host <full-mode alias>` brings it).

Both directions, from both sides, were run on a tablet on 2026-12-25; every start was acknowledged within 24 s ([testing.md](testing.md), "Results 2026-12-25 kernel choice").

**From the reMarkable side** (full mode does not start any more, or you are there anyway), on the tablet over SSH:

```
sh /home/root/omarkable/payload/full/install-full.sh kernel set stock        # the plan
sh /home/root/omarkable/payload/full/install-full.sh kernel set stock --execute --plan-id ID --confirm "KERNEL root_b"
sh /home/root/omarkable/payload/full/install-full.sh switch                  # then back to full mode, as usual
```

It writes only omarkable's slot (mounted read-write while it changes the kernel, checked read-only afterwards), resets the slot's failed-start counter that the failed kernel left, and never changes which slot the tablet starts; the switch gives the start its one attempt. If the payload on the tablet is older than this feature (`kernel` is an unknown argument), copy this copy's `full/` there first: `scp -i ~/.ssh/omarkable_ed25519 -r full root@10.11.99.1:/home/root/omarkable/payload/`.

`switch` says `does not match its manifests` when the slot starts a kernel its records do not name (for example a fitImage copied in by hand): run `kernel set stock` (or `kernel set omarkable`) as above, which records what the slot starts, then `switch` again.

## 12. Full mode's home on the data partition

Full mode keeps its home (`/home/omk`) on the reMarkable's data partition, in `/home/omarkable/full-home/omk` as the reMarkable side sees it ([storage.md](storage.md)). Nothing else of the reMarkable's home is written.

**The bar says "temp home"** (or `~/STORAGE-NOT-MOUNTED.txt` exists): full mode could not open the data partition at this start and gave the desktop a home in memory. Your files are not lost. In full mode:

```
omarkable-storage status          # state=fallback and the reason
journalctl -b -u omarkable-storage; cat /var/log/omarkable/storage.log
```

- `an earlier unlock failed ... not retried`: a key login failed once and full mode does not try again by itself (each failed login counts against the reMarkable's key store, which locks after 7). Start the reMarkable OS once (Reboot into reMarkable; its own start logs in and resets the count), then come back and run `sudo omarkable-storage retry`, then restart the desktop (`sudo systemctl restart omarkable-session`).
- `the reMarkable's data partition has errors recorded`: start the reMarkable OS once; it checks the partition at every start.
- `no verified home ... (omarkable-storage setup)`: `storage.env` says data but there is no home there; run `sudo omarkable-storage setup`.
- To keep the home in the slot again: as root, `printf 'OMK_STORAGE=slot\n' > /etc/omarkable/storage.env` and restart; the slot's own `/home/omk` is used (empty after `free-old`).

**The bar warns "N MB" with an alert sign**: the system slot has under 300 MB free. Move the home if it is still in the slot (`sudo omarkable-storage setup`, then `free-old`), or remove packages.

**Your files when leaving full mode**: `./uninstall-omarchy.sh --full` asks at the end whether to remove `/home/omarkable` (type `REMOVE DATA`) or keep it (Enter, the default). Kept files stay on the tablet's data partition; remove them later with `./uninstall-omarchy.sh --full` from this computer (it asks again; type `REMOVE DATA`). The reMarkable-side `install-full.sh` is gone after `--all`, so that is the command to use, or copy them off first with `scp -r`.

## 13. Back to a plain reMarkable: `./reMarkable-clean-wipe.sh`

`./reMarkable-clean-wipe.sh` makes the tablet a plain reMarkable again, from a tablet that still starts the reMarkable OS or omarkable full mode. It takes omarkable off first (`./uninstall-omarchy.sh --all`, with that script's own questions), then has the tablet's own updater ask reMarkable's own update service for the release reMarkable offers it and write it to the spare slot, and restarts into it. With `--image FILE` (an update file you obtained from reMarkable) reMarkable's own installer writes that file instead, and `--both` does the other slot too. Your notebooks, settings, Wi-Fi, SSH key and Developer Mode stay. A tablet that does not start at all needs reMarkable's USB recovery (section 9); section 13.3 explains why nothing else can help there.

reMarkable's software comes from reMarkable only. omarkable never downloads, stores, ships or mirrors it, and uses no third-party copy (13.2).

**Run on a real tablet on 2026-12-28** (13.5): from full mode on reMarkable 3.29.1.0, the uninstall took 196 s and the default source ended with exit 7 (reMarkable offered nothing newer than 3.29.1.0): both slots hold reMarkable 3.29.1.0, the notebooks are unchanged, Developer Mode is on. `--image FILE` is still tested only with fakes.

### 13.1 Commands

```
./reMarkable-clean-wipe.sh --dry-run                 # the whole plan, read from the tablet; changes nothing
./reMarkable-clean-wipe.sh                           # the release reMarkable's update service offers the tablet, on the spare slot
./reMarkable-clean-wipe.sh --image FILE.swu          # a reMarkable update file you obtained from reMarkable
./reMarkable-clean-wipe.sh --image FILE.swu --both   # that file on both slots (one restart per slot)
./reMarkable-clean-wipe.sh --wipe-notebooks          # also delete the notebooks at the end (off by default)
```

Options as the installer's: `--host`, `--key`, `--wait`, `--verbose`; `--yes` answers none of the typed questions; `--version V` (with `--image`) refuses a file that holds another release. The root password, when the computer's key is not on the tablet yet, is asked once in a hidden prompt and never stored, logged or put on a command line (the installer's own login step, docs/install.md "Safety and privacy").

What it does, in order (each step prints what it checks; `--dry-run` shows the same without changing anything):

1. **omarkable off the tablet**, when it is there (light mode, full mode on a slot, the reMarkable-side launcher): `./uninstall-omarchy.sh --all` runs with your `--host`, `--key`, `--wait` and `--dry-run`, and asks its own questions (`reMarkable`, `RESTORE root_b`, `REMOVE`, `REMOVE DATA`). If it fails, nothing of the reMarkable OS is touched (exit 15). The uninstall already puts the reMarkable OS back on the spare slot (the slot as it was before omarkable, or a copy of the running reMarkable slot).
2. **Where the release comes from.** By default from reMarkable's own update service, asked by the tablet itself (13.4): no file passes through the computer, and the tablet's id and reMarkable's token never leave the tablet. With `--image FILE`: the file is checked on the computer before anything goes to the tablet: the release its signed `sw-description` names (3.22 or newer; older releases use reMarkable's older A/B schema, which reMarkable's installer refuses on this tablet; with `--version`, exactly that release), reMarkable's RSA signature over `sw-description` with the update key read from the tablet's own reMarkable OS (`/usr/share/swupdate/swupdate-payload-key-pub.pem`), the hardware it names (`ferrari`, hardware `1.0`), and the sha256 of every part it lists. Any mismatch stops here (exit 10 or 7); nothing was sent.
3. **The reMarkable's automatic updates** go back to the value omarkable recorded when it switched them off (normally the uninstaller already did; recorded "absent" means the factory default, on). Without a record the setting is left as it is.
4. **The plan on the tablet** (`host/remote/rm-restore.sh service-plan`, or `plan` for a file, which is first copied to `/home/root/.cache/omarkable-clean-wipe/`, removed at the end): the tablet checks it runs the reMarkable OS on a Paper Pro, which slot it runs from (the boot state register and the kernel's `root=` must agree), that the spare slot holds no omarkable, that no reMarkable update is staged and its last start was acknowledged (`swu_status=0`, `swu_applied=0`), that reMarkable's slot switch `rm-apply-ota.service` is enabled, the battery (30 % or charging), and for the default source: that reMarkable's updater runs (`swupdate.service`), that its server settings (written by reMarkable's `memfaultd` at every start into `/tmp/swupdate.cfg`) point at a `remarkable.com` host, of which only the host name is printed, that its `swupdate-ipc` has the check-now command, and that the tablet is online (a default route); for a file: reMarkable's installer and key, the file's sha256 and release again, room in `/tmp`. Any BLOCKED line stops here (exit 12).
5. **You type `REINSTALL root_b`** (or `root_a`). Default source: with the plan id of that plan, the tablet's own updater is asked to check now (`swupdate-ipc hawkbitcfg -t`). When reMarkable offers a release, reMarkable's updater downloads it from reMarkable, checks reMarkable's signature, the hardware and every part, and writes the slot's root partition and its bootloader copy, exactly as every reMarkable update does; its polling is switched off again afterwards (`-d`, as reMarkable starts it). When it does not start a download within 240 seconds, reMarkable offers this tablet nothing newer than it runs: nothing was written (exit 7), and `--image FILE` is the way to reinstall a release you have as a file. With a file: reMarkable's update service is stopped until the restart (so no automatic update runs beside this one; it is never masked), and reMarkable's own installer `swupdate-from-image-file` checks and writes the slot. Either way the slot is then read back read-only: it must hold a reMarkable release, a kernel, and be marked to start (`swu_status=1`). A failure leaves the tablet on the slot it runs; nothing switches at the next restart (exit 15).
6. **The restart**: reMarkable's `rm-apply-ota.service` switches to the new slot on the way down; the script waits for the reMarkable OS to answer with a new boot id from that slot and the release, then for reMarkable's start check (`rm-sanity`, about a minute). If the tablet comes back on the old slot, it says so (exit 17): the old slot works as before. The stock SSH identity is kept across slots (it lives in `/home/root/.dropbear`), so no identity message is expected. The other slot keeps the release it had as the fallback, as after every reMarkable update.
7. **`--both`** (with `--image`): steps 4 to 6 again for the other slot, with `REINSTALL root_a` (or `root_b`). Afterwards both slots hold the release, each written by reMarkable's installer. Without `--image` it is refused: reMarkable's service offers a release once.
8. **Notebooks**: kept. With `--wipe-notebooks` the script deletes everything in `/home/root/.local/share/remarkable/xochitl` (notebooks, PDFs, ebooks) after you type `WIPE NOTEBOOKS` (Enter keeps them), stopping and restarting the reMarkable app once. It refuses before changing anything while the tablet is signed in to the reMarkable cloud: a later sync could then delete them in the cloud as well. Sign out first, or use reMarkable's own reset (section 13.3).

For scripts without a terminal: `OMK_CONFIRM_REINSTALL_B="REINSTALL root_b"`, `OMK_CONFIRM_REINSTALL_A="REINSTALL root_a"`, `OMK_CONFIRM_WIPE_NOTEBOOKS="WIPE NOTEBOOKS"`, plus the uninstaller's names (section 2).

Exit codes: 0 done, 2 option, 3 tool missing (`openssl` for `--image`), 4 not reachable, 5 SSH, 6 not a Paper Pro, 7 nothing to install (reMarkable offers no newer release, or the file is not the release asked for or older than 3.22; nothing changed), 10 the `--image` file failed reMarkable's checks (nothing sent), 12 the tablet refused the plan, 13 a phrase was not typed, 15 omarkable could not be removed or a step failed, 17 the tablet did not come back on the new slot, 130 interrupted. A rerun is safe: an interrupted run before reMarkable's updater finished changes nothing that the next start sees.

### 13.2 Where reMarkable's software comes from, and reMarkable's license

Only from reMarkable, in one of reMarkable's own ways: the tablet's own update (by default the script asks the tablet's updater to check now, the same updater, settings and identity reMarkable set up for its Settings > General > Software check), or a file you obtained from reMarkable (`--image`). reMarkable publishes no per-release download address for its update files, and its recovery tool's server holds recovery artefacts, not update files (13.4). Third-party copies of reMarkable's update files exist and community tools download from them; reMarkable does not run them, and its End User License Agreement (support.remarkable.com, read 2026-12-27) says you may not "copy ... the Software" or "distribute ... the Software". The owner ruled (2026-12-28) that omarkable never uses or defaults to such a copy: nothing in omarkable names one or downloads from one, and `tests/host/test-clean-wipe.sh` fails if one is named.

### 13.3 What restores a Paper Pro to reMarkable's software (research, 2026-12-27 and 2026-12-28)

Labels: VERIFIED means read on the operator's tablet (stock 3.29.1.0, read-only), read in reMarkable's 3.29.1.0 update image, reMarkable's own tool or its published U-Boot source, or run here; SOURCE CLAIM means another party's documentation or code; UNVERIFIED means not seen on the tablet yet.

**A tablet that starts the reMarkable OS (or full mode, which can restart into it):**

| Path | What it is | Keeps notebooks | Developer Mode after | Label |
| --- | --- | --- | --- | --- |
| reMarkable's own update (Settings > General > Software, automatic, or the script's default) | the tablet's own updater asks reMarkable's update service (13.4) and writes the offered release to the spare slot. Only a newer release offered to that tablet | yes | on | VERIFIED (the stock files); SOURCE CLAIM (Memfault's and swupdate's code, 13.4) |
| A local update file with reMarkable's installer (`--image`) | `/usr/sbin/swupdate-from-image-file FILE.swu`: refuses an image of the older A/B schema, then runs `swupdate -k /usr/share/swupdate/swupdate-payload-key-pub.pem -H ferrari:1.0 -e stable,copy2` (`copy1` from `root_b`) `-f /tmp/swupdate.cfg -i FILE`. At the next clean restart `rm-apply-ota.service` runs `rootdev --switch` when `swu_status=1`; `rm-sanity` clears `swu_applied` and the counter a minute after the start | yes | on | VERIFIED |
| What reMarkable's update file does | 3.29.1.0 (`remarkable-production-image-3.29.1.0-ferrari-public.swu`, 233,610,240 bytes): `sw-description`, its 384-byte RSA-3072 signature (verified here with openssl and the tablet's key; one changed byte fails it), the root filesystem (`ext4.verity.gz`), `imx-boot` and three scripts. `preinstall.sh` refuses an image whose signing-key hash does not match the chip's (`srk_hash`) and writing over the running root; `update-bootloader.sh` writes `imx-boot` into the other slot's eMMC boot partition (33 KiB offset, `force_ro` lifted for the write, read back and compared) unless it is already identical; `postinstall.sh` leaves the switch to `rm-apply-ota` and clears the new slot's error counter | | | VERIFIED (the image's own files) |
| Community tools (codexctl and others) | install a file with the same `swupdate` call; they download reMarkable's files from third-party copies that reMarkable does not run. Not used by omarkable (13.2) | yes | on | VERIFIED (codexctl's code at 223a323) |
| Factory reset in Settings | the reMarkable app's own reset (`FactoryResetWindow.qml` in xochitl); systemd's factory-reset units on the slot do nothing here (`ConditionFirmware=uefi`). It deletes the files on the tablet and signs out; the system slots stay as they are | no | SOURCE CLAIM: on | VERIFIED (it is xochitl's); SOURCE CLAIM (what it deletes: reMarkable support, remarkable.guide FAQ) |

**A tablet that starts neither slot:**

| Path | What it is | Label |
| --- | --- | --- |
| The automatic fallback | SPL counts every start per slot; a slot at 3 makes it start the other one; both at 3 (or a `recovery` reboot) enter the chip's USB serial download mode | VERIFIED (U-Boot `spl.c`, section 3, full-mode.md section 2) |
| USB recovery mode by hand | tablet on and on USB, power held 25 to 30 s, released, pressed 1 to 3 s; the computer sees `1fc9:0134` | VERIFIED (reMarkable's recovery-mode page; section 9) |
| `rm_recover` (reMarkable's recovery tool) | Linux and macOS command line, the desktop app on Windows. It fetches the latest recovery release from reMarkable's own server `device-recovery.cloud.remarkable.com`, loads reMarkable's signed `imx-boot` over USB with NXP's `uuu` and writes the root image to the eMMC. `restore` keeps notebooks where it can, `reset` erases them; both turn Developer Mode off. What it downloads: 13.4 | VERIFIED (the page, the tool, 13.4) |
| Our own `uuu` recipe | with secure boot closed the chip's ROM loads only a bootloader signed by reMarkable, so a recipe needs reMarkable's own `imx-boot` (what `rm_recover` downloads); a bootloader omarkable builds cannot be loaded. The Paper Pro Move project chiappa drives that mode with stock `uuu` and reMarkable's image; no such recipe is tested on the Paper Pro, and omarkable does not script it: `rm_recover` is the supported path | VERIFIED (HAB and the signed bootloader, hardware.md section 5); SOURCE CLAIM (chiappa's recovery notes, for the Move) |
| What only reMarkable support can do | a tablet that does not enter recovery mode or is not seen as `1fc9:0134`, an eMMC or board fault, anything under warranty: reMarkable says faults caused by Developer Mode are not covered by its warranty or Protection Plan | SOURCE CLAIM (reMarkable support's Developer mode page) |

So: from a tablet that starts, reMarkable's software goes back with reMarkable's own updater, keeping notebooks and Developer Mode (`./reMarkable-clean-wipe.sh`, or `--image FILE --both` with a file from reMarkable). From one that does not, only reMarkable's `rm_recover` (or reMarkable support) brings it back, and Developer Mode is off afterwards.

### 13.4 How the tablet's own updater gets reMarkable's software (research, 2026-12-28)

- **The updater and its server.** VERIFIED (the stock root, read-only): `swupdate.service` runs reMarkable's `swupdate` with its hawkBit client ("suricatta") started with `-d` (09-swupdate-args: "disables the polling of the backend. Swupdate now waits for ipc commands") and `-x` (no TLS certificate check). `/etc/swupdate.cfg` says reMarkable's `memfaultd` adds the server settings and the identify values and writes the result to `/tmp/swupdate.cfg` at every start; `/etc/memfaultd.conf` names `base_url` `https://device.cloud.remarkable.com` and holds a `project_key` (not printed). `update-engine.service` (`fakeupdateengine_service`, D-Bus `no.remarkable.update1`, requires `swupdate.service`) is what the reMarkable app talks to. `/usr/bin/swupdate-ipc` is on the slot.
- **The identity.** SOURCE CLAIM (Memfault's open-source `memfaultd`, `libmemfaultc/src/swupdate.c`): the hawkBit url is `base_url` plus `/api/v0/hawkbit`, the tenant `default`, the controller id the tablet's device id, and the gateway token the `project_key` from `memfaultd.conf`; the identify values are `memfault__current_version`, `memfault__hardware_version` and `memfault__software_type`. The token sits in the release's read-only root image, so it is the same on every tablet of that release; no device certificate or hardware-bound key takes part in the update check. Either way, omarkable never reads, prints or sends these values: only the tablet's own updater uses them.
- **Which release.** SOURCE CLAIM (the hawkBit device API and swupdate's client): the updater asks for its controller's state and gets a deployment only when the server has assigned one to that device; no request names a version. reMarkable's service decides from the identify values (the running release, the hardware) and offers its current release when it is newer than the one the tablet runs, or nothing. A specific or the same release cannot be asked for.
- **Asking it from a script.** Two ways were weighed. A client of our own that sends the token and id from `/tmp/swupdate.cfg` was rejected: it would be a second client acting with reMarkable's credentials, it would have to repeat the updater's identify data and status feedback or leave the deployment open on reMarkable's server, and it would get the same single release. Asking the tablet's own updater to check now was chosen: swupdate's own IPC command `swupdate-ipc hawkbitcfg -t` ("Enable and check for update"), after which reMarkable's updater does everything itself, with reMarkable's checks and reports, and polling goes off again (`-d`). Nothing is redistributed and nothing comes from a third party.
- **reMarkable's recovery server.** VERIFIED (2026-12-28): `rm_recover` 1.14.1 for Linux x86_64 from `device-recovery.cloud.remarkable.com/host/1.14.1/x86_64-unknown-linux-gnu-public/bin/rm_recover` matches the sha256 on reMarkable's developer page (`2e835990...14662`). Its strings name the server, `host/release-latest` (1.14.2), `device/release-latest` (3.28.0.172, older than the 3.29.1.0 the tablet runs), `remarkable-production-image`, `.wic.bmap`, `.ext4.verity.gz`, `-imx-boot` and the `uuu` scripts, and no `.swu`. The server refuses listing (403), and guessed paths for a `.swu` or a root image answer 404. So it serves recovery artefacts (a root image, a bootloader, `uuu` scripts) of the latest recovery release, at paths the tool computes, not the signed update file reMarkable's installer takes: no option is built on it.
- VERIFIED on the tablet (2026-12-28, the first real run, 13.5): 3.29.1.0's `swupdate-ipc -h` lists hawkbitcfg's `-t, --trigger`, while `swupdate-ipc hawkbitcfg -h` prints nothing. v1.0.3's plan read the latter and refused every tablet ("no check-now command", exit 12); the plan now reads `swupdate-ipc -h` (`tests/host/test-clean-wipe.sh` plays the tablet's real help). `swupdate-ipc hawkbitcfg -t` was accepted, and with no release offered nothing was downloaded or written within 240 s. UNVERIFIED until reMarkable offers a release: the journal lines of a real download (`Software Update started`, `SWUPDATE successful`, `SWUPDATE failed`) and that the check alone starts it without the reMarkable app.

### 13.5 What is verified, and what is not yet

- VERIFIED, read-only on the operator's tablet (2026-12-27, from full mode, the reMarkable slot mounted `ro,noload` and unmounted in the same command): the updater settings, `swupdate-from-image-file`, `rm-apply-ota.sh`, `rm-sanity.sh`, `rootdev`, the update key (RSA-3072), the stock SSH host key's home (`etc-dropbear.mount` binds `/home/root/.dropbear`), that there is no `devicetoken` in `xochitl.conf` on 3.29.1.0 (the cloud sign-in lives in `UserToken` and `~/.local/share/remarkable/user-auth/<id>/credentials.json`).
- VERIFIED on this computer: the signature and part checks pass on reMarkable's 3.29.1.0 update file with the tablet's key, and fail for another release name or one changed byte.
- VERIFIED with fakes: `tests/host/test-clean-wipe.sh` (bash 3.2 with BSD tools and bash 5 with GNU tools; the default source with an offered release, none, a failed or unmarked update, every refusal, `--image` on both slots, the uninstall first, the tablet's id and token never in the output or on a command line, the password never on argv or in a file, no download by the computer, no third-party copy named).
- RUN on the operator's tablet, 2026-12-28 22:29 to 22:42 EST (reMarkable Paper Pro on reMarkable 3.29.1.0, omarkable full mode v1.0.803 on root_b, battery 99 % and charging, Wi-Fi with internet), from a fresh clone of the public v1.0.3 (v1.0.801-59b9b5c), the typed answers from the environment (`OMK_CONFIRM_*`, REMOVE DATA included). Seconds from the transcript's timestamps:

| Phase | Seconds | Result |
| --- | ---: | --- |
| checks, connect (full mode's pinned identity), key login | 1.5 | ok with `--key FILE` (this computer's key has another name; without it the default `~/.ssh/omarkable_ed25519` is missing, which step 2 said as a changed identity, exit 5; it now says the key is not on this computer and names `--key FILE`, exit 19) |
| uninstall --all: restart into the reMarkable OS | 31 | ok |
| uninstall --all: files to the tablet, the plan | 12 | ok |
| uninstall --all: launcher off root_a, updater masked for the session | 9 | ok |
| uninstall --all: root_b copied from root_a (`dd`, both sha256) | 110 | ok |
| uninstall --all: AutoUpdate back (recorded absent), full mode's files removed | 11 | ok |
| uninstall --all: `/home/omarkable` (35,625 files, 12.3 GB) counted and removed (REMOVE DATA) | 14 | ok |
| uninstall --all: light mode, the final check | 6 | ok, exit 0 inside the wipe |
| the plan (`service-plan`) | 2 | v1.0.3: BLOCKED, exit 12 (the check-now probe, 13.4); with the fix: ok |
| REINSTALL root_b, `swupdate-ipc hawkbitcfg -t`, waiting for an offer | 243 | exit 7: no release newer than 3.29.1.0 offered; nothing written |

  End state, read over SSH from the reMarkable OS: root_a running, both slots `Codex Linux 3.29.1.0` with a `/boot/fitImage` and no omarkable file (each mounted `ro,noload`), `root_part=a`, both error counters 0, `swu_status=0`, xochitl and swupdate active, 0 failed units, AutoUpdate absent (the factory default, on, as recorded before omarkable), `/home/root/omarkable` and `/home/omarkable` gone, no omarkable unit, Developer Mode on (the SSH login itself), the xochitl notebooks unchanged (the same count and the same sha256 over every file before and after). The run with the fix (its uninstall said nothing to remove) took 247 s. omarkable full mode was then installed again from the same clone ([install-speed.md](install-speed.md) section 8, third timing).
- NOT run on a tablet yet: `--image FILE` (that reMarkable's installer accepts a reinstall of the release already on the other slot), `--both`, `--wipe-notebooks`, and an update reMarkable actually offers (`swu_status=1` afterwards, the restart into it, the time per slot).
