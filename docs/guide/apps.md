# Apps

omarkable installs a small set of apps that suit a 2 GB e-ink tablet: terminal apps first, one browser, and two pen apps. Most open from the app grid (Super+Space). The rest run in a terminal (Super+Return).

## In the app grid

| Tile | App | What it is for | Shortcut |
| --- | --- | --- | --- |
| Terminal | foot | The terminal. Fast on e-ink because it draws without a GPU. | Super+Return |
| Omawrite | Omawrite | Omarchy's Markdown writing app, black on white. | |
| KOReader | KOReader | Books and PDFs (EPUB, PDF, CBZ, DjVu, FB2, MOBI), built for e-ink. Tap with the pen to turn pages. Hold your finger or the pen on a word to see its definition (English Wiktionary and WordNet, downloaded at the first start online). | |
| Xournal++ | Xournal++ | Handwritten notes with pressure and the eraser end, and PDF annotation. | |
| Brave | Brave | The web browser, for sign-ins and sites that need JavaScript. | Super+Shift+B |
| Files | Folio, else yazi | Omarchy's own file manager (Folio) when it is installed; otherwise yazi, a file manager in the terminal. | Super+Shift+F |
| Mail | aerc | Email in the terminal: IMAP, SMTP, JMAP, with Neovim to write. | |
| LocalSend | LocalSend | Send and receive files with phones and computers. See [LocalSend](localsend.md). | Super+Shift+S |
| Settings | omarkable Settings | General (style, shortcuts, hand, PIN, power menu), Display & power (refresh level, color, rotation, interface size, power profile, auto-sleep, front light), Network (Wi-Fi, Wake on LAN, Printers), Bluetooth, USB and Update (omarkable's and Omarchy's updates). See [Getting started](getting-started.md#6-settings). | Super+Ctrl+Escape |
| About this tablet | fastfetch | The tablet's hardware and software at a glance. Any key closes it. | |
| btop++ | btop | What is using memory and CPU. Open it when you need it and close it after: its live graphs keep the screen busy. | |
| Neovim | Neovim with LazyVim | Omarchy's editor setup, with animations off for e-ink. | Super+Shift+N |
| reMarkable | omarkable-rmsync | Your reMarkable cloud: pair once with the one-time code from my.remarkable.com, then your notebooks and documents come to `~/reMarkable` as PDFs (one way, new and changed ones only); upload PDFs and EPUBs back, and write on a notebook in Xournal++ (new strokes and pages are added, nothing is erased, a backup comes first). The tile shows a cloud. See [reMarkable sync](remarkable-sync.md). | |
| Papers | papers | Omarchy's document viewer for PDF, DjVu and comic books; KOReader stays the reader for EPUB and long PDFs. In progress: not tried on the panel yet. | |
| Signal | gurk | Signal messages in the terminal, at the bar's text size. The first start links the tablet to Signal on your phone: gurk asks a name and a passphrase, then shows a QR code; on the phone open Signal > Settings > Linked devices > Link new device and scan it. See [Signal and WhatsApp](#signal-and-whatsapp). | |
| WhatsApp | WhatsApp Web in Brave | WhatsApp in its own Brave window. The first start shows a QR code; on the phone open WhatsApp > Settings > Linked devices > Link a device and scan it. | |
| Discord (opt-in) | discordo | Discord in the terminal, black on white. Not installed unless you ask for it: third-party clients are against Discord's terms. See [Discord (opt-in)](#discord-opt-in). | |
| DOOM | Chocolate Doom | Of course it runs Doom: the original shareware episode, Knee-Deep in the Dead, full screen. The tile shows a skull. See [DOOM](#doom). | |

The grid shows any other installed app with a desktop entry after these, sorted by name.

## Pictures and music

- **Pictures**: a photo opens in Omarchy's Media Viewer (omaview) from Files or a terminal (`omaview open photo.heic`). The Media Viewer tile first shows the file chooser (it starts in Pictures); the viewer then opens with the pictures or videos you picked, in front. File choosers float, centered, in front of the app that asked for them. iPhone photos (HEIC) open too. In a terminal, `chafa photo.heic` draws the picture right in the window.
- **Music**: the Music tile (or Super+Shift+Alt+M) opens cliamp, Omarchy's music player in the terminal; a song opened in Files starts playing in it. Press `o` to browse folders, `?` for its keys. The tablet has no speaker: sound goes to Bluetooth headphones in full mode (docs/guide/bluetooth.md).
- **Radio**: the Radio Atlas tile in the app grid (or Omarchy menu > Trigger > Radio Atlas) opens Radio Atlas (full mode), live radio from around the world; its globe is on the bar only while Radio Atlas is open or a station plays, and a tap on it opens Radio Atlas too: drag the globe, tap a station's dot or a country, or use the shuffle button for a random station; the player at the bottom pauses and stops it. Sound goes to Bluetooth headphones. Tested on a tablet on 2026-12-27 (open, a random station, stop); a flick of the globe coasts for a moment, which the panel draws as a short burst of fast updates.

## In the terminal

| Command | What it is for |
| --- | --- |
| `tmux` | Several shells in one window, with Omarchy's keys and a black on white status line (the current window in the theme's accent). Super+Alt+Return opens a terminal with tmux. |
| `lazygit` | Git in a friendly terminal UI. |
| `zk` | Plain Markdown notes in `~/notes`, with daily notes, links and tags. The same files open in Omawrite and Neovim. |
| `claude` | Claude Code, the AI coding agent. |
| `codex` | Codex, the AI coding agent. |
| `op` | The 1Password CLI: `op read` for secrets, `op item get <item> --otp` for 2FA codes. |
| `tailscale up` | Tailscale VPN. Shows a QR code to sign in with your phone. See [Tailscale](tailscale.md). |
| `w3m` | A text web browser. |
| `fastfetch` | The About screen in any terminal. |
| `gh` | The GitHub CLI. |

Everyday tools are there too: `fzf`, `rg` (ripgrep), `fd`, `eza`, `zoxide`, `bat`, `jq`, `tldr`, `git`, `starship`, `gum`.

## Where files go

| Folder | What lands there |
| --- | --- |
| `~/Downloads` | Files received with LocalSend |
| `~/Documents/Books` | KOReader's books, starting with eight public-domain classics from Standard Ebooks and the King James Bible; more come from KOReader's OPDS catalog (Standard Ebooks is in its list) |
| `~/notes` | zk notes |
| `~/Pictures` | Screenshots (Super+Ctrl+Alt+C) |
| `~/Drive` | The USB drive's files (Settings > USB > Drive lets a Mac or PC copy files onto the tablet over the cable; full mode, see [USB modes](usb.md)) |
| `~/reMarkable` | Your reMarkable library, from [reMarkable sync](remarkable-sync.md) |

## Tips for a 2 GB tablet

- Open one browser at a time, and close it when you are done. Brave uses about 400 MB with one page.
- The terminal apps use 10 to 45 MB each, so a few tiled terminals cost little.
- btop++ shows what is using memory.
- Neovim in full mode: the tablet fetches LazyVim's plugins once in the background at the first start with Wi-Fi (a few minutes), so Neovim opens ready, also offline later.

## Installing more

omarkable is Arch Linux ARM, so `pacman` installs more software. The touch way: Omarchy menu > Install > Package opens a terminal with every package in a searchable list; type part of a name, then Return (Tab marks more than one). Omarchy menu > Remove > Package works the same way for what you installed. In a terminal:

```
sudo pacman -S <package>
```

Once you have set a PIN, sudo asks for it (or the passphrase); without a PIN it does not ask. Expected: pacman lists the packages, asks to confirm, and installs. Pick packages built for aarch64 that work without a GPU.

The default set already has Brave (the one browser omarkable ships) and 1Password, the app and its CLI, both from upstream Omarchy's own aarch64 packages.

Brave opens with the 1Password extension already installed: omarkable downloads it from the Chrome Web Store when it installs the apps, checks its signatures the way Brave does, and Brave adds it from that local copy in a few seconds the first time it starts, instead of a long download on the tablet. It is an ordinary extension: you can remove it in Brave's Extensions page, and it stays removed. If you had already added it yourself, your Brave is left as it is.

Brave is set up the way Omarchy's own browser installer sets it up: its colors follow the theme (white with omarkable's themes), the Copy URL and yt-dlp extensions are loaded, and the flags live in `~/.config/brave-flags.conf` (one flag per line; omarkable's lines there keep it off the GPU). Details: [Packages, Browser](../packages.md#browser).

Details on every package, with sizes and memory use: [Packages](../packages.md).

## Full mode has the same apps

Full mode's system lives in one 4 GiB slot, so the large apps (Brave, 1Password, Codex, Claude Code, the compiler, KOReader, Signal, reMarkable sync, and the GitHub CLI, 1Password CLI, Tailscale, lazygit and yazi programs) live on the reMarkable's encrypted data partition, next to your home, and appear at their usual paths. You install and update them with `pacman` as usual. Details: [Storage](../storage.md), section 11.

## VPN

Tailscale is the VPN Omarchy offers, and omarkable's: turn it on from the bar's Tailscale item or with `tailscale up`, and sign in by scanning the QR code it shows with your phone. In full mode on omarkable's kernel it runs on the kernel's TUN device; with reMarkable's kernel, and in light mode, in userspace mode with a proxy on `localhost:1055`. Steps and limits: [Tailscale](tailscale.md).

Kernel WireGuard and OpenVPN need a TUN device or WireGuard in the kernel. omarkable's own kernel, which full mode runs by default, has both ([Full mode](../full-mode.md), section 14); neither has been tried yet.

## Signal and WhatsApp

Both link to the account on your phone as an extra device, the same way Signal Desktop and WhatsApp Web do; your phone keeps working as before.

- Signal runs in gurk, a Signal client for the terminal. Its first start opens a full-screen window, white on black, so the QR code shows dark on white for the phone's camera. Ctrl+C cancels; nothing is linked until the phone scans the code. The passphrase encrypts the messages kept on the tablet. There are no calls.
- WhatsApp is WhatsApp Web, so it needs Wi-Fi, and it stays linked while you use it at least every two weeks (WhatsApp's own rule for linked devices).
- Memory: WhatsApp in Brave takes about 380 MB while it is open, so close it when you are done; Signal in gurk takes about 30 MB. Details: [Signal and WhatsApp](../messaging.md).

To link Signal:

1. Tap the **Signal** tile in the app grid.
2. Type a name for this device (only shown on the tablet) and a passphrase, then press Return.
3. On your phone, open Signal > Settings > Linked devices > Link new device, and scan the QR code on the tablet.
4. Expected: your chats appear in gurk. Next time the tile opens gurk straight away, at the bar's text size.

To link WhatsApp:

1. Tap the **WhatsApp** tile. A Brave window opens with WhatsApp Web's QR code.
2. On your phone, open WhatsApp > Settings > Linked devices > Link a device, and scan it.
3. Expected: your chats appear. Close the window when you are done to give the memory back.

Linking with a real phone has not been tested yet: the QR screens are tested on the tablet in full mode, the scan is your step.

## Discord (opt-in)

Discord runs in discordo, a Discord client for the terminal. **Using a third-party client is against Discord's Terms of Service, and Discord can limit or ban an account that uses one.** That is why omarkable does not install it by itself; if you want it, install it yourself and accept that risk (an account you can afford to lose is the careful choice).

1. Open a terminal (Super+Return) and run `sudo OMK_APPS_DISCORD=1 bash /usr/local/share/omarkable/apps/discord/install.sh`.
2. Tap the **Discord** tile in the app grid. The first start shows the terms warning; press Return to go on.
3. Press Ctrl+L to open the QR tab. On your phone, open the Discord app > Settings > Scan QR Code, scan the code on the tablet and confirm.
4. Expected: your servers and direct messages appear. It is silent and draws no images; about 25 MB of memory at the login screen.

To remove it: `sudo bash /usr/local/share/omarkable/apps/discord/install.sh --remove`. Details: [Signal, WhatsApp and Discord](../messaging.md#discord-discordo-opt-in).

## DOOM

Every computer worth the name runs the original Doom, and so does this one. The DOOM tile starts id Software's shareware episode (Episode 1, Knee-Deep in the Dead: DOOM1.WAD v1.9, nine levels) in Chocolate Doom, the source port that plays and looks like the 1993 game.

| Key on the Type Folio | Does |
| --- | --- |
| Arrow keys | walk forward and back, turn |
| A and D | step left and right |
| Ctrl | fire |
| Space | open doors, flip switches |
| Shift (held) | run |
| Alt (held) with the left and right arrows | step sideways |
| 1 to 7 | pick a weapon |
| Return, Esc | the menu: Esc opens it, Return picks; Esc then Quit Game (Y) leaves |

How it is set up for e-ink:

- The panel switches to its fastest refresh while the game runs: every frame is drawn at once in black and white, with no cleanup passes in between. When you quit, your refresh setting comes back and the screen gets one full refresh to clear the ghosting.
- The game draws its original 320 x 200 picture and scales it up to the whole screen with the CPU, pixel for pixel (no smoothing).
- The panel shows about 4 frames per second while you walk (3.8 measured), in black and white; the game uses about 1.6 of the four CPU cores while it runs.
- It stays black and white rather than a color app like About this tablet: the panel draws color only in its slow passes (about 2 s each, and nothing else is drawn while one runs), which the fast refresh never starts, so color would only slow the game down.
- Sound is muted: the tablet has no speaker. With Bluetooth headphones connected, turn Sound Volume up in the game's Options menu.
- No mouse: a finger or the pen on the screen does nothing in the game.
- Saved games and your settings live in `~/.local/share/chocolate-doom/`. The first start copies omarkable's defaults there; what you change in the game's menus is kept.

Where it comes from: the installer downloads both parts at install time, checks them against pinned SHA-256 sums and never takes them from this repository.

- **Chocolate Doom 3.1.1** (chocolate-doom.org, GPL-2.0-or-later): omarkable builds it from upstream's release source with `apps/doom/build.sh` (Arch Linux ARM packages neither Chocolate Doom nor Crispy Doom) and publishes the binary with that source on its release `chocolate-doom-3.1.1`. The build gives the same bytes in any build folder, so anyone can rebuild and compare.
- **DOOM1.WAD v1.9, the shareware episode** (Copyright 1993-1995 id Software): unmodified, from Debian's `doom-wad-shareware` package (deb.debian.org, or the same file on snapshot.debian.org). id Software made the shareware version to be passed on: its own installer says "SHAREWARE VERSION. PLEASE DISTRIBUTE!!!", its license lets you "make copies of the Software to give to other persons" as long as nobody is charged for it, and John Carmack confirmed to Debian in 1999 that "The DOOM shareware wad is freely distributable." The license text comes with the game: `/usr/local/share/games/doom/doom1.wad.copyright`. id asks that the shareware levels not be modified; omarkable does not.

Size: about 7 MB on the system slot (Chocolate Doom 0.9 MB, the WAD 4 MB, SDL2_mixer with libxmp and opusfile 1.4 MB; SDL2 and SDL3 were already there) and 32 KB in your home on the data partition (settings and saved games).

Tried on a tablet (2026-12-26, full mode, Interface size Medium): installed with the WAD downloaded from Debian and checked; started from workspace 7 full screen (app id `org.omarkable.doom`, the panel on the fast policy); the title screen, then Return four times into E1M1 on Hurt me plenty; walking forward into the hangar, turning, Space and two pistol shots (ammo 50 to 48) with injected keys; quit with F10 and Y, the refresh policy as it was and a full refresh. The keys reached no door in that run: the first door is not straight ahead of the start.

DOOM is a trademark of id Software. omarkable is not affiliated with id Software or the Chocolate Doom project. To remove it: `sudo bash /usr/local/share/omarkable/apps/doom/install.sh --remove`.

## Mail with aerc

aerc opens an account wizard on the first start. For Gmail, the simplest way is an app password: turn on 2-Step Verification in your Google account, create an app password, and give aerc that password. aerc can read passwords from 1Password with `op read`. More options: [Packages](../packages.md), "Mail: aerc".
