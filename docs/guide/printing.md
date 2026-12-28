# Printing

How to print from the tablet to a printer on your network. omarkable sets printing up the way Omarchy does: CUPS (the print server), Avahi (finds printers on the network) and Print Settings, Omarchy's printer app. Printers that speak IPP Everywhere or AirPrint, which covers most network printers sold in the last ten years, need no driver and no setup: they show up in every app's Print dialog by themselves.

Full mode only. Light mode runs inside the reMarkable software, which runs none of omarkable's background services, so its Settings shows the Printers row grayed out with "Needs full mode".

Status: tested on the tablet in full mode on 2026-12-25 without printing on paper: the tablet found the two network printers it was tested with, both appeared in Papers' Print dialog, Print Settings listed them, and a test page went through the whole driverless path to a test printer that saves the job as a file. A page on a real printer has not been printed yet.

## Print a document

1. Join the Wi-Fi network your printer is on (Settings > Network, [Network](network.md)).
2. In the app, open its Print dialog: **Ctrl+P**, or the app's menu (Print...).
3. Tap your printer in the list. Expected: printers on your network are listed by name, next to **Print to File**. The first time, the list can take a few seconds to fill.
4. Pick pages and copies, then tap **Print**.

**Print to File** in the same dialog saves a PDF instead of printing, for sending by LocalSend or mail.

## Settings > Network > Printers

The **Printers** row tells you how many printers the tablet sees ("2 printers found"). **Open** starts Print Settings, where you can:

- add a printer as a permanent queue (Add, then the printer under Network Printer), set the default printer, or rename one;
- print a test page, see and cancel jobs, set paper size and two-sided printing as the defaults.

You do not need Print Settings to print: a driverless printer works from the Print dialog without being added.

## If your printer does not show up

- Check that the tablet and the printer are on the same network, and that the printer is on and awake.
- In a terminal, `lpstat -e` lists every printer CUPS sees, and `avahi-browse -rt _ipp._tcp` lists the printers that announce themselves on the network. A printer in the second list but not the first is not driverless; omarkable ships no vendor drivers.
- A printer on another network (behind a router, over a VPN) does not announce itself: add it in Print Settings with **Enter URI** and its address, for example `ipp://printer.example/ipp/print`.
- Older printers that need a vendor driver (no IPP Everywhere or AirPrint) are not supported.

## What is set up (for the curious)

- Packages: `cups`, `cups-filters`, `ghostscript`, `avahi`, `nss-mdns`, `cups-pk-helper` and `system-config-printer`, upstream Omarchy's printing set, about 93 MiB on the system slot.
- CUPS is not started at boot: it starts the first time something prints or asks for printers (socket activation). Avahi runs all the time (about 5 MiB); it also gives the tablet its network name, `omarkable.local`.
- Print Settings changes printers through `cups-pk-helper`, which a rule lets the tablet's user do without a password. CUPS itself keeps Omarchy's stricter policy: the user is not a CUPS administrator.
- No automatic permanent queues (`cups-browsed`) and no CUPS-PDF printer: Omarchy removed both. Driverless printers appear as temporary queues instead, and the Print dialog has its own Print to File.

Details for developers: `apps/printing/` and [rootfs](../rootfs.md), section "Booted mode".
