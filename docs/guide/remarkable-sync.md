# reMarkable sync

Your reMarkable notebooks, PDFs and books, on omarkable. The **reMarkable** app pairs with your reMarkable account the way reMarkable's own desktop app does, then copies your library to the tablet as PDFs you can open in any app. It can also write on a notebook: you add a page or new strokes in the pen app, and they appear in the reMarkable software after its next sync.

> [!IMPORTANT]
> In progress. Pairing, syncing, uploading and writing new pages and strokes were done with a real account on a tablet in full mode, from a terminal. Not tried on a tablet yet: the app grid tile and its window, light mode, saving in the pen app and writing it back, and the reMarkable software opening a notebook that omarkable wrote on. reMarkable does not support third-party tools and takes no responsibility for data loss through them; omarkable backs up every notebook before it writes (see "Undo" below).

## What you need

- Wi-Fi on the tablet.
- Your reMarkable account and a phone or computer to log in at my.remarkable.com.
- One free device slot in the account: omarkable shows up there as one more device, like a desktop app.

## 1. Pair (once)

1. Open **reMarkable** in the app grid (the cloud tile; Super+Space). Or open a terminal (Super+Return) and run `omarkable-rmsync pair`.
2. On your phone or computer, open https://my.remarkable.com/device/desktop/connect and log in. It shows an 8-letter one-time code. It works once, within a few minutes.
3. Type the code on the tablet and press Return.
4. Expected: `paired: the device token is in /home/omk/.config/omarkable/rmsync/rmapi.conf (mode 0600)`. The first contact then reads the list of your documents once, which takes about a second per document (a few minutes for a hundred); the window says so while it waits.
5. Then the first sync starts by itself: in the window you see it document by document; after `omarkable-rmsync pair` in a terminal it runs in the background (nothing to watch; `omarkable-rmsync status` shows when it is done, and a notification appears only if it fails).

## 2. Sync

Your library comes to the tablet by itself: the first sync right after pairing, and after that a quiet sync once a day (see [Automatic sync](#automatic-sync)). To sync now:

1. In the window press **Ctrl+S**; or tap **Sync now** in Settings > USB (it opens the reMarkable window, syncs with its progress, then shows your library); or run `omarkable-rmsync sync` in a terminal.
2. Expected: one line per new or changed document, each with its number (`[3/98]`), then a summary ending in `0 failed`. Your library is now in `~/reMarkable/`, in the same folders as in the reMarkable software.

What you get in `~/reMarkable/`:

- a notebook as `Name.pdf`, every page drawn;
- a PDF or EPUB as the original file, plus `Name.ink.pdf` with the pages you wrote on;
- `.rmsync-removed/`: a file you changed on omarkable whose document was then deleted or replaced in the cloud. Nothing you changed is ever deleted silently.

Sync goes one way, from the cloud to omarkable, and only fetches what changed. It runs at most every 5 minutes; `omarkable-rmsync sync --force` syncs now, `--dry-run` shows what it would do. On the test tablet the first sync of about 100 documents took 9 minutes; a sync with nothing new took about 2 seconds.

### Automatic sync

Settings > USB > **Sync reMarkable library**: **Daily** (the default) or **Off**. From a terminal: `omarkable-rmsync auto on`, `auto off`, `auto` (shows the setting).

- Daily syncs once a day, and when the tablet starts if the last sync is older than a day. It waits while the tablet is offline or on battery below 20 percent (charging is fine), runs at the lowest priority, shows nothing when it works and one notification when it fails. Its log: `~/.local/state/omarkable/rmsync/background.log`.
- After a reinstall that kept your pairing, the first session syncs your library by itself, a minute and a half after it starts, unless you chose Off.
- It only downloads. Nothing on your reMarkable or in the reMarkable cloud changes.
- The daily timer needs full mode; light mode syncs at the start of each session.

## 3. Open and upload

- In the window, pick a document and press **Return**: PDFs open in the PDF app.
- **Ctrl+U** uploads a PDF or EPUB from `~/Downloads` as a new document. From a terminal: `omarkable-rmsync put file.pdf` (or `put file.pdf Folder`). A name that already exists is refused, never overwritten.
- **Esc** closes the window.

## 4. Write on a notebook

1. In the window, pick a notebook and press **Ctrl+E**. Or run `omarkable-rmsync open --write`, which lists notebooks only.
2. Type a page number, press Return for the last page, or type `n` for a new page.
3. Xournal++ opens with that page's writing as the background. Write with the pen.
4. Save (Ctrl+S) and close Xournal++. omarkable asks before it writes anything back.
5. Expected: your new strokes are added to that page as a new layer named `omarkable` (with `n`, on a new page at the end). Sync the reMarkable software to see them there.

The rules that keep your notebooks safe:

- omarkable only adds: a new page, or a new layer of strokes. It never erases or changes strokes that are already there.
- Before every write it saves a full copy of the notebook on omarkable.
- If the notebook changed in the cloud since you opened the page (you wrote on it in the reMarkable software meanwhile), the write stops with "nothing was overwritten". Your page stays saved on omarkable: when the page opened, omarkable printed a line `omarkable-rmsync write-back <folder>`; run that line with `--rebase` added to put your strokes on top of the newer version.
- Notebooks only: not the pages of PDFs or EPUBs, and not pages last written before reMarkable OS 3.0. Ctrl+E on a PDF or EPUB says so at once.

## When the network is slow or does not answer

- Syncing, uploading and writing need the internet; reading the copy on the tablet does not.
- When reMarkable's cloud does not answer, omarkable waits and tries again by itself (after 5, 15 and 30 seconds) and shows each try.
- When it still cannot get through, it says what it found, in plain words: no network connection, the network's name server (DNS) not answering, the cloud's address not accepting connections (a network that needs a sign-in page first, as in hotels and trains, often does that: open the browser once), or IPv6 broken on that network.
- On a network whose IPv6 does not work (some phone hotspots), writing on a notebook uses IPv4 and waits at most 10 seconds per address, and at most 20 seconds for a name server that does not answer.

Rename, move and folders work from a terminal: `omarkable-rmsync rename "/Folder/Name" "New name"`, `move "/Folder/Name" /Other`, `mkdir /New`.

## 5. Undo

- Undo a write: `omarkable-rmsync backups` lists the copies saved before each write. `omarkable-rmsync restore BACKUP` puts the notebook back the way that copy has it. If the notebook changed again after that write, restore refuses; `--force` restores anyway and drops those later changes too.
- Stop syncing: `omarkable-rmsync unpair`, then remove the device omarkable added under Device management at my.remarkable.com (it is listed as a Linux desktop app).
- `omarkable-rmsync status` shows whether the tablet is paired, when it last synced, how big the copy is and whether the automatic sync is on.

## Good to know

- The pairing token stays on the tablet, readable only by you (`~/.config/omarkable/rmsync/`). Never post that folder in a bug report.
- The copy takes space: on the test tablet 98 documents came to about 310 MB in `~/reMarkable/` plus a similar amount of cache. In full mode the system slot is small, so watch the free space.
- How it works, its limits and the account terms: [reMarkable sync](../rmsync.md).
