# reMarkable sync: the reMarkable cloud on omarkable

Owner: rmsync. Files: `apps/rmsync/` (`install.sh`, `bin/omarkable-rmsync`, `org.omarkable.rmsync.desktop`, `requirements*.txt`, `tests/`). Researched, built and tested on 2026-12-25 against a local rmfakecloud and then against a real account (sections 10a and 10b).

## Summary

`omarkable-rmsync` pairs omarkable with a reMarkable account the same way reMarkable's desktop app and its browser extension add a device: you open my.remarkable.com, get a one-time code, and type it in. After that it mirrors the cloud to `~/reMarkable/` with every notebook drawn to PDF, uploads PDFs and EPUBs, writes new notebooks in the tablet's own v6 page format, and writes to existing notebooks in place: a new page, strokes on a page as a new layer (from omarkable's pen app, Xournal++), a new name, another folder.
The cloud protocol is spoken by **rmapi** (github.com/ddvk/rmapi, AGPL-3.0, Go), the most used and longest maintained client. It is a separate program that `install.sh` downloads at a pinned version with a SHA-256 check; omarkable never vendors, links or modifies it, it only runs it. In-place writes are the exception: rmapi would overwrite a concurrent change (section 6), so `omarkable-rmsync` speaks those few requests itself. Pages are read and written with **rmscene** and drawn with **rmc** (both MIT, Python), in a hash-pinned venv.
"Written to" means adding (new uploads, new notebooks) and, since 0.2.0, editing in place under strict rules: every file of the document is backed up first, the write stops instead of overwriting when the document changed in the cloud meanwhile, it only ever adds pages and layers (never rewrites a stroke that is there), and the cloud's copy is read back byte for byte (section 6).
Status: VERIFIED end to end against rmfakecloud 0.0.34 in an Arch Linux root (section 9), and against a real reMarkable account on the Paper Pro in full mode (section 10a, 2026-12-25): paired, 98 documents mirrored, a new notebook uploaded and shown by reMarkable's web app. In-place writes: VERIFIED against rmfakecloud (section 9a) and on the real account, on the one notebook omarkable made (section 10b: a page and a stroke layer added, read back byte for byte, everything else untouched).

Labels: VERIFIED (code) means read in the named source at the named version; VERIFIED (test) means we ran it; SOURCE CLAIM means a project or vendor says so and we did not test it; UNKNOWN means nobody we found has measured it.

## 1. Using it

1. Open **reMarkable** in the app grid (Super+Space). The first time, it asks for a one-time code.
2. On a phone or computer, open https://my.remarkable.com/device/desktop/connect, log in, and type the 8-letter code it shows into the terminal. The code works once, within a few minutes. The first contact then downloads the account's index once, which takes about a second per document (a few minutes for a hundred); the terminal says so while it waits.
3. The window then lists the mirror. Keys: Enter opens a document (PDFs open in the default PDF app), ctrl-e writes on the selected notebook in the pen app (it asks for a page number, Enter for the last page, n for a new page), ctrl-s syncs, ctrl-r downloads the selected document again, ctrl-u uploads a PDF or EPUB from `~/Downloads`, Esc closes. The entry's second action, **Write on a notebook** (`omarkable-rmsync open --write`), lists only notebooks and Enter goes straight to the pen app. The window is black on white like the rest of the desktop in any terminal: the TUI sets the terminal's default colors (OSC 10 and 11) before its first line and gives the terminal its own back when it ends (`OMK_RMSYNC_LIGHT=0` leaves them alone).

The same from a terminal:

| Command | What it does |
| --- | --- |
| `omarkable-rmsync pair` | pair (asks for the code; `--code CODE` to pass it, `--host URL` for a self-hosted cloud) |
| `omarkable-rmsync sync` | mirror the cloud to `~/reMarkable/` (one way, incremental, at most every 5 minutes; `--force`, `--dry-run`) |
| `omarkable-rmsync ls [/Folder]` | list a cloud folder (`--json` for scripts) |
| `omarkable-rmsync get "/Folder/Name"` | download one document and draw it to PDF (`--svg` keeps the pages as SVG too, `--out DIR`) |
| `omarkable-rmsync put file.pdf [Folder]` | upload a PDF, EPUB or `.rmdoc` as a new document; an existing name is refused, never overwritten |
| `omarkable-rmsync new "Name" [--strokes s.json]` | write a new notebook in the v6 format and upload it |
| `omarkable-rmsync edit "/Folder/Name" [--page N \| --new-page]` | open a notebook page in the pen app (Xournal++) with the page's ink as its background; save and close, and the new strokes are written back as a new layer (asks first; `--yes`, `--no-wait`, `--app CMD`) |
| `omarkable-rmsync write-back SESSION` | write a saved pen-app page back later (`--yes`; `--rebase` when the notebook changed since the page was opened) |
| `omarkable-rmsync append-page DOC [--strokes s.json]` | add a page at the end of a notebook, in place |
| `omarkable-rmsync add-layer DOC --page N --strokes s.json` | add strokes to a page as a new layer named `omarkable`, in place |
| `omarkable-rmsync rename DOC "New name"`, `move DOC /Folder`, `mkdir /Folder` | rename, move to a folder (`/` is the top level), make a folder |
| `omarkable-rmsync backups [ID]`, `restore BACKUP` | list the backups taken before in-place writes; put a document back the way a backup has it (refused when the document changed after that write, unless `--force`) |
| `omarkable-rmsync status` | pairing, cloud, last sync, mirror size, rmapi version |
| `omarkable-rmsync unpair` | forget the pairing here; then remove the device at my.remarkable.com too |

What lands in `~/reMarkable/` (the cloud's folders become folders):

- a notebook: `Name.pdf`, every page drawn;
- a PDF or EPUB: the original file as `Name.pdf` or `Name.epub`, plus `Name.ink.pdf` with the pages that carry pen strokes, drawn without the background;
- `.rmsync-removed/`: a file you changed locally whose document was then deleted or replaced in the cloud (never deleted silently).

The downloaded `.rmdoc` archives stay in `~/.cache/omarkable/rmsync/docs/`, the device token in `~/.config/omarkable/rmsync/rmapi.conf` (mode 0600, never printed), the sync state in `~/.local/state/omarkable/rmsync/state.json`. In-place writes keep a backup of every file of the document before each write in `~/.local/share/omarkable/rmsync/backups/<id>/<time>/` (`files/` as downloaded, `edited/` as written, `backup.json` with the root and hashes), and pen-app pages in `~/.local/share/omarkable/rmsync/edits/`; both directories are 0700 and nothing in them is deleted automatically.

## 2. How reMarkable's cloud pairs a device

The desktop app, the mobile app, the "Read on reMarkable" browser extension and third-party clients all pair the same way. VERIFIED (code: ddvk/rmapi v0.0.35 `api/auth.go`, `config/url.go`; rmfakecloud v0.0.34 `internal/app/codeconnector.go`), and SOURCE CLAIM for the parts only reMarkable's servers know.

1. The user logs in at my.remarkable.com and asks for a one-time code for a new device: `https://my.remarkable.com/device/desktop/connect` (desktop apps), `/device/browser/connect` (browser extension; rmapi's prompt links this one). The code is 8 lowercase letters. rmfakecloud makes such codes valid for 5 minutes; reMarkable's support page says only that it is one-time (SOURCE CLAIM, support.remarkable.com "Help using one-time codes").
2. The client registers itself: `POST https://webapp-prod.cloud.remarkable.engineering/token/json/2/device/new` with the JSON body `{"code": "<8 letters>", "deviceDesc": "desktop-linux", "deviceID": "<a new UUID>"}` and no authorization. The answer (text) is the **device token**, a JWT. This is the long-lived credential: it does not expire (SOURCE CLAIM, hafacc/rmapi README) and stays valid until the device is removed under Device management at my.remarkable.com. rmapi sends `deviceDesc` `desktop-linux`; the browser extension and the apps send their own descriptions, which is why each shows up as its own device in the account.
3. Before using the cloud, the client trades the device token for a **user token**: `POST .../token/json/2/user/new` with `Authorization: Bearer <device token>` and an empty body. The user token is a short-lived JWT (it carries an expiry, the account's email address and scopes such as `sync:tortoise` that select the sync protocol). rmapi keeps it and asks for a new one when it has expired or the cloud rejects it; a 401 on this call means the device was removed, and rmapi then drops the device token.
4. Every later request carries `Authorization: Bearer <user token>` to the sync host, `https://internal.cloud.remarkable.com` (the hosts rmapi v0.0.35 uses; rmfakecloud's docs list `eu.tectonic.remarkable.com` and others the official apps use).

What omarkable does with it: `omarkable-rmsync pair` checks the code's shape (8 letters) before anything leaves the tablet, then runs rmapi, which performs steps 2 and 3 and writes both tokens to `~/.config/omarkable/rmsync/rmapi.conf` (YAML, mode 0600, directory 0700). rmapi then builds its index of the account before it exits (section 5, "Time limits"); `pair` watches the token file and rmapi's output meanwhile, so a stored token counts as paired even when that first index download outlasts its limit, and a second code prompt from rmapi (it asks again when the cloud drops the new device, and on a closed input it would repeat "Code has the wrong length" for ever) stops the run at once. Both tokens are credentials and the user token contains the account's email address: they never go to the terminal or a log. rmapi prints tokens only with `RMAPI_TRACE=1`, which omarkable strips from rmapi's environment, and omarkable also blanks anything token-shaped in rmapi's output (VERIFIED (test): `test_leaked_token_is_redacted`). To revoke: `omarkable-rmsync unpair`, then remove the device at my.remarkable.com.

## 3. The sync protocol (sync 1.5, the v3 blob store)

VERIFIED (code: ddvk/rmapi v0.0.35 `api/sync15/`, `transport/`), plus what rmfakecloud answered in our tests.

- **Blobs.** Everything is a blob named by the SHA-256 of its content: `GET` and `PUT https://internal.cloud.remarkable.com/sync/v3/files/<sha256>`. Uploads carry an `rm-filename` header (the file's role, for example `<docid>.metadata` or `root.docSchema`) and `x-goog-hash: crc32c=<base64>`, a checksum header in Google Cloud Storage's format. A blob that exists already never needs uploading again, so an unchanged page costs nothing.
- **The root pointer.** `GET /sync/v4/root` answers `{"hash": "<root index hash>", "generation": N}`. Writing is a compare-and-swap: `PUT /sync/v3/root` with `{"hash": "<new root>", "generation": N, "broadcast": true}` succeeds only if the generation is still N; otherwise the client must re-read the tree and try again. `broadcast` tells the user's other devices to sync.
- **Index files (`docSchema`).** The root index lists every document; each document's index lists its files. Schema 3: a first line `3`, then one line per entry `hash:type:id:subfiles:size`, type `80000000` for a document and `0` for a file; a schema 3 index's hash is the SHA-256 of the entries' binary hashes concatenated in id order. Schema 4: a first line `4`, a summary line `0:.:<count>:<total size>`, then the entries; its hash is the SHA-256 of the index text itself. Current servers reject new schema 3 root indexes and require the entries sorted by id (`400 invalid root schema`, ddvk/rmapi issues 75 and 76, fixed in v0.0.35 on 2026-08-17).
- **A document's files.** `<id>.metadata` (JSON: `visibleName`, `parent` folder id or `""` or `trash`, `type` `DocumentType` or `CollectionType`, `lastModified`), `<id>.content` (JSON: `fileType` `notebook`, `pdf` or `epub`, page list, view settings), `<id>.pagedata` (one template name per page, older form), `<id>/<page id>.rm` (one per page with ink), `<id>.pdf` or `<id>.epub` for imported files, and thumbnails. A `.rmdoc` file is the same set in a zip, the format of reMarkable's own export and import.
- **Page list.** Firmware 3 and later keep the page list in `.content` as `cPages` (`formatVersion` 2): each page has an id, an order key `idx` (strings that sort in page order: `ba`, `bb`, ...), a template, optional `redir` (which PDF page it shows) and `deleted`, each value stamped with a CRDT timestamp such as `"1:2"`. Older files have a plain `pages` list.
- **Pages (`.rm`, v6).** A binary file that starts with `reMarkable .lines file, version=6`, then tagged blocks: an author table, the scene tree (layers as groups), and the items as CRDT sequences: strokes (tool, color, thickness, points with x, y, speed, width, direction, pressure), typed text, highlights. Paper Pro pages add RGBA colors. rmscene reads and writes it.
- **The cost of a sync.** A client that cached the tree asks only for the root when nothing changed: VERIFIED (test), one `GET /sync/v4/root` for a full `omarkable-rmsync sync` with nothing to do (section 9).
- **How a concurrent change is detected.** Two things only. (1) The root's generation: `PUT /sync/v3/root` carries the generation the writer read and the server answers `412 Precondition Failed` when the root moved since (VERIFIED (code): rmfakecloud v0.0.34 `internal/storage/fs/blobstore.go`, `currentGen != lastGen` gives `ErrorWrongGeneration`, `internal/app/handlers.go` turns it into 412; rmapi `transport/transport.go` maps 412 to `ErrWrongGeneration`). (2) Hashes: every document's entry in the root index carries the hash of its index, which changes whenever any of its files changes, so comparing a document's hash before and after says whether that document moved. The server checks nothing per document and never merges: the generation guards only the pointer (SOURCE CLAIM, hafacc/rmapi README: "It never merges: whoever writes second has to merge first").
- **What rmapi does on a 412.** It re-reads the tree and applies its operation again on top of the new state, up to 10 times (VERIFIED (code): rmapi v0.0.35 `api/sync15/apictx.go`, `Sync`). For a change to a document that another device changed meanwhile (`ReplaceDocumentFile`, `MoveEntry`), that re-applied operation replaces the other device's version of the document: right for a new document or a delete, wrong for an edit.
- **What reMarkable's own apps do.** The page format and the page list are CRDTs (sequences with author-stamped ids, last-writer-wins registers, tombstones), and every `.rm` page records a merge counter (`merges_count` in the page info block, VERIFIED (code): rmscene 0.8.0 `scene_stream.py` `PageInfoBlock`); users report edits made on two devices both arriving (SOURCE CLAIM, r/RemarkableTablet threads, 2024-2026). So the official clients merge before they write; hafacc/rmapi (MIT) implements that merge for third parties. Nobody we found documents the firmware's merge rules: UNKNOWN beyond what the format shows.

## 4. Open-source clients and libraries, judged

Activity and licenses read from GitHub and PyPI on 2026-12-25.

| Project | What | License | Activity | Protocol coverage | For omarkable |
| --- | --- | --- | --- | --- | --- |
| ddvk/rmapi | Go CLI and shell | AGPL-3.0 | v0.0.35 2026-08-19, pushed 2026-08-23, 357 stars; maintained by rmfakecloud's author | sync 1.5 read and write, schema 3 and 4, `put` PDF, EPUB, `.rmdoc`, `.rm`; incremental `mget`; `geta` draws annotations (v6 included); JSON output; static linux-arm64 binary | **chosen**: a separate program, downloaded at install time, run as a subprocess |
| juruen/rmapi | the original | AGPL-3.0 | archived 2023-12 | sync 1.5 as of 2023 | no; ddvk's fork replaced it. reMarkable's 2023 data-loss bulletin was about this generation of rmapi |
| altessa-s/rmctl | Go CLI on its own MIT libraries (rmcloud-go, rmlines-go, rmdoc-go, rmrender-go) | MIT | v1.5.2 2026-12-20; created 2026-10-31; 12 stars, one author | read, write, render (PDF, PNG, SVG), two-way mirror, `.rmdoc` pack and unpack, notebooks from Markdown; linux-arm64 builds | the MIT alternative to watch; too new to trust with an account tonight |
| hafacc/rmapi (rmapi-rs, rmapi-js 15+, rmapi-kt) | Rust core with JavaScript and Kotlin bindings | MIT | created 2026-11-26, pushed 2026-12-07, no stars yet; no CLI binaries (cargo install) | offline copy of the account that merges with the tablet's edits (page list and `.rm` items as CRDTs) | the model for in-place edits later (section 6) |
| erikbrinkman/rmapi-js | TypeScript library | MIT | archived 2026-12-01, continued as hafacc/rmapi | sync 1.5 | no (archived) |
| MaymiPR/rmapi-rs | Rust CLI | AGPL-3.0 | created 2026-12-13 | read, write, retries on 429 | no (new) |
| ddvk/rmfakecloud | self-hosted reMarkable cloud | AGPL-3.0 | v0.0.34 2026-12-17, 1,428 stars | serves sync 1.5 (schema 3 and 4), one-time codes, web UI; tablets can be pointed at it | our test cloud (a binary on a build machine, never shipped); also an option for users who want no reMarkable cloud at all |
| ricklupton/rmscene | Python library | MIT | 0.8.0 2026-04-05 | reads and **writes** v6 `.rm` (strokes, text, highlights, Paper Pro colors) | used: writes our pages, reads every page |
| ricklupton/rmc | Python CLI and library | MIT | main pushed 2026-11-22; PyPI 0.3.0 (2025-03) still requires rmscene below 0.7 | v6 to SVG, Markdown; PDF through Inkscape | used for SVG (pinned commit); PDF made with `rsvg-convert` instead of Inkscape |
| lucasrla/remarks | Python | GPL-3.0 | last push 2024-05 | annotated PDFs and Markdown from exports | no (stale, GPL) |
| subutux/rmapy, rschroll/rmcl | Python libraries | MIT | archived 2023, last push 2022 | sync 1.0 only | no (dead protocol) |
| SamMorrowDrums/remarkable-mcp | MCP server | MIT | pushed 2026-12-24, 282 stars | read, text extraction, retries 429 and 5xx | no (different job) |

Why ddvk/rmapi: it has the longest real-world use on today's protocol, it is maintained by the author of rmfakecloud (so it is tested against the same server behavior we test with), it already handles the schema 4 and sorted-root changes of 2026, it ships a static linux-arm64 binary, and its incremental tree cache keeps requests to one per run when nothing changed.
The license: omarkable is MIT. An AGPL-3.0 program may be installed beside it as a separate work, downloaded by the user's own installer from upstream's release page, unmodified, and run as a subprocess; it is never copied into this repository, linked, or changed. The installer names the source (`https://github.com/ddvk/rmapi/tree/v0.0.35`). rmscene and rmc are MIT and could even be vendored; we download them pinned instead, like every other dependency. This is not legal advice.

## 5. How omarkable-rmsync works

- **rmapi as the protocol layer.** Every cloud call is one rmapi run with omarkable's own token file (`RMAPI_CONFIG`), tree cache (`XDG_CACHE_HOME` under `~/.cache/omarkable/rmsync/`), `RMAPI_CONCURRENT=4` (rmapi's default is 20), `-ni` (never prompt, except while pairing) and, for a self-hosted cloud, `RMAPI_HOST`.
- **sync.** `rmapi -ni -json find /` lists every folder and document outside the trash (one root request when nothing changed). Each document's key is its version plus `modifiedClient`. New or changed documents are downloaded (`get --id`, a 1 s pause between downloads) and drawn; a renamed or moved document is moved locally without a download; a document gone from the cloud has its files removed only if they are still exactly what the mirror wrote (SHA-256 recorded in the state), otherwise they move to `.rmsync-removed/`. Name clashes in one folder get ` (id8)` appended, the same way on every run. A lock file stops two syncs at once. A plain `sync` within 300 s of the last one makes no request at all.
- **The library without anybody asking.** `pair` starts the first sync in the background (`background --first`; `--no-sync` leaves it out; a pairing in the TUI syncs right there instead, with its progress). The session's autostart (`/etc/omarkable/autostart.d/60-rmsync.conf`) runs `background --session` 90 s after the start: a pairing whose library is not on the tablet (no mirror, an empty one, or no successful sync yet: a reinstall that restored the token) gets its first sync, and otherwise it syncs when the last sync is older than 20 hours. A user timer, `omarkable-rmsync.timer` (`OnCalendar=daily`, `RandomizedDelaySec=1h`, `Persistent=true`; enabled for every user through `/etc/systemd/user/timers.target.wants`, full mode; an update that brings it starts it at once, docs/update.md "User units"), runs `omarkable-rmsync.service` (`background --daily`, `Nice=19`, `IOSchedulingClass=idle`). It is not on the bar's refresh path. Every background run is niced (19, idle I/O through `ionice`), appends to `~/.local/state/omarkable/rmsync/background.log` (trimmed to its newest 128 KB past 256 KB), prints nothing, and skips quietly (exit 0) when not paired, when `auto` is off (session and daily; the first sync after a pairing ignores it), offline (no default route that is up in `/proc/net/route`; the USB cable's own network has none), on battery below 20 percent and not charging (`/sys/class/power_supply`), within 20 hours of the last successful sync, or while another sync holds the lock. A failure sends one notification (`notify-send`, app name reMarkable) and exits 1. `auto on|off` writes `daily` or `off` to `~/.config/omarkable/rmsync/auto` (missing: daily). `status --json` gives Settings the pairing, the last sync, the document and error counts, `mirror_ready` and `auto` without running rmapi. `open --sync` (Settings > USB > Sync now) opens the TUI with `--sync`: a forced sync with its progress (`[n/total]` per document), then the library.
- **Read only in v1.0.** `sync`, `background` and `status` reach the cloud only through `rmapi find` (the listing) and `rmapi get` (a download); the write paths (`put`, `new`, the in-place writes) are separate commands nobody runs automatically. A test runs sync and every background kind against the fake rmapi, checks that only those two verbs were used, and that no write function is called from them.
- **A restored state without the mirror.** A document whose recorded files are missing from `~/reMarkable` counts as changed and is downloaded again, so a sync state that came back without its mirror refills it instead of calling everything unchanged.
- **Drawing.** Notebooks: each page through rmc to SVG (a plain line drawing if rmc fails on a page), then all pages into one PDF with `rsvg-convert`. PDFs and EPUBs: the original file, plus the inked pages drawn the same way. Overlaying ink on the original PDF page is not done in v0; `rmapi geta` can do it (one extra download) and is the way to add it.
- **Pages from older firmware.** rmscene and rmc read only version 6 `.rm` files (firmware 3 and later); pages written before firmware 3 stay in version 5 (or 3) until the tablet rewrites them. omarkable-rmsync reads those itself and draws them as plain lines (pen color, average width, highlighters translucent, eraser strokes skipped). Layout, little endian: the 43-byte header, the layer count, per layer the stroke count, per stroke pen, color, an unused int, the brush size, (version 5 only) one more int and the point count, then per point x, y, speed, tilt, width and pressure as floats, x 0..1404 and y 0..1872 from the top left. VERIFIED (test): the real account in section 10a had 30 version 5 pages in 5 documents; all 5 failed to sync before this reader and synced after it, the parser consumed every file to its last byte, and a drawn page looked right.
- **Time limits.** rmapi keeps its index of the account (`tree.cache`) and writes it only when a run finishes; the first authenticated run after pairing downloads every document's index first, and a run killed before the end saves nothing. Measured on the Paper Pro over Wi-Fi with 4 parallel requests: 169 s cold for 98 documents in 39 folders, under 1 s warm. So an rmapi run gets `OMK_RMSYNC_COLD_TIMEOUT` (3600 s) while there is no index and `OMK_RMSYNC_TIMEOUT` (600 s) once there is one.
- **Writing a notebook** (`new`): strokes given as JSON (`{"strokes": [{"tool": "fineliner", "color": "black", "width": 2, "points": [[x, y], ...]}]}`, or `{"pages": [...]}` for several pages; x = 0 is the middle of the page, y = 0 the top) become one v6 page per entry with rmscene, laid out like a page the tablet creates (author table, migration info, page info, "Layer 1", one stroke item per stroke). Each page is read back with rmscene before anything is uploaded. They are packed as a `.rmdoc`: `.content` in the firmware 3 layout (`formatVersion` 2, `cPages`) plus the older `pages` list and a `.pagedata` file, which older readers need (rmapi's own reader refuses a notebook without `.pagedata`; rmfakecloud's exporter reads only `pages`), and `.metadata` with the name. `rmapi put` uploads it as a new document: it hashes every file, writes the document index and swaps the root by generation.
- **Upload** (`put`): PDF, EPUB or `.rmdoc` through `rmapi put`, which refuses a name that already exists in the folder; omarkable never passes `--force`, so an upload can only add.
- **In-place writes** (`append-page`, `add-layer`, `rename`, `move`, `write-back`, `restore`): one transaction, spoken by `omarkable-rmsync` itself over HTTPS (Python's urllib; the same requests rmapi makes, with the same headers: `rm-filename`, `x-goog-hash: crc32c=...`, and the user token as bearer, taken from rmapi's token file while it has 10 minutes left, otherwise asked for with the device token and kept in memory only; `rmapi.conf` is never written). Steps: read the root and generation; download the document's index and every file, each checked against its hash; refuse folders, trashed documents and, when `OMK_RMSYNC_EDIT_ALLOW` is set, any document not named there (by name or id; the refusal shows only an id); back up every file; make the edit; upload the changed files and the document's new index (schema 3, as rmapi writes it); read the root again right before the swap: if this document's hash moved, stop with "nothing was overwritten" and keep both copies (the cloud keeps the other device's version; the backup keeps the version before it and our edit); if only other documents moved, build the new root from the current one (only this document's line differs) and swap with the current generation, up to 4 tries; finally download the root, the index and every file again and compare them byte for byte with what was meant to be written. A root swap whose answer was lost is recognized on the next read (the root is already ours). `OMK_RMSYNC_TEST_PAUSE_BEFORE_SWAP=SECONDS` holds the write before the swap so a test can make a concurrent change (section 9a).
- **A new page** (`append-page`): a new entry at the end of `cPages` with an order key after the last one, our author's CRDT timestamps (this install's author UUID, `~/.config/omarkable/rmsync/author`, added to `cPages.uuids`), the last page's template; the older `pages` list, `pageCount` and `.pagedata` are kept in step when the notebook has them; the page file holds an empty `Layer 1` or the given strokes.
- **A layer of strokes** (`add-layer`, `write-back`): the page's `.rm` file gains blocks, inserted at block boundaries where the tablet keeps blocks of each kind (the layer's tree entry after the tree entries, its node after the nodes, its place in the layer list after the list items, its lines at the end), all under this install's own author id, the way reMarkable's devices and apps each write under their own (hafacc/rmapi describes the same: "a stroke you add is an ordinary .rm block under an author id of your own"). Not one existing byte is rewritten; the page's author table is the only block that changes, and only to add our author, after checking that rmscene's encoder reproduces the original table exactly. Before anything is uploaded the new page is read back: every existing line must be unchanged and the new layer, named `omarkable`, must hold exactly the new strokes. Notebooks only (not PDF or EPUB pages, not pages from firmware before 3.0).
- **The pen app** (`edit`): the page is drawn with rmc over a fixed frame (a reMarkable 2 sized page, 1404 x 1872 page units, grown to take in ink outside it) into a PDF, and a Xournal++ file (`page.xopp`, gzipped XML) is written with that PDF as the page background and one empty layer; so everything drawn in Xournal++ is new and maps back exactly (x = x0 + x_pt x width / page width). On save and close, `write-back` takes every pen and highlighter stroke of every layer: pen strokes become fineliner lines (width from Xournal++'s, rmc draws a fineliner 1.8 times its width setting), highlighter strokes highlighter lines, each color the nearest of the tablet's eight, pressure from Xournal++'s per-point widths; text and images are counted and left out; pages added in Xournal++ become new pages. The write is refused when the notebook changed in the cloud since the page was opened (`--rebase` adds on top of the current version), and a session writes back once (a second save means a second `edit`), so nothing is ever written twice.

## 6. What "written to" can safely mean

1. **Adding documents (done, v0).** A new PDF, EPUB or notebook gets a fresh document id; nothing the tablet has is touched, so there is nothing to conflict with.
2. **Copy-on-write edits.** Download, change, upload as a new document. Safe, but every edit leaves a second copy; not built, since 3 is safe for the edits omarkable makes.
3. **Editing in place (done, 0.2.0).** The two risks that kept this out of v0, and how each is met:
   - *Overwriting the tablet's own edits.* The root's generation check protects only the pointer, and rmapi re-applies its change after a 412 (section 3), so a document the tablet changed meanwhile would lose those changes. omarkable re-reads the root right before the swap and stops when this document's hash moved; the CAS then closes the remaining window (a change landing between that read and the swap makes the swap fail, and the next read sees it). It re-bases only over changes to other documents, where nothing of theirs is touched. Every write is preceded by a full backup, restorable with one command, and checked afterwards byte for byte.
   - *Writing a document the firmware does not expect* (reMarkable's 2023 bulletin about rmapi corrupting notebooks). omarkable never rewrites a file it does not need to change and never re-encodes the ink that is there: a layer is new blocks in the tablet's own encoding under omarkable's own author id, a page is a new `cPages` entry with omarkable's own CRDT timestamps (`.content` is parsed and written back as JSON with every field kept), `.metadata` keeps every field and only `lastModified` (and the name or folder when asked) changes.
   - *Why stop instead of merge.* The edits omarkable makes are additions, so stopping costs nothing but a retry: `write-back --rebase` (or running the command again) adds the same page or layer on top of the tablet's newer version. A merge would have to apply the firmware's CRDT rules to someone else's changes, which nobody documents (section 3); stopping can never lose anything. The next step, if two-way merging is wanted, is hafacc/rmapi's design (section 11).
4. **What is still not done in place:** erasing or changing existing strokes, deleting pages, writing to PDF or EPUB pages, and anything on pages from firmware before 3.0 (the tablet converts those when it next writes them).

## 7. Rate limits, terms and risks

- **When the network does not answer** (2026-12-29: off the home network the owner's sync and ctrl-e ended with rmapi's `failed to create user token from device token ... dial tcp ... i/o timeout` while the tablet had internet). An rmapi run whose error comes from before any request reached the cloud (`dial tcp`, a name `lookup`, `no such host`, `connection refused`, `network is unreachable`, `no route to host`, `TLS handshake timeout`; never a timeout in the middle of a request, so a rerun cannot do anything twice) runs again after 5, 15 and 30 s (`OMK_RMSYNC_NET_RETRY`), each try shown, after asking the system resolver for the cloud's names in both families (that answer waits in systemd-resolved's cache for rmapi's own short lookup). When every try fails, the error says in plain words what does not work (`net_diagnose`, which sends no request: no default route, no DNS answer, no TCP connection to the address, or IPv6 alone broken) and ends with rmapi's own reason without its log prefix. ctrl-e no longer runs rmapi at all: the TUI hands over the document's id and the in-place write reads the document from the sync API itself, and ctrl-e on a PDF or EPUB says "notebooks only" before asking anything. The in-place write's own requests connect through `connect_any`: its name lookup gets at most `OMK_RMSYNC_RESOLVE_TIMEOUT` (20 s; getaddrinfo has no limit of its own, so a name server that takes the query and never answers held the write), every address gets at most `OMK_RMSYNC_CONNECT_TIMEOUT` (10 s) instead of the whole request timeout, IPv4 and IPv6 take turns with IPv4 first, and the address that worked goes first next time; TLS is checked by http.client exactly as before. Python's `socket.create_connection` waited the whole 60 s request timeout on each IPv6 address of a network whose IPv6 swallows packets, for every request of a write. Tests: `NetTests`, `WriteTests.test_ctrl_e_*`, `WriteTests.test_a_dead_address_costs_seconds_not_the_request_timeout` (Linux only: a listener with a full accept queue stands for the dead address).
- **Rate limits: UNKNOWN.** reMarkable publishes none. Other clients retry `429` and `5xx` answers with backoff (SOURCE CLAIM: remarkable-mcp and rmapi-rs READMEs), so `429` exists. omarkable's sync asks for the root only when nothing changed (one request, VERIFIED (test)), runs at most every 300 s unless forced, pauses 1 s between document downloads, uses 4 parallel requests, and has no background timer in v0. A later timer should stay at 30 minutes or more.
- **Terms.** reMarkable's Terms and Conditions for reMarkable Accounts (effective 16 June 2025), section 7 "Acceptable use", forbid to "copy, decompile, disassemble, reverse engineer, derive the source code of, decrypt, modify or create derivative works of the Cloud Services" and any use that "might damage, disrupt or otherwise interferes with the Cloud Services". omarkable reverse-engineers nothing: it runs an existing open-source client with the user's own account, through the pairing flow reMarkable offers to every device, at a pace below the official apps. Whether a third-party client is acceptable use is reMarkable's call and the account holder's risk. This is not legal advice.
- **Unsupported, and reMarkable says so.** "Since we don't officially support third-party tools, we can't take responsibility for any data loss" (Tech bulletins, 2023-08-31, which advised unpairing rmapi). reMarkable also blocks clients it finds unsafe (cloud sync blocked for Android app versions 3.15 and older from 2025-09-17). An old or buggy client can be cut off without notice.
- **The protocol moves.** Sync 1.0 gave way to sync 1.5 from late 2021 (rmapi 0.0.17 to 0.0.23), its endpoints changed again in 2022 and 2024 (rmapi changelog), schema 4 indexes appeared later, and in August 2026 the cloud started refusing unsorted root indexes. Each time rmapi needed a release. omarkable pins rmapi, so a fix is a one-line pin bump in `install.sh` (version, two SHA-256 values) after testing against rmfakecloud.
- **Connect.** Without a Connect subscription, files not opened for more than 50 days stop syncing to the apps (SOURCE CLAIM, support article "Help with sync and the reMarkable cloud"). Whether that applies to third-party clients: UNKNOWN.
- **Personal data.** The token file holds the account's email address inside the user token; the tree cache and the mirror hold document names and content. All stay in the user's home on the tablet (cache and config directories 0700, token 0600).

## 8. Install layout and settings

`apps/rmsync/install.sh` runs inside the root as root (like every app installer), is idempotent, and honors `OMK_DRY_RUN=1`:

| Path | What |
| --- | --- |
| `/usr/local/lib/omarkable/rmsync/rmapi-0.0.35/rmapi`, link `.../rmsync/rmapi` | rmapi, release tarball and binary both SHA-256 checked (aarch64; x86_64 pinned for test roots) |
| `/usr/local/lib/omarkable/rmsync/venv/` | Python venv: rmscene 0.8.0, rmc at commit d140843, click, packaging; `pip --require-hashes --no-deps`, rmc built with the pinned poetry-core; rebuilt only when the pins or Python change |
| `/usr/local/bin/omarkable-rmsync` | the CLI (Python; restarts itself under the venv's Python) |
| `/usr/local/share/applications/org.omarkable.rmsync.desktop` | the app grid entry "reMarkable" (`Exec=omarkable-rmsync open`; action "Write on a notebook": `open --write`) |
| `/usr/lib/systemd/user/omarkable-rmsync.{service,timer}`, link in `/etc/systemd/user/timers.target.wants/` | the quiet daily sync for every user (section 5) |
| `/etc/omarkable/autostart.d/60-rmsync.conf` | the session start's `background --session` |
| pacman | `python`, `librsvg` (rsvg-convert), `fzf`: VERIFIED (repo) in Arch Linux ARM aarch64 on 2026-12-25 (python 3.14.10 in core, librsvg 2.63.5 and fzf 0.76.0 in extra) |

Environment: `OMK_RMSYNC_DIR` (mirror, default `~/reMarkable`), `OMK_RMSYNC_MIN_INTERVAL` (300), `OMK_RMSYNC_PAUSE` (1), `OMK_RMSYNC_CONCURRENT` (4), `OMK_RMSYNC_TIMEOUT` (600 s per rmapi run once it has an index), `OMK_RMSYNC_COLD_TIMEOUT` (3600 s per rmapi run without one), `OMK_RMSYNC_HOST` (self-hosted cloud for one run), `OMK_RMSYNC_TERMINAL` (foot), `OMK_RMSYNC_RMAPI_TARBALL` (installer: a pre-downloaded tarball, still checked), `OMK_RMSYNC_EDIT_ALLOW` (in-place writes only to these documents: names or ids separated by `|`), `OMK_RMSYNC_PEN_APP` (the pen app `edit` opens, default `xournalpp`), `OMK_RMSYNC_HTTP_TIMEOUT` (60 s per request of an in-place write), `OMK_RMSYNC_CONNECT_TIMEOUT` (10 s per address when an in-place write connects), `OMK_RMSYNC_RESOLVE_TIMEOUT` (20 s for that connection's name lookup), `OMK_RMSYNC_NET_RETRY` (5,15,30: the pauses before an rmapi run that failed before reaching the cloud runs again; a value that is not a list of numbers gives the default), `OMK_RMSYNC_TEST_PAUSE_BEFORE_SWAP` (tests only, section 5). The quiet sync: `OMK_RMSYNC_AUTOSYNC=0` (no first sync started by `pair`), `OMK_RMSYNC_SESSION_DELAY` (90 s), `OMK_RMSYNC_STALE` (72000 s), `OMK_RMSYNC_NICE=0` (no renice), and for tests `OMK_RMSYNC_ROUTE`, `OMK_RMSYNC_POWER_DIR`, `OMK_RMSYNC_NOTIFY`.
Disk, measured in the test root: rmapi 17 MB, the venv 20 MB, plus whichever of the pacman packages the root does not have yet.

Tests: `python3 apps/rmsync/tests/test_rmsync.py` (offline, fake rmapi, fake fzf and a fake sync server; the page and drawing tests skip without rmscene, so run it with the venv's Python for all 56), `apps/rmsync/tests/e2e-rmfakecloud.sh` (pairing, upload, new notebook, sync against an rmfakecloud) and `apps/rmsync/tests/e2e-rmedit.sh` (in-place writes against the same, once paired); both refuse reMarkable's hosts.

## 9. Verified

All on 2026-12-25 on the build VM (Ubuntu 24.04, x86_64): rmfakecloud v0.0.34 (`rmfakecloud-x64`, SHA-256 checked) on `127.0.0.1:3189` with a throwaway user, and an Arch Linux x86_64 root (archlinux-bootstrap, checksum checked) standing in for the tablet's Arch root, with the session user `omk`. Only test data; reMarkable's cloud was not contacted.

1. `install.sh` in the fresh root: installed `python librsvg fzf`, downloaded and checked rmapi 0.0.35, built the venv on Python 3.14, installed the CLI and the desktop entry; last line `omarkable-rmsync: ready: omarkable-rmsync 0.1.0, rmapi v0.0.35. Pair with: omarkable-rmsync pair`. A second run printed only that line; `OMK_DRY_RUN=1` on the installed root printed nothing and exited 0; on the empty root it listed the five steps and wrote nothing. With rmapi removed and a corrupt tarball given (`OMK_RMSYNC_RMAPI_TARBALL`), it stopped with `error: checksum mismatch for rmapi-linux-amd64.tar.gz` (exit 1); the next normal run downloaded and installed it again.
2. The pinned aarch64 binary: SHA-256 `544da553...3029`, `ELF 64-bit LSB executable, ARM aarch64, statically linked`, and `qemu-aarch64-static ./rmapi-arm64 version` printed `v0.0.35`.
3. Unit tests in the root with the venv's Python: `Ran 22 tests ... OK` (22 since the closed-pipe test, which failed with exit 120 before its fix). Mutation check: forcing every document to count as changed failed `test_incremental_moves_removals_and_rate_limit`; turning off redaction failed `test_redact` and `test_leaked_token_is_redacted`; both restored and green again. On the Mac (Python 3.9, no rmscene): `Ran 22 tests ... OK (skipped=4)`.
4. End to end (`tests/e2e-rmfakecloud.sh`, code from rmfakecloud's `/ui/api/newcode` like my.remarkable.com would give):

```
$ omarkable-rmsync pair --host http://127.0.0.1:3189 --code <8 letters>
paired: the device token is in /home/omk/.config/omarkable/rmsync/rmapi.conf (mode 0600). Next: omarkable-rmsync sync
$ stat -c '%a %n' ~/.config/omarkable/rmsync ~/.config/omarkable/rmsync/rmapi.conf
700 /home/omk/.config/omarkable/rmsync
600 /home/omk/.config/omarkable/rmsync/rmapi.conf
$ omarkable-rmsync put /tmp/.../omarkable-test.pdf
uploading: [/tmp/.../omarkable-test.pdf]...OK
$ omarkable-rmsync ls /
omarkable-test	2026-12-25T06:11	bfca0aae-...
$ omarkable-rmsync new "omarkable pen test" --strokes strokes.json --out pen-test.rmdoc
uploaded new notebook 'omarkable pen test' (1 page, id e9367e40-...)
$ omarkable-rmsync get "/omarkable pen test" --svg --out got
got/omarkable pen test.pdf
got/omarkable pen test.svg/page-001.svg
strokes drawn on page 1: 5   (4 strokes written; rmc draws some tools as several segments)
$ omarkable-rmsync sync --force
cloud: 2 documents; new 2, changed 0, moved 0, removed 0, unchanged 0
sync: 2 downloaded, 0 moved, 0 removed, 0 failed
$ omarkable-rmsync sync --force
cloud: 2 documents; new 0, changed 0, moved 0, removed 0, unchanged 2
sync: 0 downloaded, 0 moved, 0 removed, 0 failed; nothing to transfer
$ omarkable-rmsync sync
synced 0 s ago; next sync allowed in 299 s (--force to sync now)
e2e: all checks passed
```

5. Requests of a sync with nothing to do, counted in rmfakecloud's log: `cloud requests during the command: 1` (`200 GET /sync/v4/root`). A plain `sync` inside the 300 s window made none.
6. The cloud's own view (`/ui/api/documents`): `omarkable pen test` type `notebook`, `omarkable-test` type `pdf`.
7. The v6 page read by a second, independent parser: `rmapi geta "/omarkable pen test 3"` (ddvk/rmapi's Go v6 reader, not rmscene) drew the same four strokes (box, diagonal, zigzag, thick marker line) as omarkable's rmc rendering; both PDFs compared by eye after `sips` conversion. Before `.pagedata` was added, `geta` refused the notebook ("archive does not contain a unique pagedata file"), which is why `new` writes it. rmfakecloud's own PDF export cannot check v6 at all: it uses juruen/rmapi v0.0.25 and stops with "Unknown header" on any v6 page.
8. Real tablet pages: all 13 device-made `.rm` files in rmscene's test corpus (firmware 3.0 to 3.15, colors, highlighter, shader, text, two layers, SceneInfo blocks) drew without error through `page_svg`.
9. The TUI with the real fzf in tmux: it listed `/omarkable pen test` and `/omarkable-test` under the header `reMarkable  2 documents  last sync 06:11`; ctrl-s ran a sync (`nothing to transfer`), Enter went back, Esc closed it.

Not verified yet: light mode, the app grid tile and foot launching the TUI on a tablet. Full mode against reMarkable's cloud: section 10a.

## 9a. Verified: in-place writes (2026-12-25)

On the Mac (Python 3.14 venv with the pinned rmscene and rmc) and in the build VM's Arch root (the installed venv): `Ran 41 tests ... OK`; with the Mac's Python 3.9 and no rmscene: `Ran 41 tests ... OK (skipped=9)`. The offline in-place tests run against a fake sync server that is stricter than rmfakecloud (it refuses uploads with a wrong crc32c header or a file whose bytes do not match its hash, and answers 412 to a swap with an old generation); a test hook acts as the tablet at the exact moment between our upload and our swap.

Mutation checks (each guard broken on purpose, then restored and the suite green again):

| Guard broken | Test that went red |
| --- | --- |
| the document-hash check before the swap (`now.hash != entry.hash` made `False`) | `test_concurrent_change_to_the_same_document_aborts_and_keeps_both`: the write replaced the tablet's rename |
| the re-read of the root before the swap | `test_change_to_another_document_is_rebased` and the conflict test |
| the session check of `write-back` (notebook changed since the page was opened) | `test_write_back_stops_when_the_notebook_changed_since_it_was_opened` |
| the `OMK_RMSYNC_EDIT_ALLOW` refusal | `test_allowlist_refuses_every_other_document` |

End to end against rmfakecloud v0.0.34 (`tests/e2e-rmedit.sh` in the Arch root as user `omk`, every check passed; the host's mounts were the same 24 entries before and after the chroot run):

| Step | Result |
| --- | --- |
| `new` a notebook (4 strokes), `append-page`, `add-layer --page 1` (2 strokes) | each `written in place (root generation 4 -> 5)`, `... 5 -> 6`, `the cloud's copy matches what was written byte for byte (6 files checked, 21-22 requests)`; rmapi's own download read by rmscene: `pages=2 p1=Layer 1:4,omarkable:2 p2=Layer 1:0` (the 4 old lines untouched) |
| `get --svg` (rmc) and `rmapi geta` (ddvk's Go v6 reader) | both pages drawn, page 1 with all 6 lines; geta drew the edited notebook |
| `edit --page 2 --no-wait`, a stroke added to `page.xopp` the way Xournal++ saves one, `write-back --yes` | `1 stroke for page 2`, then `p2=Layer 1:0,omarkable:1`; a second `write-back` of the same save: `this version of the page was already written back` |
| `rename`, `mkdir`, `move` | renamed, moved into the new folder |
| `OMK_RMSYNC_EDIT_ALLOW="some other notebook" ... rename` | `refused: document 37543f1e is not in OMK_RMSYNC_EDIT_ALLOW; nothing was written`, no backup taken |
| a rename held 8 s before its swap while rmapi (a second client) renamed the same notebook | exit 1, `the document changed in the cloud while it was being written (another device synced it); nothing was overwritten`; the other client's name stood; the backup holds the version before (`files/`) and our edit (`edited/`), `result: conflict` |
| an `append-page` held 8 s while rmapi uploaded a different document | went through (`root generation 12 -> 13`), the other upload kept, page 3 present |
| `restore` of the last write's backup; `restore` of the oldest | back to two pages; the oldest refused (`the document changed in the cloud since then ... --force restores the backup over those later changes too`) |
| `sync --force` | the edited notebook in the mirror under its new folder and name |

Not verified: the Xournal++ GUI itself saving the file (the test writes the stroke into `page.xopp` the way Xournal++ stores it; the GUI round trip on the tablet's session is for a time the session is free), and the firmware opening an edited notebook on the tablet (the real-account run checks the cloud's copy and reMarkable's web app; section 10b).

## 10. Pairing with a real account

On the tablet, in the omarkable session, after `apps/rmsync/install.sh` has run (it runs with the other app installers):

1. Open **reMarkable** from the app grid, or run `omarkable-rmsync pair` in a terminal.
2. In Brave (or on a phone), open https://my.remarkable.com/device/desktop/connect and log in with the reMarkable account (a 2FA code may be needed).
3. Type the 8-letter code shown there. Expected: `paired: the device token is in /home/omk/.config/omarkable/rmsync/rmapi.conf (mode 0600)`.
4. Check without writing anything: `omarkable-rmsync sync --dry-run` lists what would be downloaded. Then `omarkable-rmsync sync`. Expected: one `new` line per document and `0 failed`; the PDFs appear in `~/reMarkable/`.
5. First write, a harmless one: `omarkable-rmsync new "omarkable test"`, then on the Paper Pro sync and open "omarkable test": a page with a box, a diagonal, a zigzag and a marker line. Write on it with the Marker, sync, and run `omarkable-rmsync sync` on omarkable: the notebook's PDF updates with the new strokes.
6. To undo: delete "omarkable test" on the tablet, run `omarkable-rmsync unpair`, and remove the device omarkable added (rmapi registers as a Linux desktop app) under Device management at my.remarkable.com.

## 10a. Paired with a real account (2026-12-25)

The procedure above, run on the Paper Pro in full mode (session user `omk`, rmapi v0.0.35, main 62a6842), with the code typed from a file into `omarkable-rmsync pair` on standard input. Only counts and timings are recorded here; the account's document names are private.

| Step | Result |
| --- | --- |
| `pair` | the device token was stored within seconds, then the command stopped with `rmapi ls did not finish in 180 s`: rmapi builds its whole index before it exits, and that took longer than the old 180 s limit. Fixed: see section 5, "Time limits", and section 2 |
| `status` | `paired: yes (... mode 600)`, rmapi v0.0.35, 1.0 s |
| `ls /` | 6 folders and 5 documents at the top level (plus the trash), 1.6 to 2.0 s |
| first index (`rmapi find /`, no cache) | 169 s for 98 documents in 39 folders (plus the trash); with the index 0.7 to 0.9 s |
| `sync --dry-run` | `cloud: 98 documents; new 98`, 1.9 s, nothing written |
| `sync` (first) | 98 downloaded, 93 drawn, 5 failed with `Wrong header: ... version=5` (pages from firmware before 3.0); 536 s; mirror 313 MB (89 PDF, 9 EPUB, 7 ink PDFs), cache 331 MB. The account holds 87 PDFs, 9 EPUBs and 2 notebooks, 69 inked pages (39 version 6, 30 version 5) |
| `sync --force` with the version 5 reader | `changed 5`, 5 downloaded, 0 failed, 47 s; ink PDFs 12 |
| `sync --force` again | `unchanged 98 ... nothing to transfer`, 2.4 s; a plain `sync` right after made no request (1.3 s) |
| `get` a notebook `--svg` | 6 pages in 13 s; page 1 blank as on the tablet, page 2 handwriting drawn correctly (version 6 through rmc); a version 5 page drawn by the new reader also correct |
| `new "omarkable test"` | uploaded in 5.9 s; `ls /` shows it; reMarkable's own web app (my.remarkable.com, My files) lists it; the next `sync` pulled it back (`new 1`) and drew its strokes |

Seen on the way: rmscene warns "Some data has not been read" on a few newer pages and rmc fell back to plain lines on one page (`TypeError: 'int' object is not iterable`); both pages still rendered. The account showed "2 / 5 DEVICES PAIRED" before pairing, so omarkable uses a third slot.

## 10b. In-place writes on the real account (2026-12-25)

On the Paper Pro in full mode, after `install.sh` put omarkable-rmsync 0.2.0 in place (run the way the dev loop runs app installers: `apps/rmsync` copied to `/usr/local/share/omarkable/apps/rmsync`, then its `install.sh` as root; the venv and rmapi were unchanged, so only the CLI and the desktop entry were installed). As user `omk`, with `OMK_RMSYNC_EDIT_ALLOW="omarkable test"`, touching only the notebook omarkable made the same night (section 10a). Only counts are recorded for the rest of the account.

| Step | Result |
| --- | --- |
| `status` before and after | `paired: yes (mode 600)` both times; `rmapi.conf`, `state.json` and the mirror (111 files) byte-identical before and after (SHA-256 compared) |
| finding the notebook | the top level has 12 entries, exactly one called "omarkable test"; nothing else printed |
| before (rmapi's own download, read by rmscene) | `pages=1 p1=Layer 1:4` |
| `append-page "/omarkable test"` | `written in place (root generation 1798183296137280 -> 1798188331567696); the cloud's copy matches what was written byte for byte (6 files checked, 22 requests)` (the real cloud's generations are large numbers, not a counter) |
| `add-layer "/omarkable test" --page 1` (a blue circle, a red check mark) | `written in place (... -> 1798188346007567) ... byte for byte (6 files checked, 21 requests)` |
| after (rmapi's own download, read by rmscene) | `pages=2 p1=Layer 1:4,omarkable:2 p2=Layer 1:0`: the page added, the layer added, the 4 strokes that were there untouched |
| `get --svg`, page 1 drawn to PNG and looked at | the box with its diagonal, the zigzag and the marker line as before, and the blue circle and red check mark on top, clean |
| `backups` | two backups (`append-page`, `add-layer`), both `written`; `omarkable-rmsync restore <the add-layer backup>` undoes the layer |

Not checked yet: the Paper Pro's own reMarkable software opening the edited notebook (the tablet runs omarkable; that needs a boot into the reMarkable side and a look), and reMarkable's web app showing page 2.

## 11. Next

- Run sections 9 and 10 in light mode, and the TUI from the app grid in both modes (full mode CLI against the real cloud: done, section 10a).
- Pen widths like the tablet's own renderer for version 5 pages (the plain reader draws each stroke at its average point width).
- The Xournal++ GUI round trip on the tablet (`edit`, draw, save, close), and the Paper Pro opening a notebook edited in place (both need the session and the operator's tablet UI; the conversion and the write are verified, sections 9a and 10b).
- An `edit` for PDF and EPUB pages (annotations: the same layer write, the page's PDF as background); the desktop action "Write on a notebook" seen in the app grid on the tablet.
- Two-way merging instead of stopping (hafacc/rmapi's design, section 6.3), if writing on the same page on both sides at once becomes a need.
- Ink over the original PDF page in the mirror (`rmapi geta`, or our own overlay).
- An optional systemd user timer (30 minutes or more) and a bar indicator.
- Watch altessa-s/rmctl (MIT) and hafacc/rmapi (MIT): either could replace rmapi once mature.

## Sources

- ddvk/rmapi v0.0.35: https://github.com/ddvk/rmapi (code read at aa60dac: `api/auth.go`, `api/api.go`, `config/url.go`, `api/sync15/`, `transport/`, `archive/`, `shell/`); releases and asset digests via the GitHub API. For in-place writes, read again at the tag v0.0.35 (74a8e2e): `api/sync15/apictx.go` (`Sync`, `MoveEntry`, `ReplaceDocumentFile`), `tree.go` (root index in schema 4, sorted), `blobdoc.go` (document index in schema 3), `common.go` (`HashEntries`), `blobstorage.go` (`WriteRootIndex`), `transport/transport.go` (crc32c header, 412 as `ErrWrongGeneration`), `api/auth.go` and `api/api.go` (user token renewal).
- rmfakecloud v0.0.34: https://github.com/ddvk/rmfakecloud (code read: `internal/app/codeconnector.go`, `internal/ui/`, `internal/storage/exporter/`, `internal/app/handlers.go` (`syncUpdateRootV3`, `blobStorageWrite`), `internal/storage/fs/blobstore.go` (the generation check); `docs/install/configuration.md`, `docs/remarkable/desktop-client.md`, `docs/browser-extension.md`).
- rmscene: https://github.com/ricklupton/rmscene and https://pypi.org/project/rmscene/ ; rmc: https://github.com/ricklupton/rmc and https://pypi.org/project/rmc/
- hafacc/rmapi: https://github.com/hafacc/rmapi (README: device token lifetime, how offline edits merge, "It never merges: whoever writes second has to merge first", strokes added as ".rm" blocks "under an author id of your own"; `js/src/files.ts` and `rust/src/files.rs` for the `cPages` layout).
- Xournal++ file format (`.xopp`: gzipped XML of pages, backgrounds, layers and strokes with per-point widths), as Xournal++ 1.x writes it; https://xournalpp.github.io/
- altessa-s/rmctl: https://github.com/altessa-s/rmctl ; erikbrinkman/rmapi-js: https://github.com/erikbrinkman/rmapi-js ; MaymiPR/rmapi-rs: https://github.com/MaymiPR/rmapi-rs ; lucasrla/remarks: https://github.com/lucasrla/remarks ; subutux/rmapy, rschroll/rmcl, SamMorrowDrums/remarkable-mcp on GitHub.
- reMarkable: Terms and Conditions for reMarkable Accounts, https://support.remarkable.com/s/article/Terms-and-Conditions-for-reMarkable-Accounts (effective 16 June 2025, section 7); Tech bulletins, https://support.remarkable.com/s/article/Tech-bulletins (2023-08-31, 2025-09-17); Help with sync and the reMarkable cloud, https://support.remarkable.com/articles/Knowledge/Help-with-sync-and-the-reMarkable-cloud ; Help using one-time codes, https://support.remarkable.com/s/article/Help-using-one-time-codes ; pairing page https://my.remarkable.com/device/desktop/connect
- Earlier protocol write-ups (sync 1.0, for history): akeil.de "reMarkable Cloud API", kinnison/remsync `protocol.md`.
- Arch Linux ARM aarch64 sync databases (core, extra), http://mirror.archlinuxarm.org/aarch64/ , read 2026-12-25.
