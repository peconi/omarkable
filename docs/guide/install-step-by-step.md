# Installing omarkable, step by step

This guide takes you from a reMarkable Paper Pro with its own software to the omarkable desktop in full mode, one step at a time. It says what each question means, what to type, how long each part takes and what to do when something goes wrong. Every step below was run on a Paper Pro on 2026-12-26 (reMarkable OS 3.29.1.0, a Mac over the USB-C cable), except the password question (that computer's key was already trusted, so it was never asked); the times are from that run. The reference for every option and exit code is [Installing omarkable](../install.md).

> [!WARNING]
> omarkable comes "as is", with no warranty. Read the [Disclaimer](../disclaimer.md) and [Recovery](../recovery.md) first. Turning on Developer Mode erases the tablet once: sync your notebooks to the reMarkable cloud or export them before step 2.

## What you need

- A reMarkable Paper Pro (11.8 inch, color) with the Type Folio keyboard, on any reMarkable OS release that has what full mode needs (the installer checks). Tested on 3.29.1.0 (production) and 3.30.0.121 (beta).
- A Mac or a Linux computer with `git`, `ssh`, `curl` and `tar` (a Mac has them).
- A USB-C cable that carries data, and the tablet's charger (keep the tablet charging during the install).
- Wi-Fi on the tablet with internet access, and internet on the computer.
- About 20 minutes with the base image (a 1.8 GB download once), or about 30 minutes when the tablet builds the system itself (an 800 MB download once).

## Overview

| Step | What happens | Time on the test tablet |
| --- | --- | --- |
| 1 | Back up your notebooks | yours |
| 2 | Turn on Developer Mode (erases the tablet once) | a few minutes |
| 3 | Get the code on your computer | under a minute |
| 4 | Run the installer, answer its questions | 15 minutes from the base image, 29 on the tablet (2026-12-28) |
| 5 | First start: PIN, keyboard, writing hand, time zone | 2 minutes |
| 6 | Done: the desktop | |

## Step 1: back up your notebooks

Sync your notebooks to the reMarkable cloud or export them to your computer. The next step erases the tablet. omarkable itself never touches your reMarkable notebooks: an uninstall and a fresh install on 2026-12-26 left every notebook file byte for byte as it was.

## Step 2: turn on Developer Mode

1. On the tablet: Settings > General > Paper tablet > Software > Advanced > Developer mode.
2. Confirm. The tablet erases itself and starts again. Set it up again (Wi-Fi, your reMarkable account) and let your notebooks come back from the cloud.
3. Join Wi-Fi on the tablet (Settings > Wi-Fi). The installer checks that the tablet reaches the internet; full mode takes over this Wi-Fi network by itself.
4. Find the tablet's root password: Settings > General > Help > About > Copyrights and licenses, in the General Information section. You type it once in step 4.

## Step 3: get the code

Open a Terminal on your computer and run:

```
git clone https://github.com/peconi/omarkable.git
cd omarkable
```

## Step 4: run the installer

1. With a reMarkable passcode, unlock the reMarkable on its own lock screen first, so your computer can reach it over the cable.
2. Connect the tablet to the computer with the USB-C cable, and wake it (press the power button once).
3. Run:

   ```
   ./install-omarchy-full.sh
   ```

   To see what it would do first, without changing anything: `./install-omarchy-full.sh --dry-run`.

The installer prints numbered steps, `[1/14]` to `[14/14]`. Lines that start with `ok:` are checks that passed. It asks you five things, plus `Continue? [Y/n]` on a release outside its tested list and one bootloader question (after a reMarkable update, or once after a wipe when the two bootloaders already match); nothing else needs an answer.

| Question | What it means | Type |
| --- | --- | --- |
| `Type the tablet's root password (hidden) and press Enter:` (the first time only) | Just before, the installer created its own SSH key on your computer, `~/.ssh/omarkable_ed25519` (`ok: created ~/.ssh/omarkable_ed25519`); the password adds that key to the tablet, so it is never needed again. The letters do not show while you type, and the password is not stored. If the tablet already trusts a key of yours, run the installer with `--key FILE` and this question does not come. | the password from step 2 |
| `Continue? [Y/n]` | Your release is outside the installer's tested list, 3.29.1.0 (production) and 3.30.0.121 (beta). The installer checked what it could; if something omarkable needs is missing, it stops and names it. | Enter (`n` stops before anything is written) |
| `Install light mode now? [y/N]` | Full mode is built from light mode's system, so light mode comes first (4 GB in the tablet's home; the reMarkable OS is not changed). | `y` |
| `Type OFF to switch them off, or KEEP to leave them on:` | reMarkable's automatic updates write into the slot full mode uses and would erase omarkable. `OFF` is recommended; the uninstaller puts the old setting back. | `OFF` |
| `Build it now? [y/N]` | Builds full mode's system on the tablet. Nothing on the slots changes yet. | `y` |
| `Use the same bootloader as your reMarkable OS for full mode? [Y/n]:` (only when full mode's bootloader differs from the reMarkable OS's, for example after the update to 3.30) | Full mode will start through the same bootloader as your reMarkable OS, so your reMarkable passcode works there. omarkable saves the current one first, checks every byte, and `bootloader restore` puts it back. It is copied right before the restart. `--bootloader-align no` skips it; with `--yes` only `--bootloader-align yes` copies it. | Enter (yes) |
| `Keep full mode on the reMarkable OS's bootloader after future reMarkable updates? [Y/n]:` (only when the two bootloaders already match and no choice is recorded, for example after `./uninstall-omarchy.sh --all`) | Nothing is copied now. With yes, each switch to full mode copies the reMarkable OS's bootloader if the two differ, so your reMarkable passcode keeps working in full mode after the next reMarkable update. `bootloader setting ask` over SSH on the reMarkable side stops that later. `--bootloader-align no` records no; with `--yes` only `--bootloader-align yes` records yes, otherwise nothing is recorded and the installer says so. | Enter (yes) |
| `Type FULL (in capitals) and press Enter to continue:` | The plan for the spare system slot is shown above it. From here the installer backs up the spare slot, writes omarkable to it and restarts the tablet into it. | `FULL` |

