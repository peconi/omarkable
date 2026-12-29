# Keyboard shortcuts

omarkable follows Omarchy's model: every desktop shortcut uses one key, called Super. This page lists every shortcut the desktop sets up, the Omarchy menu, and how the Type Folio maps to them.

Press Super+K on the tablet for the same list on one screen: large type for the e-ink panel, grouped into Apps, Menus, Tablet, Windows, Workspaces and Copy and paste, with Super written as Cmd in Mac style. Shortcuts you added yourself follow on a second page. Super+K again, Esc or a tap on Close shuts it; Tour (or T) replays the first-run tour.

## Which key is Super

You pick a shortcut style in the first-run questions; when the reMarkable's own keyboard setting is Mac, Mac style is preselected. Change it any time in Settings > Shortcuts (and Settings > Super key in PC style). The keyboard layout (English (US), English (UK), German and others) is a first-run question too.

| Style | Super is | Copy and paste in apps | Good for |
| --- | --- | --- | --- |
| Mac | Left Alt = Cmd key (the Type Folio has no Cmd key; Left Alt sits where Cmd sits on a Mac) | Cmd+C, Cmd+V, Cmd+X | Mac habits: Cmd+W, Cmd+Q, Cmd+Space, Cmd+Return all do what you expect |
| PC | The reMarkable key (the default), Left Alt or Caps Lock | Ctrl+C, Ctrl+V as usual | PC habits |

In Mac style, Right Alt stays Alt and Ctrl stays Ctrl, so Ctrl+C still stops a program in the terminal. In the tables below, read Super as Cmd if you picked Mac style.

## The Type Folio

- It has no F keys and no Windows key. The key the system calls Right Meta is the reMarkable key.
- It has Esc, Caps Lock, Left Ctrl, Left Alt, Right Alt, the arrow keys and End.
- Shortcuts that need keys the Type Folio lacks (Print, the brightness keys) also have a Super combination.
- A Bluetooth keyboard pairs from Settings > Bluetooth ([Bluetooth](bluetooth.md); new, lightly tested).

## Apps

| Shortcut | Opens |
| --- | --- |
| Super+Return | Terminal (foot) |
| Super+Alt+Return | Terminal inside tmux (session `main`, reattached if it exists) |
| Super+Shift+B or Super+Shift+Return | Browser (Brave; a text browser when none is installed) |
| Super+Shift+F | Files (Folio when installed, else yazi) |
| Super+Shift+N | Editor (Neovim) |
| Super+Shift+S | LocalSend |
| Super+Shift+Alt+M | Music: cliamp, Omarchy's music player in the terminal |
| Super+Ctrl+Shift+W | Wi-Fi in the terminal: impala (full mode) |
| Super+Ctrl+Shift+B | Bluetooth in the terminal: bluetui (full mode) |
| Super+Ctrl+Shift+M | Sound mixer in the terminal: wiremix (full mode) |

## Menus and screens

| Shortcut | Opens |
| --- | --- |
| Super+Space | App grid (press again to close) |
| Super+Alt+Space | Omarchy menu |
| Super+Escape | System menu: About, Lock, Reboot, Go to reMarkable, Power off |
| Super+Ctrl+Escape | Settings |
| Super+K | The key bindings screen (Super+K again or Esc closes it) |
| Super+Shift+Space | Hide or show the bar |

## Windows

| Shortcut | Does |
| --- | --- |
| Super+W or Super+Q | Close the window |
| Ctrl+Alt+Delete | Close all windows |
| Super+Left, Right, Up, Down | Move focus to the next window that way |
| Super+Shift+Left, Right, Up, Down | Move the window that way |
| Alt+Tab, Alt+Shift+Tab | Next or previous window |
| Super+J | Switch the split between side by side and stacked |
| Super+L | Cycle the layout |
| Super+G | Tabs on or off |
| Super+T | Floating on or off |
| Super+O | Float and pin, so the window stays on every workspace |
| Super+F | Full screen on or off |
| Super+S | Show the scratchpad |
| Super+Alt+S | Move the window to the scratchpad |

## Resize

| Shortcut | Does |
| --- | --- |
| Super+Minus, Super+Equal | Narrower, wider (100 px) |
| Super+Shift+Minus, Super+Shift+Equal | Shorter, taller (100 px) |
| Add Alt to any of these | Fine steps (25 px) |
| Add Ctrl to any of these | Big steps (300 px) |

## Workspaces

The bar always shows workspaces 1 to 5.

| Shortcut | Does |
| --- | --- |
| Super+1 to Super+5 | Go to that workspace |
| Super+Shift+1 to 5 | Move the window there and follow it |
| Super+Shift+Alt+1 to 5 | Move the window there and stay |
| Super+Tab, Super+Shift+Tab | Next or previous workspace |
| Super+Ctrl+Tab | Back to the last workspace |

## Copy and paste everywhere

Omarchy's universal clipboard works in every app, the terminal included:

| Shortcut | Does |
| --- | --- |
| Super+C | Copy |
| Super+V | Paste |
| Super+X | Cut |

In Mac style these are simply Cmd+C, Cmd+V and Cmd+X. In the terminal, Ctrl+C still stops the running program, and Ctrl+Shift+C and Ctrl+Shift+V copy and paste too.

