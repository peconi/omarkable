# LocalSend: send files to and from the tablet

omarkable speaks LocalSend, the free file-sharing app for phones and computers. Any device on the same network that runs the LocalSend app can send files to the tablet and receive files from it. It works over Wi-Fi, over a phone's hotspot, and over the USB cable.

omarkable uses the official LocalSend command-line app, made by the LocalSend authors. It runs in the background for the whole session and uses about 25 MB of memory.

## Before you start

1. Install LocalSend on your phone or computer from [localsend.org](https://localsend.org) or your app store.
2. Put the device on the same Wi-Fi as the tablet, or let the tablet join the phone's hotspot.
3. If your phone's LocalSend asks for a PIN before it receives files, turn that setting off. omarkable's LocalSend cannot send a PIN, so sending from the tablet to that phone would fail.

The tablet appears in LocalSend as **omarkable**.

## Receive a file

1. On your phone, open LocalSend, tap **omarkable** under nearby devices, pick the files and send.
2. Expected: the send glyph in the tablet's bar shows a `?`. Nothing is saved yet.
3. Tap the send glyph. Expected: a panel with the request (for example `Phone 2 files 1.5 MB`) and **Accept** and **Decline**; tap one and you are done. To pair instead, tap **Open LocalSend** (or press Super+Shift+S) for the LocalSend window.
4. In the window, answer with a key:
   - **Y** accepts this once.
   - **N** declines.
   - **P** accepts and pairs: from then on this device's files are accepted without asking.
5. Expected: the glyph shows `...` while the files arrive; its panel names the sender and then the files received. The files are in `~/Downloads`.

A file never overwrites an existing one: a file with the same name gets a new name. A transfer that does not finish is removed.

You can also answer from a terminal without opening the window:

```
omarkable-localsend accept
omarkable-localsend decline
```

## Send a file

From a terminal:

```
omarkable-localsend send --to Phone ~/notes/today.md
```

Use the name the phone shows in its own LocalSend, or its IP address. Send a folder the same way, or several files at once. Send a short text with `--text "..."`. Expected: the phone asks to accept; once it does, the command prints the result and exits.

Without `--to`, the command asks which device to use.

From the LocalSend window:

1. Press Super+Shift+S.
2. Press **D** to list nearby and paired devices.
3. Press **1** to **9** to pick a device. A file picker opens.
4. Pick the files and send.

## What the bar shows

The send glyph and, in its panel, what `omarkable-localsend status` reports. The panel also has the **Receive files** switch (the receiver on or off) and **Open LocalSend**. On the tablet in full mode the panel opened and closed with a finger tap and a pen tap (injected into the tablet's touch and pen inputs).

| Bar | Panel | Meaning |
| --- | --- | --- |
| glyph | Ready to receive | Ready to receive |
| glyph `?` | Request waiting: `Phone 2 files 1.5 MB`, Accept, Decline | A request is waiting for your answer |
| glyph `...` | Receiving: `Phone` | Receiving |
| glyph | Received: `+2 Phone` | 2 files received (shown for 10 minutes, or until you open the window) |
| glyph | Received: `Message: Phone` | A text message arrived; open the window to read it |
| dimmed glyph `off` | Off | The receiver is not running |

## If the tablet does not show up

- Check that both devices are on the same network.
- Phone hotspots sometimes block discovery. omarkable also scans the local network and tries devices it has paired with before, so wait a few seconds.
- Send by address instead: `omarkable-localsend send --to <IP address> <file>`. That always works when the network does.
- A send from the tablet stops with "PIN required": turn off the PIN setting in the receiving device's LocalSend.

## Over the USB cable

With the tablet on the cable, a computer reaches it at `10.11.99.1`. LocalSend on the computer can send to that address, and the tablet can send back to the computer's USB address.

## Privacy and safety

- Nothing from an unknown device is saved until you press Y or P.
- Transfers are encrypted with TLS. The first contact with a device is trust on first use, so on a public network check the sender's name before you accept.
- The receiver runs as your user, not as root, and writes only to `~/Downloads`.

## Status

Tested on a Paper Pro in light mode: round trips with a computer over Wi-Fi and over USB, and sending from the tablet to the official LocalSend app on macOS, with the files checked byte for byte each time. Sending from the LocalSend app to the tablet uses the same protocol; a full test of that direction is still to be done. In full mode the receiver runs and shows in the bar; transfers there are not tested yet.

How it is built: [docs/localsend.md](../localsend.md).