What each part does and how long it took (the download depends on your connection):

| Installer step | What you see | Time |
| --- | --- | --- |
| `[1/14]` to `[4/14]` checks | `ok:` lines: the computer's tools, the version, omarkable's kernel (downloaded once, 18 MB), the tablet (model, Developer Mode, OS version, free space, battery, Wi-Fi) | under 10 s |
| `[5/14]` light mode | the Arch Linux ARM download (800 MB, once), the copy to the tablet (about a minute), then the tablet installs packages and apps; it ends with `ok: light mode is installed` | about 15 minutes after the download |
| `[6/14]` automatic updates | the OFF/KEEP question | |
| `[7/14]` and `[8/14]` | the files and the kernel copied, then `Build it now?` and the build: `stage size: ... (budget 3051 MiB)`, `image: ... MiB used of 4096 MiB` | about 8 minutes |
| `[9/14]` the plan | what the slot write will do, then the FULL question | |
| `[10/14]` writing the slot | the backup of the spare slot (about 8 minutes), the write and its read-back check (about 3 minutes) | about 11 minutes |
| `[11/14]` your files | full mode's home and its large apps go to the tablet's 48 GB data partition | about 2 minutes |
| `[12/14]` the way back | the Type Folio chord back to omarkable from the reMarkable OS | seconds |
| `[13/14]` and `[14/14]` | the tablet restarts; `ok: full mode answers at 10.11.99.1`, `ok: boot acknowledged`, `ok: full mode runs omarkable's kernel` (on 3.30: `ok: full mode runs reMarkable's kernel 6.18.37...`) | under 30 s |

It ends with:

```
omarkable full mode is running on root_b.
```

