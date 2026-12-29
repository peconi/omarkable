# USB modes

What the tablet shows a computer on the USB-C cable. Normally the cable is a network link (SSH, LocalSend, the installer). In full mode, Settings can turn it into a USB drive for a while, so a Mac or PC can copy files onto the tablet or read your reMarkable files, and then it turns back by itself.

> [!IMPORTANT]
> The two drive modes need full mode on omarkable's own kernel (release v6.12.49-omk3 or later, the default for new installs), which has the USB drive function. On reMarkable's kernel Settings shows only Network, grayed out, with the reason. On the test tablet a Mac mounted the drive, wrote to it, and the tablet went back to Network by itself after 120 seconds; Keep and reMarkable files worked with an earlier test build. A Windows or Linux computer has not been tried yet. Change size, Remove drive, Open folder and the 8 GB exFAT drive on the data partition are new: The move to the data partition, Change size and its rules ran on the test tablet from a terminal ([USB](../usb.md) section 6.1); on 2026-12-29 the Settings buttons (Drive, Open folder) ran on the test tablet's panel and a Mac read and wrote the 8 GB exFAT drive ([USB](../usb.md) section 6.2).

## The three modes

Open Settings (the gear in the bar), tab **USB**. A short note at the top says what Drive, Drive size and Keep do; the modes are in the **Mode** row:

| Mode | What the computer sees | On the tablet |
| --- | --- | --- |
| Network (default) | a network link to the tablet at 10.11.99.1 | SSH, LocalSend and the installer work over the cable |
| Drive | a USB drive named `PAPERPRO` it can read and write (exFAT) | the same files are in `~/Drive` once you are back in Network mode |
| reMarkable files | a read-only USB drive with your reMarkable library | a copy of `~/reMarkable` (what the [reMarkable sync](remarkable-sync.md) app keeps), made when you switch and dropped when you switch back |

Light mode has no USB modes: there the cable belongs to the reMarkable OS's own network link, and the row shows why.

## Copy files onto the tablet

1. Open Settings > USB and tap **Drive**. The first time, the **Drive size** row has 8 GB picked for you (less when the tablet has little free space); tap another size first if you want one.
2. Expected: the computer shows a new drive, `PAPERPRO` (on a Mac, click Allow first: see "On a Mac"). Settings shows **Keep** and "Back to Network at ... unless you tap Keep".
3. If you are at the tablet, tap **Keep** within 120 seconds. If nobody taps Keep, the tablet goes back to Network by itself after 120 seconds, so someone who was connected over the cable gets the link back without touching the tablet.
4. Copy your files onto the drive on the computer.
5. Eject the drive on the computer first, then tap **Network** on the tablet.
6. Expected: the files are in `~/Drive` on the tablet. **Open folder** in the Drive size row opens that folder in the file manager.

**reMarkable files** works the same way, read-only: the computer can copy your notebooks (as PDFs), PDFs and books off the tablet but cannot change them.

It needs your library on the tablet first. Until then Settings > USB says "Your reMarkable library is not on this tablet yet. Sync it first." with a **Sync now** button: it opens the reMarkable window, which syncs and shows the progress (and asks for a one-time code first if the tablet is not paired yet). After pairing, and after a reinstall that kept your pairing, the first sync starts by itself; **Sync reMarkable library** (Daily or Off) in the same tab keeps it current ([reMarkable sync](remarkable-sync.md)).

## Change the drive's size

In Network mode the **Drive size** row shows the drive's size and how many files it holds, with **Change size**, **Remove drive** and **Open folder**.

1. Tap **Change size**. Expected: the sizes (1 GB, 4 GB, 8 GB, 16 GB) with the drive's own size marked, and how much fits.
2. Tap a larger size. Expected: a note that says what happens and a **Grow to ...** button. Tap it. The tablet makes a new drive of that size, copies your files into it, checks every file (the same files, the same contents), and only then deletes the old drive.
3. A smaller size works the same way (**Shrink to ...**), but only when your files fit in it. If they do not, the note says how much your files use and asks you to remove or move some files in `~/Drive` first.

If anything goes wrong on the way, the drive keeps its old size and its files.

## Remove the drive

Tap **Remove drive**. Expected: a note that says how many files the drive holds and that they cannot be recovered, and a button **Delete the drive and N files**. Nothing is deleted until you tap that second button; **Cancel** goes back.

## On a Mac

The first time, the Mac asks whether to allow the new accessory ("Allow accessory to connect?"; System Settings > Privacy & Security > Allow accessories to connect). The drive does not appear until you click Allow. On the test tablet the Mac showed `PAPERPRO` about 2 seconds after Allow, read and wrote it, and ejected it cleanly.

## Good to know

- A restart always comes back in Network mode.
- There is no "phone style" (MTP) mode on purpose: Macs cannot open it without extra software.
- Space: the drive lives on the reMarkable's large data partition (where full mode keeps your home and the large apps), and 2 GB of it always stay free. Sizes that do not fit are grayed out.
- The drive takes its whole size on the tablet from the start, so a computer filling it can never run the tablet out of space halfway through a copy and leave a broken drive.
- The drive is exFAT, so single files can be larger than 4 GB; Macs, Windows and Linux read and write it.
- A drive from an older omarkable (FAT, in the system slot) moves to the data partition by itself at the next start or the next switch to Network: it becomes an 8 GB exFAT drive (or the next size up from its own) with the same files, checked before the old one is deleted.
- From a terminal: `omarkable-usbmode tui` (the same choices as Settings, and the folder in yazi), or `omarkable-usbmode status`, `drive` (first time `drive --size 4096`), `files`, `keep`, `network`, `drive-resize 16384` (a smaller size needs `--yes`), `drive-remove --yes`.
- Details, and what a USB stick, a YubiKey or a USB network adapter would need: [USB](../usb.md).
