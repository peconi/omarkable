# Getting started

This guide takes you from a fresh install to working on the tablet. It assumes omarkable is installed; if not, start with [Installing omarkable](../install.md).

## 1. Start the desktop

Light mode starts on top of the reMarkable OS, with one command from your computer:

1. Connect the tablet with the USB-C cable and wake it.
2. Run:

   ```
   ssh -i ~/.ssh/omarkable_ed25519 -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1 /home/root/omarkable/bin/omarkable start
   ```

3. Expected: the reMarkable screen goes away. About 4 seconds later you see the omarkable wallpaper and the bar.

A way to start light mode from the reMarkable screen itself is in progress.

Full mode needs no command: the tablet starts straight into omarkable.

## 2. Answer the first-run questions

The first start shows the logo and asks a few things, the way reMarkable's own first start does. Tap the big boxes with a finger or the pen, or type on the Type Folio. Where your reMarkable settings already answer a question (its keyboard is set to Mac, its keyboard language to English (US)), that answer is preselected and the screen says so. Each setup screen before **All set** has **‹ Back** on the left and **Next ›** on the right. Tap **Next ›** to continue with the choice shown.

![The first-run welcome screen](../img/firstrun/01-welcome.png)

1. **PIN.** Type 6 digits, then the same 6 again. If the second entry does not match, you start over. Prefer a passphrase? Switch to it on the same screen and type it on the Type Folio (8 to 128 characters). Or tap **No PIN for now**: then there is no lock screen until you set a PIN in Settings > General > PIN > Set PIN.
2. **Shortcut style.** Pick Mac or PC:
   - Mac style: Left Alt = Cmd key (the Type Folio has no Cmd key; Left Alt sits where Cmd sits on a Mac), so Left Alt does Cmd+W, Cmd+Q, Cmd+C, Cmd+V and Cmd+Space as on a Mac.
   - PC style: Ctrl+C and Ctrl+V work as usual, and the next screen asks which key is the desktop key (Super): the reMarkable key, Left Alt or Caps Lock.
3. **Keyboard layout.** The letters printed on your keyboard: English (US), English (UK), German, French, Spanish, Italian, Swedish, Norwegian, Finnish or Danish.
4. **Writing hand.** Right or left. This moves the PIN pad, the app grid's close button and the Xournal++ toolbar to your side.
5. **Time zone.** Your current zone comes first, then a few common ones. Not there? Tap **Search** and type a city (or tap the letters on screen), then tap the result.

Expected: an All set screen with your answers. Tap **Show me around ›** for a five-screen tour of the shortcuts (the Super key and the bar, the app grid, workspaces 1 to 5, lock and power, Super+K for help). The desktop opens after the tour. Tap **Done** to go straight to the desktop. You can change every answer later in Settings and see the tour again in Settings > General > Help > Tour. The [Keyboard shortcuts](keyboard.md) guide explains the two styles in detail.

## 3. Unlock

Once you have a PIN, every later start shows the lock screen. Type your PIN on the pad or on the keyboard. Without a PIN the desktop comes straight up.

- 4 wrong tries are free. After that you wait 30 seconds, and the wait doubles with each wrong try, up to 15 minutes.
- The power button puts the tablet to sleep in full mode, and the lock screen comes after the wake (when a PIN is set). Beside the reMarkable OS (light mode) it locks the screen.
- Forgot your PIN? In light mode, restart the tablet: you are back in the reMarkable OS and nothing is lost. To set a new PIN, see [Troubleshooting](troubleshooting.md).

The lock keeps people out of your desktop. It is not encryption: anyone with root access over USB can get past it.

## 4. The bar

The bar floats at the top of the white page. Like Omarchy's own bar, a tap on an item opens a small panel under it (a dropdown); tap the item again, tap anywhere outside the panel or press Escape to close it, and Tab moves to the next item's panel. Left to right:

