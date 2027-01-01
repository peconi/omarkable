# Contributing to omarkable

Welcome! We would love your pull requests and bug reports.

When your pull request is merged, we add your name and your GitHub and X links to [CONTRIBUTORS.md](CONTRIBUTORS.md).

omarkable brings an Omarchy-style Linux desktop to the reMarkable Paper Pro. It runs Arch Linux ARM and Omarchy Shell on sway, with terminal and pen apps tuned for the color e-ink screen and the Type Folio keyboard.

You can help with or without a tablet.

## What helps most

- Report bugs you find on a real tablet. The [bug report template](.github/ISSUE_TEMPLATE/bug_report.md) walks you through the details we need.
- Try light mode and full mode on your Paper Pro. Tell us what works and what does not. Reports about new reMarkable OS releases are especially useful.
- Send fixes, add app support or help apps look better on e-ink. Screen refreshes, pen input and touch are good places to start.
- Improve the [user guides](docs/guide/) or the [docs for each part of the project](docs/).

The README's "Status" section lists work in progress. We could use help testing gestures by hand, Bluetooth keyboards and mice, battery life away from a charger and printing a page on a real printer.

## Before you start

For a new feature, a change to how the installer or full mode works, or anything touching the boot chain, [open an issue](https://github.com/peconi/omarkable/issues) first. Let's agree on the approach before you spend time on it.

For small fixes and docs, go ahead and send a pull request.

- [AGENTS.md](AGENTS.md) covers the project layout, the development loop and every test with its expected last line. If you use a coding agent, point it there first.
- [docs/SPEC.md](docs/SPEC.md) defines the contract between the parts. If you need to change another part's interface, change the contract there and update that area's doc in the same change.
- [docs/README.md](docs/README.md) lists every document.

## Other repositories and upstream

This repository covers the installer, session, apps, panel bridge, full mode and docs.

- Send kernel changes to [omarkable-kernel](https://github.com/peconi/omarkable-kernel). It builds on Linux only. See "Building" in its README and its `docs/testing.md`.
- Send changes to omarkable.org to [omarkable-web](https://github.com/peconi/omarkable-web).
- Send changes to system packages or the Omarchy desktop itself to [Omarchy](https://github.com/omacom/omarchy) as pull requests. Read its `AGENTS.md` and `CLAUDE.md` first. Please offer e-ink and memory improvements upstream too if they would help other computers without a GPU or with little memory.

omarkable gets packages from Omarchy's own aarch64 mirrors and runs upstream's Omarchy Shell. We host no package mirror. [docs/upstream.md](docs/upstream.md) explains how we pin `upstream/omarchy` and pick up upstream changes.

Prefer configuration in omarkable's own files over patches to Omarchy. We apply `upstream/patches/` in name order, never with fuzz. The patch queue is empty today.

## Set up

### Get the code

1. Clone the repository with its submodules and enter the checkout.

   ```bash
   git clone --recurse-submodules https://github.com/peconi/omarkable.git
   cd omarkable
   ```

   You should have the product code and the pinned copy of Omarchy.

2. If you already have a checkout, run `git submodule update --init upstream/omarchy` to get the pinned copy. It is a large download. Some tests need it.

Then run `tools/dev.sh setup`. It checks the tools you need on macOS or Linux, prints the install command for anything missing and fetches the Omarchy submodule. It never installs anything itself. The same script runs the tests (`tools/dev.sh test`), the simulator (`tools/dev.sh sim`) and the dev loop on a tablet (`tools/dev.sh tablet`). To build the panel bridge with `bridge/build.sh`, you also need zig or Docker.

### Without a tablet

The [session simulator](docs/simulator.md) runs the real full-mode root and session in an arm64 virtual machine. It simulates the e-ink panel and gives input devices the same names they have on the tablet.

It runs on a Mac with Apple silicon and needs Lima (`brew install lima`), nothing else. Running it on an arm64 Linux machine is designed but not tried yet.

1. Run `tools/sim/sim.sh up`. The first start takes about 15 minutes. Look for `sim: up in N s`.
2. Run `tools/sim/sim.sh sync`. It applies your changes to the simulated session.
3. Try `tools/sim/sim.sh tap X Y` to tap the panel or `tools/sim/sim.sh key super+Return` to send a key combination.
4. Run `tools/sim/sim.sh shot NAME`. You should get `NAME.png` with the simulated panel and `NAME-screen.png`.
5. Run `tools/sim/smoke.sh` for a regression test that takes screenshots along the way.
6. Run `tools/sim/sim.sh down` to stop the simulator.

You need a real tablet to check waveforms, ghosting, pen latency, suspend, Wi-Fi, USB, the kernel and the boot chain.

Use simulator screenshots for development only. Screenshots in the docs and on the website must come from a real tablet.

### With a tablet

Only the 11.8-inch color reMarkable Paper Pro running reMarkable OS 3.29.1.0 is supported. The Paper Pro Move, Paper Pure, reMarkable 1 and reMarkable 2 are unsupported.

The installer refuses untested OS versions. The `--allow-untested-os` flag overrides that check.

#### Get the tablet ready

**Turning on Developer Mode erases the tablet once.** Back up your notebooks before you begin.

1. Sync your notebooks to the reMarkable cloud or export them. Read [the disclaimer](docs/disclaimer.md) and [the recovery guide](docs/recovery.md).
2. Charge the tablet to at least 30% or connect a charger.
3. Turn on Developer Mode under Settings > General > Paper tablet > Software > Advanced > Developer mode.
4. Connect the tablet with a USB-C cable that carries data. The tablet answers at `root@10.11.99.1`.
5. Find the root password under Settings > General > Help > About > Copyrights and licenses. The installer asks for it once and sets up key login.

#### Install light mode once

Light mode runs as an app beside the reMarkable OS. Everything lives under `/home/root/omarkable/`. Full mode uses the spare system slot and keeps the reMarkable OS on the other slot.

1. Run `./install-omarchy.sh --light --dry-run`. You should see the installation plan. Nothing changes.
2. Run `./install-omarchy-light.sh`. The installer sets up light mode on the tablet.

See [docs/install.md](docs/install.md) for the installation guide.

#### Try changes without reinstalling

1. Edit files in `rootfs/`, `apps/`, `branding/dist/` or `full/overlay/`.
2. Run `device/omk-sync.sh --dry-run`. It lists what would change and writes nothing.
3. Run `device/omk-sync.sh`. It detects light or full mode, pushes your changes, applies them and refreshes the running session.
4. Run `device/omk-sync.sh` again. With no more edits, you should see no files listed.

Use `--host H` to choose an SSH destination. The default is `root@10.11.99.1`.

Changes to the kernel, firmware, display runtime or bridge binary still need the installer. See "Dev loop on a real tablet" in [AGENTS.md](AGENTS.md).

#### The way back

Light mode leaves the reMarkable OS unchanged: restart the tablet to return to it. In full mode, choose Go to reMarkable in the power menu or in Settings.

1. Run `./uninstall-omarchy.sh --all --dry-run` to preview the removal plan.
2. Run `./uninstall-omarchy.sh --light` to remove light mode. Use `--full` for full mode or `--all` for both. Each step asks you to type a word before it proceeds.

If something goes wrong, follow [docs/recovery.md](docs/recovery.md).

## Making a change

1. Fork the right repository and create a branch for your change. Any short, descriptive branch name is fine.
2. Keep each commit focused on one change so it can be reverted on its own. Stage files by name instead of using `git add -A`.
3. Change a script and its test in the same commit. For a bug fix, write the test first. Watch it fail on the old code, then fix the bug and watch it pass. Mention in the commit that you saw it fail.
4. Run `tools/check-no-vendor-files.sh` before every commit. The last line must be `check-no-vendor-files: OK`.
5. Use `Area: what changed` for the commit subject. Write in the present tense with no final period. For example, `Full mode: Wi-Fi signal from iwd`. In the body, explain why and list the host tests you ran. If you tested on a tablet, include the mode and reMarkable OS version.
6. Run the checks below on your computer. You do not need a tablet.
7. Open a pull request from your fork against `main` in the right repository. Fill in the template with what changed, why, how you tested it and the related issue. Include the checks and their last lines.

### Checks before a pull request

| Run | What to look for |
| --- | --- |
| `tools/check-no-vendor-files.sh` | `check-no-vendor-files: OK` |
| `bash tests/host/run.sh` | `passed: N, failed: 0` |
| The tests for your area in [AGENTS.md](AGENTS.md), under "Check and test" | The expected last line listed for each test |
| `shellcheck -S warning <files you changed>` | No output |

The host tests run the installer and uninstaller against a fake tablet. They take about two minutes.

"Check and test" also gives one command to run all the tests. It ends with `ALL GREEN`.

A test that prints `SKIP` did not run its checks. For example, `device/tests/test-omarchy-profile.sh` skips without node or the Omarchy submodule. A skip does not count as a pass.

### Scripts and docs

Keep each script's shebang. The available tools depend on where it runs.

- Host scripts in `host/`, plus `install-omarchy.sh` and `device/omk-sync.sh`, must work on macOS with bash 3.2 and BSD tools and on Linux with bash 4 or newer and GNU tools.
- Scripts on the reMarkable OS side use POSIX sh and BusyBox tools.
- Scripts inside the Arch root in `rootfs/`, `apps/` and `full/overlay/` may use bash.

Write docs in plain American English. Keep sentences short. Use numbered steps with the exact command and expected result. Leave out emojis and em dashes.

Add a one-line entry for each new doc to [docs/README.md](docs/README.md). If you learn or correct a hardware fact, update [docs/hardware.md](docs/hardware.md).

## Hard rules

We cannot merge a pull request that breaks any of these rules.

1. **Keep reMarkable files and code out of the repository.** Never commit reMarkable libraries, Qt builds, waveforms (`*.eink`), FPGA bitstreams, firmware, kernels, binaries copied from a tablet or proprietary code, decompiled or otherwise. omarkable reads what it needs from the user's own tablet at run time. Those files never leave the tablet. Only our own ELF builds under `bridge/dist/` are allowed. `tools/check-no-vendor-files.sh` must pass before every commit. See "Built the way reMarkable made possible" in the README.
2. **Keep secrets and personal data private.** Check commits, code, test fixtures, logs and every screenshot. Remove names, home paths, serial numbers, MAC and Bluetooth addresses, Wi-Fi names, account tokens and passwords. Remove all IP addresses except the tablet's fixed USB address, `10.11.99.1`.
3. **Protect the tablet.** Light mode must never change the reMarkable OS partitions. Full mode may write only to the spare slot after typed confirmation. Never weaken the automatic fallback to the reMarkable OS. Open an issue before changing anything near the boot chain.
4. **Respect the license.** By contributing to omarkable, you agree that your work is licensed under the [MIT License](LICENSE). The kernel repository has separate terms for kernel code and scripts. See its `LICENSE`.

## Reporting bugs

Check [Report a problem](docs/guide/troubleshooting.md#report-a-problem) for common fixes. Then [open an issue](https://github.com/peconi/omarkable/issues) using the [bug report template](.github/ISSUE_TEMPLATE/bug_report.md).

Include your tablet model, both software versions, mode, steps, expected result and actual result. Include the kernel if you know it in full mode. For installer problems, include output with `--verbose`.

- Light mode logs are in `/home/root/omarkable/state/logs/`.
- In full mode, check `/var/log/omarkable/session.log` and `journalctl -b`.
- From the reMarkable side, run `sh /home/root/omarkable/payload/full/install-full.sh status` to see full mode's state.

Section 10 of [docs/recovery.md](docs/recovery.md) lists every log and how to read it. For a kernel problem, include `uname -r` and `omarkable-kernel status`.

Remove personal data before posting. Never attach `/home/root/.config/remarkable/xochitl.conf`, anything from `/var/lib/iwd` or anything from `~/.config/omarkable/rmsync/`. They contain account tokens, Wi-Fi passwords or sync tokens.

## Security issues

Do not open a public issue for a security problem. In the repository's Security tab, choose "Report a vulnerability" or email hello@omarkable.org privately. Include what you found, how to reproduce it and the affected version.

## Code of conduct

Be kind and assume good intent. We follow the [Contributor Covenant 2.1](CODE_OF_CONDUCT.md). Send reports to hello@omarkable.org.

## Where to ask

Questions and ideas are welcome. Open a GitHub issue in the repository that covers your question. For the installer, apps, desktop session or docs, start with [omarkable issues](https://github.com/peconi/omarkable/issues).
