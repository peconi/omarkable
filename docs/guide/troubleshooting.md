# Troubleshooting

Common problems and their fixes. If the tablet itself will not start, or you want omarkable gone, go to [Recovery](../recovery.md).

The commands that start with `ssh` run on your computer, with the tablet on the USB-C cable. They use the key and the known-hosts file the installer set up.

## The installer or the uninstaller stops

Every stop prints a message and an exit code. The common ones:

| Code | What happened | What to do |
| --- | --- | --- |
| 4 | The tablet does not answer on the cable | Use a cable that carries data, wake the tablet, and check Developer Mode is on. With a reMarkable passcode, unlock the reMarkable on its own lock screen first, so your computer can reach it over the cable. Then rerun. |
| 5 | The password was wrong three times, or the tablet's identity changed | The password is under Settings > General > Help > About > Copyrights and licenses. After a factory reset or a reMarkable update, run `ssh-keygen -R 10.11.99.1 -f ~/.ssh/omarkable_known_hosts` and rerun. |
| 6 | Not a reMarkable Paper Pro | Only the Paper Pro is supported. |
| 7 | reMarkable OS release refused: its display engine lacks what omarkable needs, or you answered n to `Continue? [Y/n]` on a release outside the tested list | If you answered n, rerun and press Enter at `Continue? [Y/n]`. Otherwise the message names what is missing; see [Installing omarkable](../install.md), "A reMarkable OS omarkable does not support yet". |
| 8 | Not enough free space on the tablet | Free the amount the message names. |
| 9 | Battery below 30% and not charging | Charge the tablet, or plug it in. |
| 10 | The download failed | Check your computer's internet and rerun. The download resumes. |
| 11 | Copying to the tablet failed | Check the cable and rerun. The old files on the tablet are kept. |
| 12 | The installer on the tablet failed | Read the message above the error. Nothing is left half-enabled. Rerun with `--verbose` and report the output. |
| 13 | You said no, or did not type the word it asked for | Nothing changed. Rerun and answer when you are sure. |
| 15 | The uninstaller could not remove everything | Rerun it; it skips what is already gone. See [Recovery](../recovery.md), section 7. |
| 16 | The tablet has no internet | Join Wi-Fi on the tablet (Settings > Wi-Fi in the reMarkable OS) and rerun. |
| 17 | Full mode did not start, and the tablet went back to the reMarkable OS | Nothing is lost. See [Recovery](../recovery.md), sections 3 and 4. |
| 18 | The command needs the other system: light mode, or `--light`, while the tablet runs full mode | Choose Go to reMarkable in the power menu first, or use `--full` or `--all`. |

Running the installer or the uninstaller again is always safe. The full list of codes is in [Installing omarkable](../install.md).

## The desktop does not appear (light mode)

1. Check the state from your computer:

   ```
   ssh -i ~/.ssh/omarkable_ed25519 -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1 /home/root/omarkable/bin/omarkable status
   ```

2. Read the logs. They are in `/home/root/omarkable/state/logs/` on the tablet: `session.log`, `sway.log` and `panel.log`.

   ```
   ssh -i ~/.ssh/omarkable_ed25519 -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1 tail -n 30 /home/root/omarkable/state/logs/session.log
   ```

3. Give the reMarkable OS back:

   ```
   ssh -i ~/.ssh/omarkable_ed25519 -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1 /home/root/omarkable/bin/omarkable stop
   ```

   Expected: the reMarkable screen returns within a few seconds. A restart of the tablet does the same.

If the desktop crashes, the reMarkable OS comes back by itself.

## The tablet restarted by itself after many starts and stops

The reMarkable OS restarts the tablet when its app is started five times within 10 minutes. omarkable resets that counter each time, but do not stop and start the desktop over and over in a short time. Nothing is lost when it happens.

## The screen shows ghosts or gray bands

