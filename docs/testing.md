# Testing on the tablet

Results of device test runs on a real reMarkable Paper Pro, newest last. Each run lists its steps with the commands, what came back and when (UTC). The design behind each feature is in its area doc.

## Before the tablet: host tests and the simulator

Every change first passes the host tests, which need no tablet:

1. `tools/dev.sh setup` checks your computer (macOS or Linux) and prints any missing tool with its install command. Expected last line: `setup: ready`.
2. `tools/dev.sh test` runs every suite of [AGENTS.md](../AGENTS.md), "Check and test" (`tools/test-all.sh`, in order, stopping at the first failure). Expected last line: `ALL GREEN`. A slow run can go in parts: `tools/test-all.sh --list` numbers the suites and `tools/dev.sh test PATTERN ...` runs those whose command contains a pattern.
3. A change to the session can be seen without the tablet: `tools/dev.sh sim up`, `tools/dev.sh sim sync`, `tools/dev.sh sim shot NAME` ([simulator.md](simulator.md)). The panel, suspend, Wi-Fi, USB, real pen latency and the kernel still need the tablet.
4. On the tablet: `tools/dev.sh tablet` runs `device/omk-sync.sh --dry-run`, then the sync once you answer `y`.

## Results 2026-12-25 kernel choice

What was tested: the kernel choice of [full-mode.md](full-mode.md) section 14 (product `main` 8ab21e0 plus `wip/kernelverify`), on the operator's Paper Pro with reMarkable 3.29.1.0 on `root_a` and omarkable full mode on `root_b`, over USB (10.11.99.1). At the start `root_b` ran omarkable's kernel copied in by hand earlier that night (`/boot/fitImage` = the pinned `54db7482...`, `/boot/fitImage.stock` = reMarkable's), with no `kernel.env`, so the slot recorded no kernel choice and `install-full.sh switch` from the reMarkable side had refused it. All VERIFIED.

| Step | Time (UTC) | Command | Result |
| --- | --- | --- | --- |
| 1. The release | 07:57 | `gh release download v6.12.49-omk1 -R peconi/omarkable-kernel -p fitImage -p 'modules-*' -p SHA256SUMS`, then `shasum -a 256 -c --ignore-missing SHA256SUMS` | download 1.0 s; `fitImage: OK`, `modules-6.12.49-omarkable-3.29.1.0.tar.gz: OK`; `SHA256SUMS` itself hashes to `4939aba4...`, the value in `full/kernel-pin.env` |
| 2. The new scripts into the running slot | 07:59:28 | `device/omk-sync.sh --host omk-full --dry-run`, then without `--dry-run` | listed exactly `full/install-full.sh`, `full/kernel-pin.env`, `full/overlay/usr/bin/omarkable-kernel` and `share/packages.txt`; applied in about 6 s, `restart: none`; the tablet's `/usr/lib/omarkable/full/{install-full.sh,kernel-pin.env,omk-slot.sh}` hash like the repository's |
| 3. The kernel files | 07:59:42 | `mkdir -p /var/lib/omarkable/kernel/v6.12.49-omk1`, `scp` of `fitImage` and the modules tarball | 0.8 s; sha256 on the tablet equal to the pin |
| 4. Status before | 07:59:45 | `omarkable-kernel status` | `slot_kernel=unrecorded`, `slot_kernel_check=FAILED: boot/fitImage (sha256 54db7482...) is not the stock kernel, and the slot records no kernel choice`; `slot_fitimage=the pinned omarkable kernel` (1.5 s) |
| 5. Record our kernel | 07:59:48 to 08:00:03 | `omarkable-kernel set omarkable`, then `--execute --plan-id b8f474494242c928 --confirm "KERNEL root_b"` | plan in 2.0 s with no BLOCKED line: `would write: lpgpr rootb_errcnt=2`, then the kernel step, then the restart (`swu_applied` was 1 already, so no write for it); performed in 6 s: `kernel: / now starts the omarkable kernel`, `OMK_KERNEL_REBOOT_QUEUED` |
| 6. Back in full mode | 08:00:23 | `uname -r`, `cat /sys/devices/platform/lpgpr/rootb_errcnt`, `omarkable-kernel status` | SSH 20 s after the restart, `boot-ok: root_b acknowledged` at 08:00:27; `6.12.49-omarkable-3.29.1.0`, `0`, `slot_kernel=omarkable 6.12.49-omarkable-3.29.1.0`, `slot_kernel_tag=v6.12.49-omk1`, `slot_kernel_check=ok`; `kernel-manifest.sha256` has 211 lines (the fitImage and 210 module files); `systemctl is-system-running` running, no failed unit |
| 6. Panel, Wi-Fi, sync | 08:00:59 | session log, `/proc/interrupts`, `grim`; `iwctl`, `ping -4`, `curl`; `su omk -c 'omarkable-rmsync status'` | `panel ready: 63 display interrupts` 4 s after the bridge started; the desktop drawn (bar, workspaces, clock, Wi-Fi, battery, the logo wallpaper); Wi-Fi connected, archlinuxarm.org 36 ms, https 200; rmsync `paired: yes`, mirror with 99 documents, nothing in it touched |
| 7. To the reMarkable software | 08:01:42 | `omarkable-reboot-to-remarkable --yes` | the automatic-update warning, `next start: root_a (boot partition 1)`; SSH on the stock side at 08:02:08: `root=/dev/mmcblk0p2`, 3.29.1.0, xochitl active (started by itself; never started or stopped by hand) |
| 7. The payload | 08:02:18 | `scp -r full omk-tablet:/home/root/omarkable/payload/`; `sh /home/root/omarkable/payload/full/install-full.sh kernel status` | `slot_kernel=omarkable 6.12.49-omarkable-3.29.1.0`, `slot_kernel_check=ok` (6.2 s) |
| 7. The switch that refused before | 08:04:10 to 08:04:38 | `install-full.sh switch` at 133 s uptime, then `--execute --plan-id 7f56be11a3322cbc --confirm "BOOT root_b"` | plan in 12.9 s with no BLOCKED line: `slot_kernel=omarkable 6.12.49-omarkable-3.29.1.0 (fitImage sha256 54db7482...)` and the one-attempt note; performed: `next start: root_b (boot partition 2)`, `OMK_FULL_REBOOT_QUEUED` |
| 7. Full mode again | 08:04:59 | as step 6 | SSH 21 s after the restart, acknowledged at 08:04:58; our kernel, `rootb_errcnt=0`, `roota_errcnt=0`, `swu_applied=1`, `boot_flow=regular`, `slot_kernel_check=ok`; `panel ready: 57 display interrupts`; desktop drawn; Wi-Fi connected; rmsync paired, 99 documents |
| 8. Stock kernel from full mode | 08:06:01 to 08:06:28 | `omarkable-kernel set stock`, plan `2d35aa90b3ac51c7`, performed | `kernel: / now starts the stock kernel`; acknowledged 24 s after the restart; `uname -r` `6.12.49+git-imx8mm-ferrari-geadc2c7b4701`, `slot_kernel=stock`, `slot_kernel_check=ok`; `/boot` without `fitImage.stock`, only the stock module tree; panel ready (47 interrupts), Wi-Fi connected |
| 8. Our kernel from the reMarkable side | 08:06:59 to 08:08:22 | `omarkable-reboot-to-remarkable --yes`; the two kernel files to `/home/root/omarkable/full/kernel/v6.12.49-omk1/`; `install-full.sh kernel set omarkable`, plan `f16b858acd92aa21`, performed | plan 11.8 s, no BLOCKED line; performed in 30.9 s (updater masked, slot idle, mounted read-write, kernel put in, unmounted, checked on a read-only mount, updater back); `kernel status`: `slot_kernel=omarkable`, `slot_kernel_check=ok`; no mount and no lock left |
| 8. Switch and back on our kernel | 08:09:38 to 08:10:34 | `install-full.sh switch` (127 s uptime), plan `4d09335c4dd4ae0e`, performed | SSH 16 s after the restart, acknowledged at 08:10:13; `6.12.49-omarkable-3.29.1.0`, `rootb_errcnt=0`, `slot_kernel=omarkable`, `slot_kernel_check=ok`, no failed unit, panel ready (59 interrupts), desktop drawn, Wi-Fi connected, rmsync paired with 99 documents |

The tablet was left in full mode on omarkable's kernel, the slot recording `kernel=omarkable`, on the desktop.

Every restart into full mode tonight, with either kernel, was acknowledged 20 to 24 s after the restart command; none fell back.

Found during the run and fixed (each test failed on the code before the fix: `full/tests/test-install-full.sh` 99 passed, 2 failed, then 101 passed; `tests/host/run.sh` `omk-sync` failed 14 checks, then passed):

- A full-mode slot prepared before the kernel choice had no `install-full.sh`, kernel pin or `omarkable-kernel`, and the dev loop did not bring them: `device/omk-sync.sh` now also pushes `full/install-full.sh`, `full/kernel-pin.env` and `full/lib/*`, and `device/omk-apply.sh` installs them flat into `/usr/lib/omarkable/full` (0644, owner root, renamed into place) the way `install-full.sh prepare` lays them out. Step 2 above used it.
- In full mode the plan ended in `To perform exactly this plan: /usr/lib/omarkable/full/install-full.sh kernel set ...`; it now names `omarkable-kernel set ...`, the command the docs give (both run the same script).
- `kernel: ` followed by an empty tree name in full mode now prints `/`.

Notes:

- A kernel wake lock does not survive a restart: the agents' `omk-agent-p2` lock in `/sys/power/wake_lock` was gone after each restart and was taken again each time, so the session's auto-sleep could not suspend the tablet under the test.
- The tablet's copy of `install-full.sh` is 8ab21e0's; the two message fixes above reach it with the next `device/omk-sync.sh --host omk-full`.
- Also in this branch: `full/keep.txt` keeps `swayidle` and `iw` (the session's auto-sleep and the power profiles run them; test 31b failed before). The running slot has both (`pacman -Q`: `swayidle 1.9.1-1`, `iw 6.17-1`).

## Results 2026-12-25 GPU kernel

What was tested: the `omarkable-gpu` kernel choice and Graphics acceleration ([full-mode.md](full-mode.md) section 14, [hardware.md](hardware.md) section 2.3), branch `wip/gpu`, on the same tablet (reMarkable 3.29.1.0 on `root_a`, full mode on `root_b` running the `omarkable` kernel at the start). All VERIFIED.

| Step | Time (UTC) | Command | Result |
| --- | --- | --- | --- |
| 1. The GPU fitImage | 09:21 | `gh release download v6.12.49-omk1 -p 'fitImage*'`, `shasum -c`; copied to `/var/lib/omarkable/kernel/v6.12.49-omk1/fitImage-gpu` | `72cb7d06...` both sides; its FIT holds the same kernel Image as `fitImage` (`fc08edea...`) and four device trees that differ from reMarkable's only in `gpu@38000000` (`vivante,gc`, 3D core registers and interrupt, etnaviv's clock names, GPU PLL 800 MHz, `okay`) and `omarkable,variant = "gpu"` |
| 2. The scripts | 09:27 | `device/omk-sync.sh --dry-run`, then applied | exactly `full/install-full.sh`, `full/kernel-pin.env`, `full/overlay/usr/bin/omarkable-kernel` |
| 3. Switch on | 09:29:44 | `omarkable-kernel set omarkable-gpu`, then `--execute --plan-id ... --confirm "KERNEL root_b"` | the plan armed `rootb_errcnt=2` first; acknowledged at 09:30:08 (24 s); `etnaviv-gpu 38000000.gpu: model: GC600, revision: 4653`, `/dev/dri/card1` and `renderD128`, `slot_kernel=omarkable-gpu`, check ok |
| 4. Mesa | 09:33 | `eglinfo -B` (mesa-utils, installed for the test and removed after) | `Vivante GC600 rev 4653`, `OpenGL ES 2.0 Mesa 26.3.3` |
| 5. Renderers | 09:38 to 10:07 | `OMK_RENDERER=pixman` / `gles2` in `state/session.conf`, session restarts, `tools/bench/gpu/*` | GLES2 with bridge 0.2.0: the session fails ("compositor offers no XRGB8888/ARGB8888 shm buffer"; reverted at once); with a test bridge accepting `XBGR8888` (bind-mounted for the runs, never installed): numbers in hardware.md 2.3, GLES2 slower in every case; screenshot of the GLES2 desktop from the bridge's `dump` correct and upright |
| 6. Suspend with the GPU in use | 10:09 to 10:11:46 | `omarkable-display sleep 60` under sway on GLES2, agent wake locks dropped for the run | `deep`, woken by the RTC (IRQ 21), no etnaviv message, rendering afterwards as before |
| 7. Settings | 10:13 to 10:15:28 | the Graphics acceleration row (screenshot: On), then the button's command `foot --app-id=org.omarchy.terminal -e omarkable-gpu off`, phrase typed with wtype | the terminal showed the plan and the prompt; after `KERNEL root_b` the tablet restarted, acknowledged at 10:14:55 on `omarkable`, no `renderD128`, the row shows Off |

State left: full mode on the `omarkable` kernel, `OMK_RENDERER` unset (sway on pixman), `fitImage-gpu` kept in `/var/lib/omarkable/kernel/v6.12.49-omk1/` for the Settings row, the test logs in `/var/lib/omarkable/kernel/gpu-bench-2026-12-25/`, agent wake locks re-armed.

## Results 2026-12-26 updates

What was tested: `omarkable update` and `tools/push-update.sh` ([update.md](update.md)), product `wip/update`, in the session simulator (the real full-mode root in a VM, [simulator.md](simulator.md)) and on the operator's Paper Pro in full mode (reMarkable 3.29.1.0 on `root_a`, omarkable on `root_b`, omarkable's kernel v6.12.49-omk3), over Wi-Fi (the address read on the tablet with `ip -4 addr show wlan0`). Times UTC. All VERIFIED unless noted.