## The tablet

| Shortcut | Does |
| --- | --- |
| Super+Ctrl+R | Full screen refresh: clears ghosting on the e-ink screen |
| Right Alt + reMarkable key | Full screen refresh too (the reMarkable key tapped alone still switches palm rejection) |
| Ctrl + Alt + reMarkable key, twice within 5 s | Go to reMarkable, the power menu's own command with its checks (see below) |
| Super+Ctrl+Alt+R | Cycle the refresh mode: auto, fast, quality |
| Super+Ctrl+K | On-screen keyboard on or off |
| The reMarkable key, tapped alone | Palm rejection Auto or On (touch off), with a notification; in chords it is Super as before |
| Super+Ctrl+Up, Super+Ctrl+Down | Front light brighter, dimmer |
| Super+Ctrl+Alt+C, or Print on another keyboard | Screenshot to `~/Pictures`, also copied to the clipboard |
| Super+Ctrl+W | The theme's next wallpaper (also Omarchy menu > Style > Background) |
| Power button | Sleep (full mode; the lock screen after the wake when a PIN is set), lock the screen in light mode |
| Super+Shift+Ctrl+Escape | Leave the desktop: back to reMarkable in light mode; restarts the desktop in full mode |

While the screen is locked, only Super+Ctrl+R works.

### Go to reMarkable from the keyboard

The same chord as on the reMarkable side, the other way (full mode):

1. Hold Ctrl and Alt, then press the reMarkable key, and let go. The front light dims once: armed.
2. Within 5 seconds, do it again. A notification says "Switching to the reMarkable OS", the front light dims twice, and the tablet restarts into the reMarkable OS, as Go to reMarkable in the power menu does.

- Either Alt works, in both shortcut styles (PC and Mac) and whichever key is Super. Press the reMarkable key last.
- One chord and nothing within 5 seconds: nothing happens.
- Four dims and a notification with the reason: nothing changed, because Go to reMarkable refuses right now (for example, a reMarkable update is waiting to install).
- Not from the lock screen: unlock first. The chord does nothing while the screen is locked.
- It never switches palm rejection: the reMarkable key only does that when tapped alone.
- Light mode: the chord ends the session, as Go to reMarkable does there (in progress: tested in full mode).

## The Omarchy menu

Open it with Super+Alt+Space or the omarkable mark at the left of the bar. It is upstream Omarchy's own menu. Tap a row with the pen or a finger, drag the list with a finger to see the rest, or type a few letters to search (the search finds rows in every submenu). Each row was tried on the tablet; what changed for it:

- **Apps** opens omarkable's touch app grid.
- **System** has About (the tablet's own About screen), Lock, Reboot, Go to reMarkable and Power off. Each power row opens a small menu that asks first ("Restart the tablet?") with Yes and Cancel.
- **Learn** > Keybindings opens the Super+K screen; **Tablet Tour** replays the first-run tour.
- **Appearance** adds **Tablet Style** (Settings); Theme, Font, Icons, Menu Bar and Branding are upstream's.
- **Trigger** > Capture > Screenshot saves to `~/Pictures`; Share > Receive opens LocalSend; Emoji, Toggle (notifications) and Speed Test are upstream's.
- **Setup** adds **Tablet Settings** and **Change PIN**; Setup > Region > Timezone opens omarkable's time zone list with Search.
- **Install** > Package and **Remove** > Package open a terminal with a searchable list of packages (pacman, the tablet's own repositories); Install refreshes the package lists first, Remove never offers the desktop's own packages. The other Install rows install what Omarchy installs.
- **Update** > omarkable opens omarkable's update menu ([Updates](updates.md)); Packages updates every package (it asks first); Process > Shell restarts the bar; Hardware > Wi-Fi opens Settings > Network.

Hidden because they do not work on this tablet or would break it: everything that needs Hyprland (window gaps, corners and opacity, workspace layouts, animations, night light, color picker, monitor toggles, Hyprland config), a GPU (gaming, GPU terminals and editors, AI desktop apps), audio (screen recording, dictation), a systemd user session (reminders, crash capture, SSH agent), tools the tablet lacks (text and QR capture, transcode, clipboard history, AUR), Omarchy's dock and background, Suspend, Hibernate, Logout, Screensaver, Snapshots and reboot to firmware, Omarchy's own update, release channels and region editions (they rewrite the package sources), firmware updates, drive password, SSHD and passwordless setup, and removing Omarchy's preinstalls.

## If the bar is waybar

With `OMK_SHELL=waybar` (the fallback when Omarchy Shell is missing), two shortcuts change: Super+Alt+Space opens Settings, and Super+Escape opens a simple system menu with the same four power entries, each with a Yes or Cancel step.

## Add your own

Your sway file `~/.config/sway/config` loads omarkable's defaults first, so anything you add there wins and survives updates. For example, to add workspace 6:

```
bindsym Mod4+6 workspace number 6
bindsym Mod4+Shift+6 move container to workspace number 6, workspace number 6
```

Then reload sway in a terminal:

```
swaymsg reload
```

Expected: no output, and Super+6 now works. Super+K lists your new shortcuts too.
