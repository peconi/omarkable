# Qt no-blink shim (omk-qt-noblink.so)

Why: Qt's caret blinks at its default cursor flash time (1000 ms). Every blink makes a Qt Quick app on
the software renderer commit a new buffer with the WHOLE window damaged, even when the caret's pixels
are all that change. Omawrite open with no input drew 1828 +- 95 mW against 1250 idle on the tablet
(the battery study's typing-still phase: +580 mW, the CPU at 1.2 GHz 84 % of the time). Qt has no
environment variable for the flash time; its GTK theme ignores our `gtk-cursor-blink=false` on Wayland
in testing, and the KDE theme or qtengine bring a palette, icons and fonts with them.

What: `omk-qt-noblink.c` defines `QStyleHints::cursorFlashTime() const` (public Qt API) returning 0,
Qt's "no blink", and strips itself from `LD_PRELOAD` at load so programs the app starts do not inherit
it, by file name, leaving every other entry and separator as written (glibc splits LD_PRELOAD on colons
and spaces). Preloaded by the wrappers of Omawrite, Folio and Plain (`apps/defaults/bin/`; Folio's D-Bus
services, the file chooser portal and FileManager1, are overridden in `/usr/local/share/dbus-1/services`
to start its wrapper), by `pinentry-preexec` (installed as `/etc/pinentry/preexec`, which Arch's
`/usr/bin/pinentry` sources before it starts pinentry-qt by its full path) and by the Omarchy Shell
(`rootfs/bin/omarkable-bar`, quickshell); `apps/defaults/install.sh` installs it on aarch64. Build:
`build.sh` (zig). Test: `apps/defaults/tests/test-qt-noblink.sh`.

Measured off the tablet (FireFly, Arch Linux ARM, Omawrite 0.7.9, Qt 6.12.1, headless sway on pixman at
2160x1620 scale 1.75, QT_QUICK_BACKEND=software, idle, focused, no input; two A/B rounds, 30 s each):

| run | Omawrite commits | Omawrite CPU | sway CPU |
| --- | --- | --- | --- |
| main wrapper | 2.00/s, each `damage_buffer(0, 0, 2156, 1614)` | 2.2 % | 1.5 to 1.6 % |
| with the shim | 0/s | 0.0 % | 0.0 % |

The FireFly's cores are several times faster than the tablet's; there the panel bridge also copies
and compares each full-window frame. On the tablet: docs/battery-tests.md, the typing-still phase.

Folio, Plain and pinentry-qt, the same headless setup (Folio 0.8.7, Plain 0.4.2, pinentry 1.3.3; 30 s
each, the commit counts from a `WAYLAND_DEBUG` run, the CPU from a run without it). Each idles with its
text field focused and a keyboard attached (wtype holding its virtual keyboard; without one the field
loses focus): Plain on its document, Folio after `/` (its search field), pinentry-qt on `GETPIN`:

| app | commits, main | damage per commit | app CPU, main | sway CPU, main | with the shim |
| --- | --- | --- | --- | --- | --- |
| Plain | 4.03/s | whole window | 4.9 % | 3.2 % | 0/s, 0.0 %, 0.0 % |
| Folio (search focused) | 2.00/s | whole window (2156x1614) | 9.2 to 9.3 % | 1.5 % | 0/s, 0.1 to 0.2 %, 0.0 % |
| pinentry-qt (Qt Widgets) | 2.00/s | the caret only (15x27) | 0.0 % | 0.0 % | 0/s |

Folio with no text field focused (its file list) commits nothing on main either. pinentry-qt costs no CPU
worth measuring here, but each blink is still a small panel update on the tablet while the dialog waits.