| Item | What it shows | Tap it to |
| --- | --- | --- |
| omarkable mark | | open the Omarchy menu |
| Grid icon | | open the app grid |
| Keyboard glyph | | show or hide the on-screen keyboard |
| 1 to 5 | workspaces; the bold number with a dot is the one you are on | switch workspace |
| Clock | the time, in the middle | see the month's calendar |
| Weather | the weather icon | see the forecast |
| Send glyph | LocalSend: ready, a request waiting (`?`), or dimmed while receiving is off | answer a request (Accept, Decline), turn receiving on or off, open LocalSend |
| Speedometer | the refresh level (slow, medium or full needle) | pick Calm, Balanced or Crisp, or a full refresh now |
| Palette | color, in the bar's black or white like the other icons | tick what is in color: Status bar, Wallpaper, Apps |
| Bluetooth | full mode only: whether Bluetooth is on and what is connected ([Bluetooth](bluetooth.md)) | switch it on or off, search, connect, disconnect and forget devices |
| Wi-Fi | signal strength | full mode: the Wi-Fi panel (the network you are on, Wi-Fi on or off, the networks in range, joining one with its password); light mode: open Settings > Network |
| Front light | a sun: solid when the light is off, half filled while it is on below full, hollow at full; its level in percent only with Show % in status bar on (off by default) | set it with a slider or one of four steps; Show % in status bar |
| Battery | the charge as a fill in tenths, with a lightning bolt beside it while a charger is in; the percent too while Show % in status bar is on (on by default), and always under 5 % | full mode: charge, time left, the battery history, the power profile (Power-saver, Balanced, Performance, as Omarchy names them) and Show % in status bar; light mode: open Settings |
| Pen | the Marker's charge, only while a pen is connected or charging in its holder | see its charge and where it charges |
| Gear | | open Settings |

The battery, clock and weather panels are Omarchy's own, unchanged; the Wi-Fi, front light, refresh, color, LocalSend and pen panels are omarkable's, built the same way (the Wi-Fi panel is Omarchy's own network panel on full mode's Wi-Fi service, iwd). On the tablet in full mode the battery, calendar, weather, LocalSend, front light, refresh and color panels each opened with a finger tap and with a pen tap, and their choices took effect. The Wi-Fi panel was tried in the session simulator against a stand-in for the tablet's Wi-Fi. Light mode has no battery or Wi-Fi panel (the reMarkable OS owns both there), so those items open Settings. **Show % in status bar**, the last row of the front light and battery panels, puts the percent beside the icon or takes it away to leave the bar more room; the choice stays across restarts and updates (`omarkable-display bar-light-pct` and `bar-battery-pct` on, off or toggle do the same from a terminal).

The bar changes at most once a minute (the clock), so the e-ink screen stays calm. With Status bar ticked, an open panel is drawn in color too.

## 5. Open apps

1. Tap the grid icon in the bar, or press Super+Space.
2. Tap a tile. Expected: the app starts and the grid closes.
3. Or start typing to filter the tiles, then press Return to start the first match.
4. To close the grid without starting anything, press Escape, tap the X, or press Super+Space again.

![The app grid](../img/readme/app-grid.png)

