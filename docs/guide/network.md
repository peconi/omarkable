# Network

How to turn Wi-Fi on and off, join a network, and wake a sleeping tablet from another computer. Everything here is in **Settings > Network** (the gear at the top right of the bar, then the Network tab). Omarchy menu > Update > Hardware > Wi-Fi opens Settings on this tab directly.

In full mode a tap on the Wi-Fi glyph in the bar opens the Wi-Fi panel, in the style of Omarchy's own: the network you are on with its signal and address, Wi-Fi on or off, the networks in range (known ones first), and a tap to join one (a password row opens for a new secured network; the on-screen keyboard comes up when the Type Folio is off). It drives full mode's Wi-Fi service, iwd, the same way Settings > Network does. In light mode the glyph opens Settings > Network, because the reMarkable OS owns Wi-Fi there. Omarchy's own panel reads NetworkManager, which full mode leaves off because, on the tablet, NetworkManager forgot the saved network whenever iwd restarted under it (`OMK_BARPANELS_NM=1` with `apps/barpanels/install.sh` turns it on, at that risk). Status: the panel was tried in the session simulator against a stand-in for the tablet's Wi-Fi, not yet on a tablet.

Status: in progress. The Network tab was built and tested on a computer (layout and every tap path with stand-ins for the tablet's Wi-Fi); on a tablet it has not been tried yet. Wi-Fi itself (the list, joining a network, On and Off) worked on the tablet before it moved to this tab, as a page of its own.

What the cable offers a computer (Network, Drive, reMarkable files) is not here: it has its own tab, Settings > USB ([USB modes](usb.md)).

## Wi-Fi

The first row shows the network you are on, its signal and the tablet's address, with **On** and **Off** next to it. The one that is current is filled in.

- **Off** switches Wi-Fi off, which saves a little battery. The list below empties.
- **On** switches it back on and looks for networks.

Light mode uses the reMarkable OS's own Wi-Fi underneath, so networks you saved there work in omarkable too. Full mode runs its own Wi-Fi service; the networks saved in the reMarkable OS are copied over when full mode is installed.

### Join a network

The **Networks** row lists what the tablet can see, strongest first: a signal glyph, the name, a lock for a network with a password, and "connected" or "saved".

1. Tap a network. A network that is open, or saved before, connects at once.
2. For a new network with a password, a password field opens under the list. Type the password (tap **Keyboard** for the on-screen keyboard, **Show** to see what you typed), then tap **Connect** or press Return.
3. Expected: the line next to Scan says "Connected to <name>." and the first row shows the network and the tablet's address. A wrong password leaves the field open with the reason, so you can try again.
4. **Cancel** (or Escape) closes the password field and shows the list again.

The list is kept for 30 seconds, so going back and forth between tabs does not search again each time; **Scan** searches again now (about 4 seconds).

## Wi-Fi in the terminal (full mode)

impala, the Wi-Fi app in the terminal that Omarchy 3 shipped, works beside this page and the bar: Settings > Network > Wi-Fi TUI > **Open in terminal**, the Wi-Fi dropdown's **Open in terminal (impala)**, Omarchy menu > Setup > Wi-Fi, or Super+Ctrl+Shift+W. With Wi-Fi off its window says so: press `o` to turn it on and open impala, any other key to close. It uses the same Wi-Fi service, so a network joined in one shows in the others. Keys: `s` scans, Return connects, `?` lists the rest, Esc or `q` closes.

## Printers

Settings > Network > **Printers** shows how many printers the tablet sees on the network, and **Open** starts Print Settings. Full mode only. Printers that speak IPP Everywhere or AirPrint need no setup: they appear in every app's Print dialog. See [Printing](printing.md).

## Wake on LAN

Settings > Network > **Wake on LAN**: Off (default) or On. Wake the sleeping tablet from another computer over Wi-Fi. Uses a little more battery while asleep.

Full mode only. In light mode the row is shown grayed out with "Needs full mode": there the reMarkable OS puts the tablet to sleep, and omarkable cannot ask it to stay on the network.

- **Off**: while the tablet sleeps it leaves the Wi-Fi network. Nothing on the network can reach it; only the power button or the cover wakes it. This uses the least battery.
- **On**: the tablet stays on the Wi-Fi network while it sleeps, and a Wake on LAN magic packet from another computer, a router (UniFi and most others can send one) or `tools/wake-tablet.sh` below wakes it. Staying on the network costs battery while asleep: about 4 to 7 mW by the Wi-Fi chip's data sheet, which could cut standby from about 90 to about 60 days (an estimate, not measured yet). A program on your network that knocks on the tablet's ports wakes it too.
- While an agent holds the tablet awake for development (a stay-awake hold), it is on by itself, so a development tablet put to sleep with the power button can still be woken from a computer. The row then says "On for now".
- **A wake from the network is silent.** The front light stays off, no lock screen appears, and the screen still says **Sleeping**. The only change is two small icons in its top right corner: a square with a power symbol while the tablet is awake because of Wake on LAN, and left of it a computer with a person on it while someone is connected over SSH. There are no words, so to anyone else it looks asleep. If no SSH session starts within 30 seconds, or 30 seconds after the last SSH session ends, the icons go and it goes back to sleep. While an SSH session (or an agent's stay-awake hold) is open it stays awake. The power button, or opening the cover, during that time wakes it the normal way (the light back, the lock screen).
- **Put it to sleep over SSH** with `omarkable sleep` (root or the desktop user): the same sleep as the power button (the lock, Sleeping, the light off). During a network wake it goes back to sleep at once.
- **Wakes on**, under Wake on LAN, chooses what wakes it:
  - **Magic packet (recommended)**, the default: only a Wake on LAN magic packet wakes it (the standard packet: UDP to any port, 7 and 9 included, or EtherType 0x0842). No app, no incoming connection, no SSH attempt.
  - **Any network traffic**: any connection to it wakes it too: an SSH attempt, and also an app's server closing an idle connection, which can wake it every few minutes (on 2026-12-29 the Signal app gurk woke the owner's tablet every one to two and a half minutes this way). Use it only when you want SSH alone to wake it.
  - The choice needs omarkable's kernel v6.12.49-omk7 or later (patch 0009). Older kernels wake on any network traffic whatever the choice, and the row says so.
  - From a terminal: `omarkable-display wake-net-filter magic` or `any`.
  - For experts: a file in `/etc/omarkable/wake.d/` ending in `.conf` (owned by root, one filter name per line) adds filters the kernel knows to every sleep, beside the choice above. None ship; the kernel ignores names it does not know. The names and the plan for later filters (such as SSH alone): [hardware notes, section 7](../hardware.md#7-wi-fi-and-bluetooth).
- **Nothing else wakes it while it sleeps.** Besides Wake on LAN, only your hand does: the power button and opening the cover. Apps cannot wake it (no app alarm or timer reaches the clock that could), and neither do the accelerometer, a tap or the pen, a Bluetooth device or plugging in the charger (it charges asleep). [Display and power](display-and-power.md#sleep-and-auto-sleep-full-mode) lists every source.

To wake the tablet from a computer on the same network, use `tools/wake-tablet.sh` from the omarkable repository:

1. Once, while the tablet is awake and on Wi-Fi: `tools/wake-tablet.sh --setup <the tablet's ssh name> [--via <a computer on the tablet's network>]`. It saves the tablet's Wi-Fi address and IP to `~/.config/omarkable/wake.conf` (only readable by you; it is never part of the repository) and prints neither.
2. To wake it: `tools/wake-tablet.sh --wait 60` (add `--via HOST` to send from another computer over ssh). Expected: `the tablet answers on port 22 at ADDRESS (WHERE) after N s`. It looks for the tablet at the IP it saved, at the address the sending computer's neighbor (ARP) table holds for the tablet's Wi-Fi address, and at `omarkable.local` (`NAME=` in the config changes the name, `NAME=none` turns the lookup off), so a tablet the router gave another address is found, and the tool says so (reserve the address in the router to keep it). Then ssh to the address it printed.
3. A plain `ssh` never wakes a sleeping tablet: with Wakes on: Magic packet (the default) only the magic packet does, and SSH attempts are ignored. A network wake also lasts only 30 seconds without an SSH session, so a script that checks on a sleeping tablet runs `tools/wake-tablet.sh --wait 30` and connects right after it answers, inside that window.

Status: tried on the tablet in full mode on omarkable's kernel v6.12.49-omk4 (2026-12-26): a magic packet alone (`tools/wake-tablet.sh --magic-only`, sent from another computer) woke the sleeping tablet 3 times out of 3, within about a second of the packet, and SSH answered 5.6 s after it each time; the same packet for another Wi-Fi address did not wake it. A network connection alone (`--tcp-only`) woke it too, SSH 5.8 s later. On v6.12.49-omk3, which lacks the Wi-Fi fix, the magic packet did not wake it ([hardware notes, section 7](../hardware.md#7-wi-fi-and-bluetooth)). Plain `tools/wake-tablet.sh` sends both.

Trying it on a tablet (full mode, on Wi-Fi, with a computer on the same network):

1. Settings > Network > Wake on LAN > On (or `omarkable-display wake-net on`), then `sudo omarkable-settings-root wakenet status`: the interface (`wlan0`), the phy (`mwiphy0`) and the SDIO host (`30b50000.mmc`) are named.
2. Put the tablet to sleep with a fallback alarm, detached so the dropping connection does not matter: `setsid -f omarkable-display sleep 600` (the alarm wakes it after 10 minutes if nothing else does). Wait 45 s.
3. From the computer: `tools/wake-tablet.sh --magic-only --wait 120`. Expected: an answer within a few seconds, well before the alarm. With Wakes on set to Magic packet, `--tcp-only` must not wake it; with Any network traffic it does.
4. On the tablet: `tail -n 5 /var/lib/omarkable/state/logs/user/display.log` shows `wake-net armed (setting)`, `sleep: rc 0` and `wake-net disarmed` with `"woke_by_wifi": true`; `iw phy mwiphy0 wowlan show` says `WoWLAN is disabled.` again.
5. Repeat steps 2 to 4 with `--magic-only`.
6. Settings > Network > Wake on LAN > Off (or `omarkable-display wake-net off`), sleep again with `setsid -f omarkable-display sleep 120`: the TCP nudge must not wake it, the alarm does after 2 minutes.