1. Press Super+Ctrl+R, or open Settings > Display & power > Full refresh now.
2. Expected: the screen flashes once and comes back clean.

If it keeps happening, choose the crisp refresh level (Settings > Display & power > Refresh, or tap the speedometer in the bar): it cleans up sooner, at the cost of more flashes.

## The screen turned the wrong way, or does not turn

- With the Type Folio attached the screen stays in landscape only when Settings > Display & power > Folio keyboard is Keeps landscape; Rotates too (the default) lets it turn.
- Settings > Display & power > Rotation: Locked keeps the screen as it is; tap Auto to follow the tablet again.
- Lying flat on a table, the tablet cannot tell which way is up and keeps its orientation.

## Keys do the wrong thing

- Check the shortcut style in Settings > Shortcuts. In Mac style, Super is Cmd: Left Alt = Cmd key; in PC style it is the key set in Settings > Super key.
- Press Super+K to see every binding.
- The full list: [Keyboard shortcuts](keyboard.md).

## Taps land in the wrong place or do nothing

- Touches are ignored only while the pen is near the screen (palm rejection). A hand on the glass with the pen lifted away still counts as touches.
- No touch works at all, only the pen: palm rejection is On (a lone tap of the reMarkable key switches it). Tap the reMarkable key again, or set Settings > General > Palm rejection to Auto.
- Touch and pen are mapped for the landscape layout with the Type Folio. Testing by hand is in progress; report what you see.

## I forgot my PIN

Tap **Forgot PIN?** at the bottom of the lock screen (or press Tab): it shows the exact command for your tablet. You need the computer you installed from, because the key that gets you in as root lives there: `~/.ssh/omarkable_ed25519` (the installer names it at the end of every install; `--key FILE` installs use that file instead).

1. Connect the tablet to that computer with the USB-C cable.
2. Run, in full mode:

   ```
   ssh -i ~/.ssh/omarkable_ed25519 root@10.11.99.1 omarkable pin reset
   ```

   In light mode the command lives under root's home: `ssh -i ~/.ssh/omarkable_ed25519 root@10.11.99.1 omarkable/bin/omarkable pin reset`.
   Expected: `The PIN is reset. The lock screen on the tablet now asks for a new PIN; setting it unlocks.`
3. On the tablet the lock screen changes to **Set a new PIN** within a few seconds, without restarting anything. Enter the new PIN twice: that unlocks the tablet.

If you said yes to `ssh omarkable` during the install (or installed with `--ssh-alias`), the command is shorter and the lock screen shows it: `ssh omarkable omarkable pin reset` (light mode: `ssh omarkable omarkable/bin/omarkable pin reset`).

### "REMOTE HOST IDENTIFICATION HAS CHANGED"

The `ssh -i ... root@10.11.99.1` command can stop with `WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!` and `Host key verification failed.` when you used SSH on the reMarkable OS before: your `~/.ssh/known_hosts` remembers the reMarkable OS's identity for `10.11.99.1`, and full mode answers at the same address with its own identity (so does the reMarkable OS after a factory reset or turning Developer Mode on again). Nobody is attacking you; the tablet just has two systems behind one address. Fix it one of these ways:

1. Use the alias the installer offers, which checks the identity the installer pinned in `~/.ssh/omarkable_known_hosts` and never looks at `~/.ssh/known_hosts`. With the tablet running the mode you use, on the computer you installed from: `./install-omarchy.sh --add-key --ssh-alias` (it adds the alias for that mode and tells the tablet; nothing is reinstalled; answer the key questions with Enter to skip them). Then `ssh omarkable omarkable pin reset`. A new install asks `Add it to ~/.ssh/config ...? [Y/n]`; Enter adds it.
2. Or name the pinned identity on the command line, without changing any file: `ssh -i ~/.ssh/omarkable_ed25519 -o HostKeyAlias=omarkable-full -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1 omarkable pin reset` (full mode; light mode runs on the reMarkable side, so leave out `-o HostKeyAlias=omarkable-full`).

