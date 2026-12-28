# Bluetooth keyboards, mice and headphones

> [!IMPORTANT]
> In full mode the tablet's Bluetooth radio comes up at every start, finds nearby devices and does not disturb Wi-Fi (tested on the tablet). Pairing a keyboard or mouse has not been tried on a tablet yet: please try it with your own keyboard as below and report what happens. Light mode works the same way but has had less testing.

The Paper Pro has Bluetooth hardware (the same chip as Wi-Fi), but the reMarkable software leaves it switched off. omarkable switches it on with reMarkable's own driver and firmware already on the tablet. In full mode it runs Omarchy's own Bluetooth: the bar's Bluetooth panel and the Omarchy menu work as on any Omarchy computer.

## Where Bluetooth is

- **Settings > Bluetooth** (both modes): On and Off, Scan, the devices nearby, and for each paired one Connect or Disconnect and Forget. This is the place to pair a keyboard, because it shows the code the keyboard asks you to type.
- **The bar's Bluetooth icon** (full mode): Omarchy's own Bluetooth panel. A tap opens it: switch Bluetooth on or off, search, connect, disconnect and forget devices. Super+Ctrl+B opens it too.
- **The Omarchy menu** (full mode): Update > Hardware > Bluetooth switches the radio back on if something switched it off.
- **A terminal**: `omarkable-bt` (below), and in full mode Omarchy's `omarchy bluetooth`.
- **bluetui** (full mode): the Bluetooth app in the terminal that Omarchy 3 shipped, beside Settings and the panel on the same Bluetooth service: Settings > Bluetooth > Bluetooth TUI > **Open in terminal**, Omarchy menu > Setup > Bluetooth, or Super+Ctrl+Shift+B. With Bluetooth off its window says so: press `o` to turn it on and open bluetui, any other key to close. `s` scans, Return pairs or connects, `?` lists the keys. Sound for headphones: wiremix (Super+Ctrl+Shift+M, Omarchy menu > Setup > Audio) sets volumes and picks the output.

## Pair a keyboard

1. Open Settings > Bluetooth and tap **On**. The note beside it says `on, 0 paired`.
2. Put the keyboard in pairing mode, usually by holding its Bluetooth or channel key until a light blinks fast. Keep it within a meter of the tablet.
3. Tap **Scan**. After about 12 seconds the keyboards and mice nearby are listed first.
4. Tap your keyboard. A 6-digit code appears in large digits.
5. Type the code on the Bluetooth keyboard and press Enter.
6. Expected: `Connected: <your keyboard>`, and typing on the keyboard reaches the window in front. Next time, the keyboard reconnects by itself when you switch it on.

A mouse pairs the same way, without a code (also from the bar's panel). The cursor appears once the mouse is connected and goes away when it disconnects (the pen and touch never show it).

If pairing does not finish, tap Cancel, put the keyboard in pairing mode again and tap it once more. Forget removes a pairing (tap it twice).

## Bluetooth audio and headphones (full mode)

> [!NOTE]
> In progress: the sound system is installed and tested on the tablet, but no headphones have been paired with one yet. Please try your own as below and report what you see.

The Paper Pro has no speaker and no headphone jack, so Bluetooth headphones (AirPods or any other) are its only sound output. Full mode runs Omarchy's own sound system for them: PipeWire, the bar's volume control and the Bluetooth panel that shows your headphones' battery. Light mode has no sound.

### Pair your headphones

1. Tap the bar's **Bluetooth icon** (or press Super+Ctrl+B) and switch Bluetooth **on**. The panel starts searching.
2. Put the headphones in pairing mode. AirPods: put both in the case, open the lid, then press and hold the button on the back of the case until the light flashes white. Other headphones: usually hold the power or Bluetooth button until a light flashes.
3. Expected: after a few seconds your headphones appear under **Available** in the panel.
4. Tap them. The row says Connecting, then the headphones move up to the paired devices, connected.
5. Expected: the headphones' battery shows as a percentage on their row (AirPods report it a few seconds after connecting), the bar's speaker icon turns into a headphones icon, and sound now goes to them.

Next time, take them out of the case (or switch them on) near the tablet: they reconnect by themselves while Bluetooth is on. With the Balanced power profile, Bluetooth stays on once something is paired.

New devices can pair only while the panel (or Settings, or bluetui) is searching, and for two minutes after. At any other time the tablet refuses a pairing, so nobody nearby can pair with it while you are not looking.

### Volume and sound

- **The bar's speaker icon** (right after the Bluetooth icon) is Omarchy's audio panel: a tap opens the volume slider, the output picker and each app's volume. With no headphones connected it shows a muted speaker.
- **Brave** plays through the headphones: open a video or a podcast page and press play. Every app that makes sound goes to the headphones that are connected.
- **In a terminal**: `wpctl status` lists the outputs, `pamixer --get-volume` and `pamixer --set-volume 50` read and set the volume.

### Good to know about headphones

- The microphone (calls) has not been tried; music and video use the headphones' high-quality mode (AAC for AirPods, SBC for most others).
- AirPods report one battery level for the pair; separate left, right and case levels are not shown.
- There is no terminal music player in the default apps, and KOReader has no read-aloud.
- If the headphones connect but there is no sound: tap the bar's speaker icon and pick them as the output.
- Report what you see: does the battery show, does the volume slider move the headphones' volume, does Brave play.

## Good to know

- **Power**: with the Balanced power profile (the default) Bluetooth is switched off at the start of a session while nothing is paired, so it costs nothing until you use it. Once a keyboard or mouse is paired, Bluetooth stays as you left it. Saver always switches it off; Performance leaves it as you left it.
- **Full mode remembers On or Off** across restarts. In light mode Bluetooth goes down with the omarkable session, however it ends, and the reMarkable software never runs with omarkable's radio on.
- Pairings are kept on the tablet, so they survive restarts.
- While pairing, only the device you picked may connect; requests from any other device are refused.
- In full mode the session gets permission for the Bluetooth switch at its next start: after updating from an older omarkable, restart once before using the bar's on/off switch.
- Not supported yet: the extra keys of some keyboards (an Apple keyboard's function-key modes, Logitech's extra buttons) and battery levels of keyboards and mice, which need drivers omarkable's kernel does not have yet. Typing and pointing work. Headphones report their battery without them (above).

## Commands

All commands run in a terminal on the tablet (Super+Return).

| Command | Does |
| --- | --- |
| `omarkable-bt on` / `off` | Switch Bluetooth on or off |
| `omarkable-bt status` | Whether Bluetooth is on, what is paired and connected |
| `omarkable-bt scan 15` | Devices nearby, keyboards first, each with its address |
| `omarkable-bt pair <address>` | Pair, showing the code to type on a keyboard |
| `omarkable-bt list` | Paired devices |
| `omarkable-bt connect <address>` | Reconnect a paired device |
| `omarkable-bt disconnect <address>` | Disconnect it |
| `omarkable-bt forget <address>` | Remove the pairing |

Add `--json` before the command for machine-readable output. How it is built: [docs/bluetooth.md](../bluetooth.md).