On a tablet updated to reMarkable OS 3.30, full mode's boot partition still holds the 3.29 bootloader and OP-TEE, and reMarkable's key store won't open your files under those once a reMarkable passcode has been set. The bootloader question above fixes this: with yes (Enter), full mode starts through the same bootloader as the reMarkable OS and your passcode works. When full mode's boot partition holds a bootloader omarkable does not know (a reMarkable release before 3.26, or one left incomplete by an interrupted update), the tablet won't start full mode through it, so any answer but yes to the bootloader question stops the installer before it writes to a slot or a boot partition (the omarkable files and the prepared image stay on the tablet for the next run), and says how to go on: run it again and answer yes (with `--yes`, or after an earlier no, add `--bootloader-align=yes`), or run `bootloader align` on the reMarkable side. It stops the same way, before the typed FULL, when it can't offer the copy at all (the reMarkable OS's bootloader is not one omarkable lists: update omarkable or copy it by hand with `bootloader align`; or a check of it failed: `bootloader status` on the reMarkable side names it). If the bootloader was not copied (you answered no, a run with `--yes`, or a reMarkable release newer than your omarkable), full mode makes no unlock attempt and uses none of your 7 tries, also if you turned the passcode off again. The first screen is titled "Files are safe. Rerun the installer". Choose Skip to start the desktop with a temporary home folder; to fix it, run the installer again (after `git pull` when it names a release omarkable does not list yet). Where full mode can check the passcode, the first screen is a number pad instead: type your passcode (on the pad or the Type Folio; it shows as dots and is never stored or logged) and tap Unlock. A wrong passcode says how many tries are left: omarkable takes 3 wrong ones, then stops asking, because the reMarkable locks after 7 in a row; open the reMarkable OS with your passcode once, then run `sudo omarkable-storage retry`. Skip starts the desktop on a temporary home (the bar says `temp home`; what you save there is gone at the next start); `sudo omarkable-storage unlock` in a terminal or over SSH opens your files later. The installer's last two steps, the system update and 1Password and Claude Code, need your files: while they are locked, each says "Your files are locked. This runs after you unlock with your reMarkable passcode." and runs once in the background right after the unlock. If one fails, a notification says how to run it again. Where full mode can't check the passcode (the bootloader was not copied), each says instead: "Your files are locked. Full mode can't unlock them until it uses your reMarkable OS's bootloader. Run the installer again on your computer and answer yes to the bootloader question. This runs after you unlock with your reMarkable passcode."

After a reMarkable update, full mode starts through the previous reMarkable release's bootloader, and the reMarkable's key store (part of that bootloader) can refuse the right passcode there. The installer's bootloader question fixes that. After the documented wipe and a new install, nothing of full mode's old bootloader was saved, so `bootloader restore` has nothing to put back (it says so and changes nothing; full mode's boot partition holds the reMarkable OS's own bootloader then). A `bootloader restore` also turns the automatic copying off, so the next install says "you chose no before" and asks nothing; `bootloader setting ask` on the reMarkable side brings the question back. By hand, on the reMarkable side over SSH: `sh /home/root/omarkable/payload/full/install-full.sh bootloader align`, read the plan, then the same command with the `--execute --plan-id ... --confirm "ALIGN boot0"` it prints. It saves full mode's boot partition first, and every later switch keeps the two the same; `bootloader restore` puts the saved one back when it is, byte for byte, reMarkable's bootloader of a release omarkable lists (3.26 to 3.30). If a switch stops because a reMarkable update changed full mode's boot partition while it ran, run `bootloader align` the same way before the next switch ([bootloader-align.md](../bootloader-align.md)).

The steps and times above are those of the on-tablet method (`--method tablet`). Since 2026-12-28 the installer first asks `Choose 1 or 2 [1]:` with both methods and their estimated times; Enter takes the base image (1), which needs no light mode (no `Install light mode now?` question), copies the image to the tablet (about 3 minutes) and adds the tablet's own pieces (about 6), then asks `Keep an exact copy of root_b first? [y/N]` (Enter: no, the uninstaller rebuilds root_b from the reMarkable slot) and FULL as above. Timed on the test tablet after a full uninstall on 2026-12-28: 15 minutes from the base image (16 with its download), 29 minutes on the tablet, from the first `ok:` to that line.

The installer's output does not show your Wi-Fi network's name or the tablet's address on it (step `[4/14]` says `Wi-Fi: connected (name and address hidden; --verbose shows them)`), so you can share it. With `--verbose` they are shown: remove them before you share that output.

## Step 5: the first start

The tablet shows the first-run questions on its screen. Tap with a finger or the pen; the Type Folio works too. Back goes one screen back, and everything can be changed later in Settings.

1. **Welcome.** Tap Get started.

   ![The welcome screen](../img/install/01-welcome.png)

2. **Choose a PIN.** Tap six digits. The PIN locks the desktop when the tablet wakes or starts. Use a passphrase instead, or No PIN for now, with the links at the bottom left.

   ![Choose a PIN](../img/install/02-choose-pin.png)

3. **Enter the PIN again.** The same six digits.

   ![Enter the PIN again](../img/install/03-pin-again.png)

4. **Keyboard shortcuts.** PC style (Ctrl+C, Ctrl+V) or Mac style (Left Alt = Cmd key). It is preselected from your reMarkable's keyboard setting; tap the one you want.

   ![Keyboard shortcuts](../img/install/04-shortcuts.png)

5. **Super key**, the key you hold for desktop shortcuts (Super+Return opens a terminal). The reMarkable key is recommended.

   ![Super key](../img/install/05-super-key.png)

6. **Keyboard layout**, the letters printed on your keyboard, preselected from your reMarkable. Tap another one if needed, then Next.

   ![Keyboard layout](../img/install/06-layout.png)

7. **Writing hand.** Right-handed or Left-handed: number pads and menus sit on the side of your writing hand.

   ![Writing hand](../img/install/07-hand.png)

8. **Time zone**, preselected from the reMarkable. Tap your zone, or Search for any city, then Next.

   ![Time zone](../img/install/08-time-zone.png)

9. **All set.** A summary of your answers. Show me around opens a short tour; Done goes straight to the desktop.

   ![All set](../img/install/09-all-set.png)

## Step 6: the desktop

![The desktop after the first start](../img/install/10-desktop.png)

The bar at the top: the Omarchy menu, the app grid, the on-screen keyboard and workspaces 1 to 5 on the left; weather, the clock and the status items on the right (LocalSend, color, Bluetooth, sound, Wi-Fi, front light, battery, refresh level). The gear on the far right, right after the refresh level, opens Themes, the wallpaper, Wake on LAN, Power and System Settings. Next: [Getting started](getting-started.md).

After a restart or a wake the PIN screen comes first:

![The PIN lock](../img/install/11-lock.png)

What you have now:

- omarkable starts by itself at every start of the tablet (about 25 seconds to the desktop).
- The reMarkable OS is still on the other slot. To go there: Go to reMarkable in the power menu (Omarchy menu > System) or in Settings; the tablet restarts into it. To come back from the reMarkable OS: hold Ctrl + Alt + the reMarkable key on the Type Folio, twice within 5 seconds.
- Wi-Fi is the network the reMarkable OS used. Interface size Medium, auto-sleep after 30 minutes, color in the bar and the wallpaper: change them in Settings > Display & power.

## If something goes wrong

Nothing in the steps above can leave the tablet without a working system: the reMarkable OS stays on its own slot the whole time. Read the message the installer printed: it says what to do, and the exit code at the end points to a row of the table in [Installing omarkable](../install.md#exit-codes).

| You see | Do this |
| --- | --- |
| `waiting up to 180 seconds for the tablet` and then exit code 4 | Check the cable (one that carries data), wake the tablet, check that Developer Mode is on. With a reMarkable passcode, unlock the reMarkable on its own lock screen first, so your computer can reach it over the cable. |
| The password is refused three times (exit code 5) | Read it again in the tablet's settings (step 2); it changes when Developer Mode is turned on again. |
| `the tablet's SSH identity is not the one this computer pinned` (exit code 5) | After a reset or an OS update: `ssh-keygen -R 10.11.99.1 -f ~/.ssh/omarkable_known_hosts`, then run the installer again. |
| `Your tablet runs reMarkable OS ... omarkable was tested only on ...` | Your release is outside the installer's tested list (3.29.1.0 and 3.30.0.121). Press Enter at `Continue? [Y/n]` to go on: a failure stops the installer with the reason. Exit code 7 means you answered n, or the release's display engine lacks something omarkable needs: wait for an omarkable update then. |
| The Wi-Fi check fails (exit code 16) | Join Wi-Fi on the tablet, press Enter to check again. |
| `the light-mode installer on the tablet reported a failure` (exit code 12) | Read the lines above it; the full log is on the tablet in `/home/root/omarkable/state/logs/install.log`. Fix what it names (usually the tablet's internet) and run the installer again: what is done is skipped. |
| The cable came out, the computer slept, or you pressed Ctrl-C | Run the same command again. Every step checks what is already done. |
| `warning: the launcher was not installed` | Full mode works; only the Type Folio chord back from the reMarkable OS is missing. From the reMarkable OS: `ssh -i ~/.ssh/omarkable_ed25519 root@10.11.99.1 sh /home/root/omarkable/payload/full/install-full.sh launcher install --persist`, then the same with `--execute --plan-id ID --confirm "STARTUP root_a"` ([The stock launcher](../stock-launcher.md)). |
| Full mode's first screen says "Files are safe. Rerun the installer" | Full mode starts through an older bootloader than the reMarkable OS, so it can't open your files once a passcode was set. Tap Skip, then run `./install-omarchy-full.sh` again and answer yes (Enter) to the bootloader question. If it says the reMarkable OS's bootloader is not one omarkable lists, `git pull` first. |
| `the bootloader copy did not finish` (exit code 12) | The tablet still starts the reMarkable OS and omarkable stays installed. On the reMarkable side: `sh /home/root/omarkable/payload/full/install-full.sh bootloader status`, then run the installer again ([bootloader-align.md](../bootloader-align.md), section 6). |
| `BLOCKED: /dev/mmcblk0bootN holds no known imx-boot` | Full mode's boot partition holds a bootloader omarkable does not list (a reMarkable release older than 3.26.0.68 or newer than this omarkable), or one a stopped reMarkable update left half written. Nothing was written. Run `./install-omarchy-full.sh` again and answer yes (Enter) to the bootloader question (`git pull` first if it says the reMarkable OS's bootloader is not listed). |
| Exit code 17, `full mode did not start` | The tablet went back to the reMarkable OS by itself. Nothing is lost: [Recovery](../recovery.md), section 3. |
| The screen stays dark after the restart | Wait 10 minutes: a start that does not finish falls back to the reMarkable OS by itself ([Recovery](../recovery.md), section 4). |

## Removing omarkable

From the omarkable folder on your computer, with the tablet on the cable:

```
./uninstall-omarchy.sh --all --dry-run   # shows what it would do
./uninstall-omarchy.sh --all
```

It asks you to type `reMarkable` (if full mode runs, to restart into the reMarkable OS), `RESTORE root_b` (with the copy of root_b the install offered to keep: puts back the reMarkable release the slot held before, checked by sha256; without that copy, the default: copies the reMarkable release the tablet runs now onto root_b, so both slots hold the same release; a copy that holds an earlier omarkable, which a reinstall keeps, is never written back, and the plan says so; `--from running` asks for the running release's copy in any case), then whether to delete full mode's files on the data partition (`REMOVE DATA`, or Enter to keep them), then `REMOVE` for light mode. On the test tablet it took under 5 minutes; the reMarkable OS then ran on both slots with its automatic-update setting as before, and every notebook was untouched. Developer Mode stays on. Details: [Recovery](../recovery.md), section 2.