Do not delete the line with `ssh-keygen -R 10.11.99.1` in `~/.ssh/known_hosts` to get past it: the next mode switch brings the message back, and you would accept an identity you never checked.

The Forgot PIN? lines list every address the tablet has right now (the cable's `10.11.99.1`, Wi-Fi, `omarkable.local`); use any of them in the command (on Wi-Fi: full mode, once the tablet's identity is pinned).

Changed your mind before setting a new one: `omarkable pin restore` brings the old PIN back. `omarkable pin status` says which state the tablet is in.

Full mode refuses root passwords: only the keys in root's `authorized_keys` get in. If your installer key is gone, a key you added with `./install-omarchy.sh --add-key` works the same way (`--add-key FILE` offers to make the Forgot PIN? lines name it); with no key left, light mode still gives the reMarkable OS back on a restart, and full mode can be left from the reMarkable side ([recovery.md](../recovery.md)).

In light mode a restart also gets you back to the reMarkable OS, with nothing lost.

## Wi-Fi is off or will not connect

- Light mode: open Settings > Network, tap On, pick your network and type the password with the on-screen keyboard. The reMarkable OS manages Wi-Fi underneath, so networks you saved there work in omarkable too.
- Full mode: the networks saved in the reMarkable OS are copied over when full mode is installed. Adding a new network from Settings in full mode is not tested yet.

## LocalSend does not see the tablet

See [LocalSend](localsend.md), "If the tablet does not show up". Sending by IP address always works when the network does.

## The tablet never goes to sleep

- Light mode: that is expected. omarkable keeps the tablet awake while it runs, and the reMarkable OS owns sleep. Go back to reMarkable (Settings > reMarkable) and it sleeps as usual.
- Full mode: check Settings > Display & power > Auto-sleep (5, 15, 30, 45 or 60 minutes, or Never; 30 by default). The tablet also does not sleep while a program holds a wake lock, for example while someone works on it over the USB cable. Sleeping takes about 30 seconds after the sleep picture appears, because the screen's power supply has to switch off first. See [Display and power](display-and-power.md).

## Settings has no Auto-sleep or Graphics acceleration row

That is light mode: the reMarkable OS owns sleep, and reMarkable's kernel has no driver for the graphics chip, so Settings leaves both rows out and shows a Sleep note instead. In full mode the Graphics acceleration row is grayed out unless the tablet runs omarkable's own kernel. See [Display and power](display-and-power.md).

## The USB drive does not show up on the computer

- The drive modes need full mode on omarkable's own kernel (the default for new installs). On reMarkable's kernel Settings > USB shows only Network, grayed out, with the reason. See [USB modes](usb.md).
- On a Mac, the first time, click Allow when it asks about the new accessory (System Settings > Privacy & Security > Allow accessories to connect).
- After 120 seconds without a tap on Keep, the tablet goes back to Network by itself. Switch again and tap Keep.

## reMarkable sync says "nothing was overwritten"

The notebook changed in the cloud while omarkable was writing to it, so omarkable stopped and kept both versions. Write your page again on top of the newer version: [reMarkable sync](remarkable-sync.md), section 4.

## A VPN will not connect

Tailscale is the VPN that runs on the tablet: see [Tailscale](tailscale.md), sections 1 and 4. Turning it on shows a QR code to sign in with your phone; if no window appears, run `tailscale up` in a terminal and open the link it prints. Other VPNs have not been tried.

## Full mode

**SSH says "REMOTE HOST IDENTIFICATION HAS CHANGED".** Full mode has its own SSH key, separate from the reMarkable OS's, at the same address. The installer keeps both in `~/.ssh/omarkable_known_hosts`, full mode's under the name `omarkable-full`, so log in to full mode with:

```
ssh -i ~/.ssh/omarkable_ed25519 -o HostKeyAlias=omarkable-full -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1
```