The first tiles are Terminal, Omawrite, KOReader, Xournal++, Brave, Files, Mail, LocalSend and Settings; every other app follows by name. A long name takes two lines under its icon. Tools that are not apps (the ones Omarchy's own launcher hides too, such as uuctl) stay out of the grid. What each one is for: [Apps](apps.md).

## 6. Settings

Open Settings by tapping the gear in the bar and then System Settings, with Super+Ctrl+Escape, or from Omarchy menu > Setup > Tablet Settings. Settings opens under the status bar, so the clock, battery and front light stay on screen and work while it is open. The page appears at once; a row whose state comes from a helper (the style, Graphics acceleration, the USB mode and the reMarkable library) says Reading... for a moment the first time and fills in by itself.

Settings has six tabs, General, Display & power, Network, Bluetooth, USB and Update, and opens on **General** (its rows are in the table below). **Display & power**: refresh level and Full refresh now, color, rotation, the folio keyboard rule, interface size (Compact, Medium or Large; Medium by default) and menu text, the status bar (Transparent or Solid), power profile, auto-sleep, front light, and in full mode Graphics acceleration ([Display and power](display-and-power.md)). In light mode the reMarkable OS owns sleep, so a short Sleep note takes the place of auto-sleep, and there is no Graphics acceleration row. **Network** has Wi-Fi (status, On and Off, the list of networks, passwords with the on-screen keyboard; light mode uses the reMarkable's own Wi-Fi, full mode its own) and under it Wake on LAN, which lets another computer wake the sleeping tablet over Wi-Fi (full mode, off by default; grayed out in light mode) ([Network](network.md)), and Printers: how many printers the tablet sees on your network, and Open for Print Settings (full mode, [Printing](printing.md)). **USB** chooses what a computer on the cable sees: Network, Drive (the tablet appears on the computer as a USB drive, so you can copy files onto it) or reMarkable files, the drive's size, and Keep; the network link comes back by itself after 120 seconds unless you tap Keep (full mode; light mode shows why it is not available there; [USB modes](usb.md)). **General** holds the rest:

| Row | What it does |
| --- | --- |
| Style | The look: Omarchy lettering (the default) or Paper Wink. The wallpaper changes at once, the bar after you close Settings. |
| Shortcuts | Mac or PC style. |
| Super key | PC style only: the reMarkable key, Left Alt or Caps Lock. |
| Hand | Right or left. |
| Tools | On-screen keyboard, screenshot, restart the bar. |
| Help | Key bindings (the Super+K screen) and Tour (the first-run tour again). |
| Time zone | The current zone; Change opens the time zone list with Search. |
| PIN | If no PIN is set, choose Set PIN. Otherwise, choose Change PIN or Remove PIN. Both ask for your current PIN first. All three open only the PIN screens. |
| Power | Lock, Reboot, Power off. |
| reMarkable | Go to reMarkable. |

Power actions need a second tap within 4 seconds, so a stray tap does nothing.

**Update** has two sections ([Updates](updates.md)). **omarkable**: the installed version and channel, the last check, Check for updates, Update now (opens the omarkable update menu: update, changelog, channel), Roll back when there is a version to go back to, and the Daily check (on by default; it only puts a notice on the bar, and offline it stays quiet). **Omarchy**: the installed Omarchy version and channel, the last system update, the last check, Check (Omarchy's own check, plus how many packages wait) and Update Omarchy (Omarchy's own update in a terminal, the same as Omarchy menu > Update > Omarchy). A system update can take a while on the tablet. `omarkable-grid settings update` opens this tab.

## 7. Windows and workspaces

- Super+Return opens a terminal. Open a second one and the two sit side by side, with no title bars.
- Super+W closes the window you are in.
- Super+1 to Super+5 switch workspaces. Super+Shift+1 to 5 take the current window along.
- Super+K shows the key bindings, grouped, in large type; Super+K again or Esc closes it.

The full list: [Keyboard shortcuts](keyboard.md).

## 8. Go back to reMarkable

Your notebooks stay on the tablet the whole time. omarkable never opens them.

In light mode, use any of these:

- Settings > reMarkable > Go to reMarkable, then tap again to confirm. Expected: the desktop ends and the reMarkable OS comes back within seconds, without a restart.
- Omarchy menu > System > Go to reMarkable > Yes, go.
- Super+Shift+Ctrl+Escape.
- Hold Ctrl + Alt and press the reMarkable key, twice within 5 seconds (in progress: tested in full mode).
- From your computer: the start command from step 1 with `stop` instead of `start`.
- Restart the tablet.

To come back to omarkable, run the start command from step 1 again.

In full mode:

- Settings > reMarkable, or Omarchy menu > System > Go to reMarkable. A warning comes first: a reMarkable OS update would erase omarkable's slot, so keep reMarkable's automatic updates off ([Full mode](../full-mode.md), section 6). Then the tablet restarts into the reMarkable OS, about a minute later.
- On the Type Folio: hold Ctrl + Alt and press the reMarkable key, twice within 5 seconds (next section).
- Coming back to omarkable: hold Ctrl + Alt + the reMarkable key twice on the Type Folio (next section). Without the Type Folio it takes one command from your computer while the reMarkable OS runs (wait 2 minutes after it started). Log in with `ssh -i ~/.ssh/omarkable_ed25519 -o UserKnownHostsFile=~/.ssh/omarkable_known_hosts root@10.11.99.1`, then run:

   ```
   sh /home/root/omarkable/payload/full/install-full.sh switch
   ```

   Expected: the plan, with a line `PLAN_ID=...`. Run the same command again with `--execute --plan-id` and that id, plus `--confirm "BOOT root_b"`. If you kept reMarkable's automatic updates on, add `--auto-update keep` to both commands. Expected: the tablet restarts into omarkable within about a minute.

### Between omarkable and the reMarkable OS with the Type Folio (full mode)

One chord works both ways: hold **Ctrl + Alt + the reMarkable key** twice within 5 seconds.

From omarkable to the reMarkable OS:

1. Hold Ctrl and Alt, press the reMarkable key, let go. The front light dims once.
2. Within 5 seconds, do it again. A notification says "Switching to the reMarkable OS", the front light dims twice, and the tablet restarts into the reMarkable OS, about a minute later. It is Go to reMarkable from the power menu, with the same checks.

Four dims and a notification with the reason mean nothing changed (for example, a reMarkable update is waiting). It does not work from the lock screen: unlock first.

From the reMarkable OS to omarkable: the full installer sets up a launcher on the reMarkable side, so the way back to full mode needs no computer:

1. In the reMarkable OS, hold **Ctrl + Alt + the reMarkable key** together, then let go. The front light dims once.
2. Within 5 seconds, hold the three keys again. The front light dims twice, and about a minute later omarkable is on the screen.

It works after every start of the reMarkable OS, including each time you come back from omarkable. If the reMarkable OS started less than 2 minutes ago, the switch waits until it has.

If the front light dims four times, nothing changed: omarkable refused to switch (for example, omarkable is not installed, or a reMarkable update is waiting).

The switch is the same one the computer runs, with the same safety net: if omarkable does not start properly, the tablet goes back to the reMarkable OS by itself.

To make the launcher start with the reMarkable OS, the installer adds one small startup file to the reMarkable's system partition (the project owner approved this one exception; nothing else there is changed). A reMarkable OS update removes it; run the full installer again afterwards to put it back. `./uninstall-omarchy.sh --full` removes it. To install without it: `OMK_STOCK_LAUNCHER=0 ./install-omarchy-full.sh`.

By hand, from your computer while the reMarkable OS runs (log in as above):

```
sh /home/root/omarkable/payload/full/install-full.sh launcher install --persist
```

Expected: the plan, with a line `PLAN_ID=...`. Run it again with `--execute --plan-id` and that id, plus `--confirm "STARTUP root_a"`. Expected: `OMK_LAUNCHER_INSTALLED`. `launcher status` shows whether it runs and whether the startup file is there (`startup_unit=present`); `launcher remove` (then `--execute --plan-id ID --confirm "REMOVE LAUNCHER"`) takes both away. Details: [The reMarkable-side launcher](../stock-launcher.md).

## Remove omarkable

From your computer, in the omarkable folder: `./uninstall-omarchy.sh --light`, `--full` or `--all`. Every step asks you to type a word first, and `--dry-run` shows the plan without changing anything. What each one does and what stays: [Recovery](../recovery.md), section 2.

## Next

- [Keyboard shortcuts](keyboard.md)
- [Pen and touch](pen-and-touch.md): gestures, the on-screen keyboard, pen mode
- [Display and power](display-and-power.md) and [Themes](themes.md)
- [Apps](apps.md), [reMarkable sync](remarkable-sync.md) and [LocalSend](localsend.md)
- [USB modes](usb.md)
- [Updates](updates.md) and [Printing](printing.md)
- [Troubleshooting](troubleshooting.md), and how to [report a problem](troubleshooting.md#report-a-problem)