| Step | Time | Command | Result |
| --- | --- | --- | --- |
| 1. Simulator, first push | 01:35 | `tools/sim/sim.sh with tools/push-update.sh --host sim --yes` | the sim had no updater: "the copy in the payload applies it (first update)"; v1.0.357-75cdd78-dirty to v1.0.334-0ee01c4, session restarted, package sources set to Omarchy's stable channel |
| 2. Simulator, second push | 01:38 | the same | "the installed updater applies it"; v1.0.334 to v1.0.335-b9d7cdc, `restart: none` |
| 3. Simulator, the menu | 01:38 | `omarkable-update tui` in the session, one finger tap on Check for updates | the floating terminal black on white (screenshot); one tap ran the check as the session user through the sudo rule; GitHub answered with a login prompt and the menu showed the private-repository explanation |
| 4. Simulator, pull from a channel | 01:39 | a bare copy of the repository as `OMK_UPDATE_REPO`, `omarkable-update channel main`, `omarkable update --channel main --yes` | refused, exit 3: main predates the updater (no `device/omk-tree.sh`) |
| 5. | 01:39:57 | `omarkable-update channel sim-test`, `check`, `omarkable update --yes` | check exit 0 with the one-commit changelog; the real `omk-apply.sh` applied it in the real root, VERSION v1.0.336-ce118b7, the new file present; again: "Already up to date." |
| 6. | 01:39:58 | `omarkable update --rollback --yes`, twice | v1.0.335 (the file gone), then v1.0.336 again; the cache 7.8 MB (blobs for the sparse folders only), the kept files 3.7 MB |
| 7. Simulator, packages | 01:36 | `pacman -Sy` with the rendered configuration | exit 0 from arm-stable-mirror.omarchy.org and pkgs.omarchy.org/stable; omarchy 4.6.3. The old configuration's `[aur]` repository (Arch Linux ARM's, not in Omarchy's template) had no installed package |
| 8. Tablet, push over Wi-Fi | 02:20:23 | `tools/push-update.sh --address <Wi-Fi> --key <key> --yes` | route Wi-Fi, identity checked against full mode's key pinned over the cable; first update through the payload's copy; v1.0.359-258762f to v1.0.359-3f7e956 (`restart: shell`: bar and grid restarted); remembered as `omarkable-15bc` in `tablets.conf` (mode 600) |
| 9. Tablet, rollback | 02:21:00 | `omarkable update --rollback --yes` | back to v1.0.359-258762f, which predates the updater: the updater left with that build's `bin/`, so the second rollback had no command. Fixed in 1687871 (the updater is kept on such a rollback) |
| 10. Tablet, push again | 02:29:38 | the same push | v1.0.359-258762f to v1.0.361-88afec1, route Wi-Fi |
| 11. Tablet, the round trip | 02:29:56, 02:30:10 | `omarkable update --rollback --yes`, twice | v1.0.359-258762f ("kept: omarkable-update omarkable omarkable-pacman"), then v1.0.361-88afec1 |
| 12. Tablet, the check | 02:30 | as the session user: `sudo -n omarkable-update check` | no PIN asked (the one rule); exit 2 with the private-repository explanation |
| 13. Tablet, packages | 02:30 | `omarkable-pacman status`, `pacman -Sy` | Omarchy's stable channel configured, full mode's `NoExtract` and `IgnorePkg` carried into `[options]`, `SigLevel = Required DatabaseOptional`; `pacman -Sy` exit 0, omarchy 4.6.3, 5 packages upgradable (not upgraded) |
| 14. Tablet, restored | 02:30:50 | `device/omk-sync.sh --host omk-full` from a clean `origin/main` (ea8c799); the original pacman.conf and mirrorlist back; `/var/lib/omarkable/update` and the sudo rule removed | v1.0.363-ea8c799, no updater; `session.conf`, `pacman.conf` and `mirrorlist` hash as before the test; session active |

Not tested on a tablet: light mode (its updater runs in the chroot through the launcher's `omarkable update` or push-update's `omk-chroot run`), the automatic check over a day, `--system` (only `pacman -Sy`), `--kernel` (it changes the slot's kernel and restarts: the owner's call), mDNS (the tablet does not publish a name yet), a pull from GitHub (the repository was still private, so GitHub asked for a login).