Do not delete the reMarkable OS's entry to get past the message. More: [Recovery](../recovery.md), section 6.

**Logging in as the desktop's user.** In full mode you can also log in over SSH as `omk`, the user the desktop runs as (add your public key to `/home/omk/.ssh/authorized_keys` first). It is safe: logging in and out leaves the running desktop as it is ([Full mode](../full-mode.md), section 4b).

**omarkable is gone after a reMarkable update.** A reMarkable OS update installs into the spare slot, which is omarkable's. Your notebooks are safe. Reinstall full mode, and keep reMarkable's automatic updates off: [Full mode](../full-mode.md), section 6, and [Recovery](../recovery.md), section 8.

**You typed your PIN on the Type Folio right after a restart (1.0.1030 or earlier).** On those versions, keys typed in the moments after a restart could reach a hidden text login behind the screen, which wrote them to the system log as failed login names. 1.0.1205 and later take no keyboard input on text consoles in full mode. After updating, clear those logs in a terminal:

```
sudo journalctl --rotate && sudo journalctl --vacuum-time=1s
sudo truncate -s 0 /var/log/btmp
```

Changing your PIN afterwards (Settings > General) does no harm. How it was fixed: [Full mode](../full-mode.md).

**The computer cannot reach the tablet on reMarkable OS 3.30.** With a passcode, unlock the reMarkable on its own lock screen first, so your computer can reach it over the cable. Then run the command again.

**Full mode says "Files are safe. Rerun the installer".** Once a reMarkable passcode has been set, full mode can't open your files while it starts through an older bootloader than the reMarkable OS (after the update to 3.30, for example), even if you turned the passcode off again. Your files are safe and untouched and still open in reMarkable OS. Tap Skip to use full mode with a temporary home folder (what you save there is gone at the next start). To fix it, run `./install-omarchy-full.sh` again and answer yes (Enter) to `Use the same bootloader as your reMarkable OS for full mode?`; if the installer says the reMarkable OS's bootloader is not one omarkable lists, `git pull` first. By hand, on the reMarkable side: `sh /home/root/omarkable/payload/full/install-full.sh bootloader align` ([bootloader-align.md](../bootloader-align.md)). Do not type your reMarkable passcode into full mode on 3.30 with an older omarkable release: the right one is refused and each try counts on the reMarkable.

**Charging while asleep or Bluetooth sleep on reMarkable OS 3.30.** 3.30 runs reMarkable's own 6.18 kernel, so omarkable's fixes for charging while asleep and Bluetooth sleep wait until reMarkable publishes its kernel source. Using the tablet as a USB drive and Graphics acceleration also require omarkable's kernel.

**Full mode does not start.** A failed first start falls back to the reMarkable OS by itself. After a good start, three failed starts in a row do the same. A start that does not reach a working screen and SSH within 10 minutes restarts and counts as failed. What to do next: [Recovery](../recovery.md), sections 3 and 4.

## Report a problem

Open an issue on the project's GitHub page: https://github.com/peconi/omarkable/issues. Include:

- your reMarkable OS version and the mode (light or full);
- what you did, what you expected and what happened instead;
- the command you ran and its output, with `--verbose` for the installer;
- the logs: `/home/root/omarkable/state/logs/` in light mode, `/var/log/omarkable/` and `journalctl -b` in full mode ([Recovery](../recovery.md), section 10, lists every log and the command to read it).

Before you post, remove Wi-Fi names, IP addresses other than 10.11.99.1, and anything else personal. The installer's and uninstaller's normal output already hides the Wi-Fi name and your network's addresses; with `--verbose` they are shown, so check that output. Never attach `/home/root/.config/remarkable/xochitl.conf` (it holds your reMarkable account token), anything from `/var/lib/iwd` (Wi-Fi passwords) or `~/.config/omarkable/rmsync/` (the reMarkable sync token).
