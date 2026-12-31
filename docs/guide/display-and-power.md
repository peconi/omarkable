# Display and power

How to make the screen calmer or crisper, turn color on, keep the screen from turning, pick a power profile and let the tablet sleep. Everything here is in **Settings > Display & power** (the gear at the top right of the bar), and the two things you change most often are also in the bar: a tap on the speedometer or the palette opens a small panel with the same choices.

Status: in progress. Each setting below was tested on a tablet in full mode by software (injected taps, the panel's own frame counts and images), not yet by a person at the panel. Light mode uses the same settings except where the section "In light mode" says otherwise.

## Refresh level

e-ink keeps a faint trace of what was there before. omarkable draws every change at once in fast black and white, then redraws the changed area properly once you pause. The refresh level decides how soon that clean-up happens.

| Level | What you see |
| --- | --- |
| Calm (default) | Clean-ups only after real pauses. Fewest flashes, a little more ghosting while you work. |
| Balanced | A finished line is cleaned after a short pause, at most one clean-up every 8 seconds while you keep typing. |
| Crisp | Always clean, flashes more often. |

1. Tap the speedometer glyph in the bar (its needle shows the level: slow for calm, up for balanced, right for crisp). Expected: a panel with Calm, Balanced and Crisp; tap one.
2. Or open Settings > Display & power > Refresh and tap a level.
3. **Full refresh now** (in the same panel, the same row in Settings, or Super+Ctrl+R) clears all ghosting with one full-screen flash.

The change works at once; nothing restarts.

## Color

The Paper Pro's panel shows color, but a color redraw takes longer than a black-and-white one (about 2.1 s against 1.6 s until the panel is still). So you tick what may be in color. New installs tick **Apps** only; a tablet updated from an older build keeps what it showed (Bar + wallpaper becomes Status bar, Wallpaper and Apps ticked).

| Tick | What is in color |
| --- | --- |
| Status bar | The bar's icons and clock, and the Omarchy menu or a bar panel while it is open. Leave it unticked and the bar's changes (the clock, the battery) redraw faster. Applies to a Solid bar: while the bar is Transparent the wallpaper shows through it, so the bar follows the Wallpaper tick and this switch shows "Follows Wallpaper while the bar is transparent". |
| Wallpaper | The wallpaper wherever no window covers it. A key typed in a window over it stays a fast black-and-white update; when a window closes or moves, only the part of the photo it uncovered is redrawn in color, once. |
| Apps | The windows of the color apps: drawing, photo and PDF apps, the browser and About this tablet, whenever they are on the screen. |

1. Tap the palette glyph in the bar (in the bar's black or white like every other icon). Expected: a panel with three switches, Status bar, Wallpaper and Apps; tap one. It applies at once.
2. Or tick the same in Settings > Display & power > Color.

**Color apps.** omarkable ships a list of apps that gain from color: Xournal++ and Rnote (drawing), Photos (omaview) and the other image viewers, Zathura and MComix (PDF and comics), Brave, and About this tablet. A plain terminal is not on it (every key would wait for the slower color redraw), nor KOReader (its pages are mostly text, and a cover cannot be colored apart from the page). Radio Atlas's globe is a panel of the bar, in color with the Status bar.

1. Settings > Display & power > Color apps > **Edit**. Expected: every app omarkable knows and every installed app, each with a checkbox; tap one to tick or untick it. **All apps** makes every window a color app; **omarkable's list** forgets your changes.
2. In a terminal: `omarkable-display color-apps` opens the same list as a terminal UI (arrows, space to tick, `a` for All apps, `r` to reset, `q` to leave); `omarkable-display color-apps list`, `add APP` and `remove APP` do it without the UI (APP is the window's app id, as `swaymsg -t get_tree` shows it).

Your changes are kept apart from omarkable's list, so an app omarkable adds in a later update still comes in color unless you took it off.

Turning color on also switches the theme to its color variant: see [Themes](themes.md). Black-and-white areas always use the faster redraw, even when they are inside a color area.

## Rotation

The screen turns with the tablet, using its motion sensor.

- **Rotation: Auto** (default) follows the tablet. **Locked** keeps the orientation the screen has at the moment you tap it.
- **Folio keyboard: Rotates too** (default): the screen turns with the tablet also while the Type Folio is attached. Choose **Keeps landscape** to hold the keyboard's landscape orientation whatever the sensor says. A choice you made before stays.

Touch and the Marker turn with the screen. A turn takes about two seconds and ends with one full-screen refresh. Lying flat on a table, the tablet keeps the orientation it had. While the pen is on the screen or near it, the screen waits and turns after you lift the pen.

## Interface size

Settings > Display & power > **Interface size**: Compact, Medium (default) or Large. It scales everything on the screen at once: the bar, windows, text and the app grid. **Menu text** (Small, Medium or Large) changes only the size of the Omarchy menu's text.

## Status bar

Settings > Display & power > **Status bar**: Transparent (default) or Solid. Transparent lets the wallpaper show through the bar, as Omarchy ships it; Solid puts the theme's background color behind the bar, so a busy picture never runs into the bar's items. The choice applies at once, is kept across theme changes, restarts and updates, and is Omarchy's own bar background setting (`omarchy bar background none` or `opaque`). Tested on a tablet on 2026-12-27: Solid drew a white bar on the paper theme, Transparent brought the wallpaper back, one bar redraw each.

A double tap on an empty part of the bar switches between Transparent and Solid, and Settings shows the new choice. Omarchy's own double tap also has a third, glassy look (a light tint of the theme's color behind the bar); omarkable leaves it out, so Transparent always shows the wallpaper exactly as it is.

On a Transparent bar the icons, text, workspace marks, clock and logo turn white when the strip of wallpaper behind the bar is mostly dark (Tokyo Night's rocket in space) and stay black over a light one, so you can keep the default and still read the bar. omarkable looks at the picture that is actually shown (its paper or color version) once and remembers the answer next to it, so a theme or wallpaper switch only reads a number; a picture right at the line keeps the color the bar already had. Solid always uses the theme's own text color.

In color, a Transparent bar is drawn like the wallpaper behind it: in color while Color > Wallpaper is ticked, in black and white while it is not, so the strip never looks different from the rest of the picture. The Status bar color tick applies to a Solid bar.

## Power profile

| Profile | What it does |
| --- | --- |
| Saver | The tablet's full CPU range (up to 1.8 GHz: a short burst at full speed finishes sooner and lets the CPU rest, which costs less than running longer at a lower speed), the calm refresh level, Wi-Fi power saving, Bluetooth off when you choose Saver unless a device is connected (you can turn it back on and it stays on, also after a restart), the bar's status checks five times less often and the weather once an hour. |
| Balanced (default) | The tablet's normal CPU range (up to 1.8 GHz), the balanced refresh level, Wi-Fi power saving, Bluetooth off while nothing is paired or connected, the weather every 30 minutes. |
| Performance | The tablet's full CPU range (up to 1.8 GHz; it no longer stays at 1.2 GHz or more when idle, which cost power and was not faster), the crisp refresh level, Wi-Fi power saving off (on while it sleeps with Wake on LAN, in every profile), Bluetooth as you left it, the weather every 15 minutes. |

A new install starts at Calm whatever the profile; a level you picked stays across updates. Choose one in Settings > Display & power > Power profile, or in full mode from the battery in the bar (its panel's Power profile row: Power-saver, Balanced, Performance). A profile also sets the refresh level; you can change the level afterwards. The bar's timers follow the profile without a restart. What each profile draws, measured: [hardware notes, section 8.4](../hardware.md#84-profiles).

## Sleep and auto-sleep (full mode)

In full mode the tablet sleeps (suspend to RAM): the screen shows the lock screen picture at once, and a few seconds later, as soon as that picture is drawn and the screen's power supply has switched off, the tablet goes to sleep and uses almost no power.

- **Auto-sleep** (Settings > Display & power): 5, 15, 30 (default), 45 or 60 minutes without a touch, pen or key, or Never.
- **The power button** locks the tablet and puts it to sleep at once, and wakes it.
- **Closing the folio cover** puts it to sleep; opening it wakes it.
- **Plugging in a charger wakes it for a few seconds, in the dark.** Asleep, nothing tells the charger how much current it may draw, so it would charge at the safe 50 mA (very slowly). Plugging a charger into a sleeping tablet therefore wakes it without changing the screen: the Sleeping page stays, the front light stays off and the lock stays as it was. After about 2 to 5 seconds, once the tablet has read what the charger offers (1.5 A or 3 A on a USB-C charger), it sleeps again and charges at that rate. Unplugging does not wake it. Pressing the power button during those seconds wakes it normally. If a charger wakes it more than three times in one sleep, the rest of that sleep ignores the charger.
- **It keeps charging at full speed while it sleeps.** Going to sleep with a charger plugged in, the tablet takes its USB connection to a computer off the line right before it sleeps (after the Sleeping screen's last update; the USB network or drive drops at the sleep anyway), waits until it has read again what the charger offers (about 1.5 seconds on a wall charger, up to 4 seconds on a computer's USB-A port), then sleeps; after the wake the USB connection comes back by itself. A sleep you cancel with the power key leaves the connection alone, and a sleep stopped half way (a session restart or an update) puts it back. Without this step the reMarkable kernel's own suspend left the charger at the safe 50 mA for the whole sleep (measured: about 9 mA into the battery asleep against 1.3 A awake on a 15 W charger). A computer's USB port that offers only the USB default current still gives 50 mA asleep, as before.
- **Nothing else wakes it.** While it sleeps the tablet keeps only these wake sources: the power button, the cover's sensor, the Wi-Fi chip for Wake on LAN when that is on (a magic packet only by default, [Network](network.md#wake-on-lan)), and the clock only when an agent sets a test alarm (`omarkable-settings-root suspend --wake-after SECS`). Turned off for each sleep and back on after the wake: the clock's alarm for everything else (so no app and no systemd timer with `WakeSystem=` wakes it), reMarkable's hardware monitor except the cover, a charger being plugged in and its low-battery alarm (keyboard keys, pen docking, taps, motion, accessories), the accelerometer, the USB-C port controller and the Bluetooth chip's wake line. The touch screen, the USB controllers and the Wi-Fi card itself are never wake sources. A battery that runs empty while asleep wakes the tablet so it can power off cleanly: that wake is a normal one (the light comes back, the lock screen shows), the tablet does not go back to sleep, and the system's low-battery action powers it off at the critical level (2 % by default) with the usual blank white screen.
- While it sleeps, the screen shows the omarkable logo with **Sleeping** written under it, so you can tell at a glance that it is asleep and not off (the e-ink screen keeps the picture without power). It is drawn over the whole screen with one full refresh, so nothing of the lock screen stays. The front light goes off right away.
- **Charging the Marker** (Settings > Display & power, two rows under Auto-sleep). omarkable charges the Marker the way the reMarkable OS does, awake and asleep alike: the pen charger is switched on only to find a Marker you put into its holder and to charge it, and is off the rest of the time (left on, it keeps looking for the pen, which costs a few hundred milliwatts). *Charge the Marker when it is below*: Off, 25, 50, 60 (default, the reMarkable OS's) or 75 %. *Only if the tablet is above*: 10, 25 (default), 50, 75 or 90 %. When you put the Marker into its holder, the charger reads its charge; below the first setting, with the tablet above the second, it charges until the Marker reaches 80 % (fixed, as on the reMarkable OS), for 30 minutes at most, then switches off. On a charger the Marker charges to 95 % whatever the settings (Off means: only on a charger). Taking the Marker out, or the tablet falling to its setting, stops a charge. Nothing starts a new charge until you put the Marker back or plug a charger in, as on the reMarkable OS. While the tablet sleeps the same rule runs: during a charge the tablet checks every 5 minutes without waking the screen or the light, and putting the Marker in or taking it out wakes it for a moment in the dark. A setting an older build saved at 100 % reads as 75 %.
- **On a computer's USB port it stays awake, in the dark.** When a computer is using the USB connection (the USB network for ssh, or the tablet as a drive), going to sleep shows the Sleeping page and turns the light off as usual, but the tablet does not go into the deep sleep: it stays awake quietly, so ssh over the cable and file copies keep working, the way the reMarkable OS behaves on a cable. It goes into the deep sleep by itself as soon as you unplug the cable, or about 6 seconds after the computer stops using the connection (for example when the computer itself goes to sleep). The power button wakes it normally at any time. On a wall charger (a charger with no computer behind it) nothing changes: it sleeps and keeps charging at full speed, as described above. A computer that has not allowed the tablet to connect (a Mac asks once with "Allow accessory to connect?") does not count, and neither does a test sleep an agent starts with `--wake-after`. There is no setting for this.
- **Battery care** (Settings > Display & power, *Charging*, under the Marker's rows). Lithium-ion batteries wear mostly from the time they spend full and from heat, not from charging speed: the tablet charges at about 1.3 A into its 21.6 Wh battery, about half its capacity per hour, which is gentle, and its battery stays at 23 to 25 C while it charges. What ages it is sitting at 100 % (its charger holds each cell at 4.4 V when full) for hours, night after night. So there are two choices:
  - *Full* (the default): it charges to 100 % as it always has. Under it, *Overnight* (Off by default): when it is On and the tablet is on a wall charger between midnight and 07:00 in the tablet's own time zone, it charges to 80 % and waits there, then from 05:00 it charges on to 100 %, so it is full by 07:00 (80 to 100 % takes about 80 minutes on a 15 W charger). Outside those hours, and on a computer's USB port, Full charges straight to 100 %. The hours are fixed.
  - *Limit*, *Limit to* 80 % (default) or 90 %: on any charger it stops charging at that level and starts again when it has fallen 5 points below it (75 % or 85 %). Overnight does not apply then and is greyed out.

  While it waits on omarkable's own kernel (omk8 or later), the charger stops charging but keeps running the tablet, so the battery rests: it is neither charged nor drained and the level stays put (the charger driver's buck-only mode). On an older kernel that mode is missing, so the charger is switched off with the charger driver's own setting (the same one the reMarkable OS writes before each sleep): the battery runs the tablet and slowly goes down, about 5 points an hour awake, and charging starts again 5 points below the limit. Either way the battery icon shows no charging then, which is expected. Unplugging, a restart or a stop of omarkable's background service always gives charging back. Asleep, the tablet checks the level now and then without lighting the screen or the front light (at most every 2 minutes as it nears the limit, every 4 hours while it waits), so the limit holds through the night. The reMarkable OS has no such setting.
- On a wake the front light comes back at the level you last set, and the lock screen asks for your PIN (if you set one). Off counts as a level: if you turned the light off, it stays off at every wake (tap the sun on the lock screen to light it). After a start, which always begins with the light off, the first wake you make with the power key or the folio uses the level you had when the tablet was last powered off (Off included), or half when none was saved. A wake that is not yours never touches the light: Wake on LAN, a charger plugged in, the Marker's checks, or an agent's test alarm (the clock). Left alone at the lock screen for 30 seconds, the tablet goes back to sleep; each touch, pen stroke or key starts those 30 seconds again. Unlocking starts the auto-sleep time again from the unlock, and so does a wake without a PIN.
- The lock screen has a sun in its top right corner, about 16 mm square and set in from the edges (about 6 to 7 mm from the top and the same from the right, like the PIN pad), so a finger finds it in the dark. Each tap sets the front light to the next step: Off, Low, Medium, Full, then Off again (the steps of the bar's front light panel). It needs no PIN, changes only the light and leaves what you typed alone, and it counts as the level you set, so the next wake brings it back (after Off, the light stays off at the next wake). The sun shows the light the way the bar does: solid while off, half filled in between, hollow at full. A tap is a touch, so the 30 seconds start again.
- Auto-sleep goes the same way: lock, the Sleeping screen, the light off.
- The on-screen keyboard steps aside while the lock screen asks for your PIN, so the PIN pad is clear; it comes back after the right PIN if you had it up. A passphrase lock keeps it, since that is how a passphrase is typed without the Type Folio.
- The battery in the bar follows the battery itself: it reads the fuel gauge on the clock's minute and whenever the system reports a change, so its percent is never more than a minute old.
- **Power off** leaves the screen blank (white) with the front light off, whichever way the tablet goes off: Settings or the power menu, holding the power button for 5 seconds, `systemctl poweroff` in a terminal, or the battery running empty. A restart (Reboot, Reboot into reMarkable, `reboot`) clears the screen the same way first. Restarting only the desktop keeps the screen as it is. Every start, after a power off or a restart, begins with the front light off; turn it on from the bar or with the keys.
- **The power button** acts when you let go of it, so holding it to power off does not lock and put the tablet to sleep on the way.

Tested so far: sleeping and waking on a timer, with the desktop, Wi-Fi and the USB connection all back afterwards, and waking over Wi-Fi with Wake on LAN. Waking with the power button or the cover is next.

Going to sleep takes a few seconds after the Sleeping screen appears: the screen's power chip switches off as soon as the Sleeping screen is drawn (while you use the tablet it stays on for 30 seconds after each screen update, so the next update starts sooner; for the Sleeping screen that wait is skipped, and it is back at the wake). Pressing the power key (or opening the folio) before the tablet is asleep wakes it at once instead: the lock screen comes back with the light on, and it does not go to sleep.

With Wake on LAN off, the Wi-Fi and Bluetooth drivers are unloaded while the tablet sleeps, as the reMarkable OS does, and loaded again right after the wake: Wi-Fi reconnects and a Bluetooth keyboard or headset comes back a few seconds after the lock screen. With Wake on LAN on, Wi-Fi stays connected while asleep so the network can wake it.

The power key, closing the folio and `omarkable sleep` always put the tablet to sleep, whatever program holds a wake lock: your request wins. Auto-sleep and the lock screen's 30 seconds wait for a program's wake lock (for example a download that keeps the tablet awake on purpose), but at most until that lock is 10 minutes old; then the tablet sleeps anyway, so a program can never keep it awake forever. KOReader takes no wake lock and does not hold sleep off while a book is open. The one hold auto-sleep and the folio respect without a limit is the stay-awake hold agents set while they work on the tablet (it ends at a set time); the power key and `omarkable sleep` sleep through that too.

### Slumber (off by default)

A feature switch, not a Settings row yet: `omarkable-display feature on slumber` (and `off`). With it on, the
tablet suspends between page turns the way the reMarkable OS does, but only while you read: KOReader or a
document viewer in front (or the lock screen), on battery, in Saver or Balanced (never Performance), after 30 s
(Saver) or 60 s (Balanced) with no input and no screen change. Anything else that matters keeps it awake: a
download, sync or update, network traffic, an SSH session, Bluetooth headphones or a keyboard connected, audio,
printing, an app's wake lock. Wi-Fi stays connected while it slumbers, so Signal and SSH still reach it, and it
wakes every 5 minutes for apps that only check in. A touch, the pen, a key or the cover wakes it at once. Details
and the measurements still to do: [Slumber](../slumber.md).

### Wake on LAN

To wake a sleeping tablet from another computer over Wi-Fi, turn on Settings > Network > **Wake on LAN** (full mode, off by default). How it works, what it costs and how to send the wake: [Network](network.md#wake-on-lan).

A wake from the network keeps the front light off and shows no lock screen: the screen keeps saying **Sleeping** and only shows two small icons in its top right corner: the Wake on LAN square (a power symbol in a square) while it is awake, and left of it a computer with a person while an SSH session is open. They go when the tablet sleeps again (30 seconds after the wake, or after the last SSH session, unless something keeps it awake). `omarkable sleep` puts it to sleep from SSH.

## Graphics acceleration (full mode)

The tablet's graphics chip is switched off in the reMarkable OS. omarkable's own kernel can switch it on, and Settings > Display & power > **Graphics acceleration** (Off, On) does that. It is **Off** by default and you do not need it: on this tablet the screen is faster without it. Measured, a typed key reached the screen in about 79 ms with the graphics chip and about 31 ms without it, and typing drew more power with it. The Performance profile leaves it off too.

- The row works only in full mode on omarkable's own kernel; otherwise it is grayed out ("Full mode with omarkable's kernel only").
- On starts the same omarkable kernel with the GPU driver switched on, and the screen is then drawn by the GPU (the setup the numbers above were measured with). Off goes back to the usual kernel and software rendering. Either way the tablet restarts.
- A tap on the other choice opens a confirm card under the row. For On it says why you probably do not want it: "The chip has a GPU, but on this e-ink panel it is slower than software rendering: typing takes about 79 ms to reach the screen instead of 31 ms, and it uses 44 % more CPU and 12 % more power." **Keep software rendering** (the default) closes the card; **Turn on and restart** checks that the switch can go ahead and restarts the tablet. Nothing changes before that tap. If the tablet does not start properly on the other kernel, it goes back to the reMarkable OS by itself.
- When the switch is not possible right now (for example a reMarkable update is waiting to install), the card says why and changes nothing. If this omarkable release has no GPU kernel, On is grayed out with the reason.
- If the desktop does not start with the GPU drawing, it comes back in software rendering by itself until the next restart (`omarkable-gpu status` then says `renderer_fallback=yes`).
- If you set `OMK_RENDERER=pixman` yourself (in `/var/lib/omarkable/state/session.conf`), On is refused with that reason, because it would change nothing.
- In a terminal, `omarkable-gpu on` or `off` does exactly the same (the same kernel and renderer) with the kernel's full plan and a typed confirmation. `omarkable-gpu status` shows the kernel and the renderer sway runs with (`renderer_running`: `gles2` or `pixman`).

The numbers: [hardware notes, section 2.3](../hardware.md#23-can-we-use-the-graphics-hardware).

## Developer switches

Changes to how the screen, the pen and the on-screen keyboard behave sit behind switches of their own,
never shown in Settings. Each one is turned on alone and measured against the baseline (the battery
bench in `tools/bench/battery` records every switch in each run's metadata), so a problem points at one
switch. Each is a line `OMK_FEAT_<NAME>=on|off` in `state/session.conf`; a switch with no line is off.

New installs start with these on, because each one made the tablet better when it was measured alone:
`DRAW_ONCE` (reading took about half the power, 2.53 W down to 1.29 W, and the app grid settles in
3.7 s instead of 9 s), `FLASH_ON_VIEW`, `DIRECT_INK` (ink appears under the pen in about 0.4 ms instead
of 75 ms) and the six keyboard switches (`OSK_DARK`, `OSK_COMPACT`, `OSK_LAYOUT`, `OSK_SHORTCUTS`,
`OSK_LONGPRESS`, `OSK_OVERLAY`, see [the on-screen keyboard](pen-and-touch.md#on-screen-keyboard)).
`COLOR_INK_FINAL` and `SLUMBER` stay off. An install from an earlier version keeps the settings it has,
so these stay off there until you turn them on. To get what new installs have, run this in a terminal:

```
for f in draw-once flash-on-view direct-ink osk-dark osk-compact osk-layout osk-shortcuts osk-longpress osk-overlay; do omarkable-display feature on $f; done
```

On an updated tablet `osk-layout`, `osk-shortcuts`, `osk-longpress` and `osk-overlay` need the keyboard
program built again first ([the on-screen keyboard](pen-and-touch.md#on-screen-keyboard)); until then they
change nothing.

Each one can be changed at run time from a terminal:

```
omarkable-display feature list                  every switch, on or off, and what it does
omarkable-display feature on DRAW_ONCE          on now and at every session start
omarkable-display feature off DRAW_ONCE
```

| Switch | What it changes |
| --- | --- |
| `OMK_FEAT_DRAW_ONCE` | One-off changes (a menu, a new window, a dialog, a page turned by a tap, a status row) are drawn once in their final gray or color mode, the way the reMarkable OS draws its own screens, instead of a fast black-and-white pass first and a gray or color pass a few seconds later. The fast pass stays while you type, scroll or write: while the pen writes, a finger is down, or the same spot keeps changing (an animation, terminal output, typing), and for 0.3 s after that. A page turned by a key (Page Up or Down, the arrows, space, Home or End) is a one-off too, like a page turned by a tap; a key that types or moves the cursor keeps the fast pass. |
| `OMK_FEAT_FLASH_ON_VIEW` | The full refresh (the flash that clears ghosting) comes about 0.6 s after a view change you caused: a window opened or closed, a workspace switch, the unlock, within 3 s of a tap, the pen or a key. At most one every 3 s, never under a finger or the pen, and skipped when the new view keeps changing. The automatic full refresh at a quiet moment (after enough partial updates) is off while this is on, so the screen never flashes while you read. It uses the display engine's own ghost removal where the engine has it. |
| `OMK_FEAT_COLOR_INK_FINAL` | Pen strokes in color (in a color app, or where the screen shows color) are drawn in their color at once with the engine's color-ink pen path, instead of black first and their color 1 to 3 s after the pen lifts. Xournal++ redraws each stroke right after the pen lifts; that redraw counts as the same ink, so no color pass follows the lift. |
| `OMK_FEAT_DIRECT_INK` | In Xournal++ the line appears under the pen tip at once, drawn from the pen's own reports inside the page, and the app's own drawing replaces it a moment later. |
| `OMK_FEAT_OSK_DARK`, `OMK_FEAT_OSK_COMPACT`, `OMK_FEAT_OSK_LAYOUT`, `OMK_FEAT_OSK_SHORTCUTS`, `OMK_FEAT_OSK_LONGPRESS`, `OMK_FEAT_OSK_OVERLAY` | The on-screen keyboard as on the reMarkable: black keys with white letters, a fixed height, omarkable's layout with a row of shortcuts, a long press for accents, and the keyboard over the page of a reading or writing app ([Pen and touch](pen-and-touch.md#on-screen-keyboard)). |
| `OMK_FEAT_SLUMBER` | Slumber: the tablet suspends between page turns while you read (KOReader or a document viewer in front, or the lock screen), on battery, in Saver or Balanced, after 30 s (Saver) or 60 s (Balanced) with no input and no screen change; Wi-Fi stays connected and anything in use keeps it awake ([Slumber](../slumber.md), and Sleep above). Read by its own root service, `omarkable-slumber.service`. |

Without a running session, `feature on` and `feature off` only save the choice; the next session starts
with it. One-off changes still wait for the screen to be quiet (about 50 ms) first, so a window that draws in
steps appears once.

## Front light

Settings > Display & power > Front light: minus, plus, off and maximum. Super+Ctrl+Up and Down change it from the keyboard.

## In light mode

Light mode runs beside the reMarkable OS, which keeps a few jobs for itself:

- **No Auto-sleep row.** The reMarkable OS owns sleep, and omarkable keeps the tablet awake while it runs. In its place Settings says: "Light mode keeps the tablet awake; the power key locks. Go to reMarkable to let it sleep." Leave omarkable (Settings > reMarkable) and the reMarkable OS sleeps as usual.
- **No Graphics acceleration row.** reMarkable's kernel has no driver for the graphics chip.
- **The power profile lasts only while omarkable runs.** A profile changes the reMarkable OS's own CPU, Wi-Fi and Bluetooth settings, so omarkable puts them back the way they were when you leave.

These light-mode rules are covered by tests on a computer; on the panel the settings were tested in full mode.

## Battery

How long the battery lasts has not been measured with the cable unplugged yet. The figures in the hardware notes were all taken on the USB cable, and the cable itself keeps the tablet's memory running at full speed, which costs about 0.5 W. Unplugged, the memory slows down whenever the screen is still, so the tablet should last longer than those figures; with sleep (full mode) it should last days rather than hours. Details: [hardware notes, sections 8.2 and 8.3](../hardware.md#82-measured-drain).
