# Pen and touch

The Paper Pro has a touch screen and a pressure-sensitive pen (the Marker). omarkable is keyboard-first, but everything on the bar, the app grid, Settings, the PIN pad and the menus has big targets you can tap.

> [!NOTE]
> Touch and pen were tested with synthetic taps written into the tablet's real touch and pen inputs: every tap landed within 1 pixel of its target. Tests with a real finger and the real pen in hand are in progress, so tell us if a tap misses. Gestures, palm rejection and pen mode were tested on the panel in full mode; light mode uses the same parts, checked by tests on a computer.

## Touch

- A tap is a click. Tap the bar, the app grid, Settings and the menus.
- Tap the grid icon in the bar for the app grid, the gear for Settings, and any other item for its small panel (a dropdown, as in Omarchy; a tap outside closes it).
- Palm rejection: while the pen is near the screen, touches are ignored, so your hand can rest on the glass while you write. It works in both modes; in light mode omarkable sets it up when it starts and removes it when you go back to reMarkable, so the reMarkable OS is left as it was.
- Palm rejection On: tap the reMarkable key on the Type Folio (alone, no other key) and touch turns off entirely, for writing with your whole hand on the glass; tap it again for Auto. A notification says which one is on (`Palm rejection: Auto` or `Palm rejection: On`), and Settings > General > Palm rejection shows and sets the same. The reMarkable key stays Super in every key chord.

## Gestures

Everything you do with Super and a key has a gesture too, so the Type Folio is optional. Swipes work with a finger or the pen.

| Gesture | What it does |
| --- | --- |
| Swipe down from the top edge | Opens the Omarchy menu |
| Swipe up from the bottom edge | Opens the app grid |
| Swipe in from the left or right edge | Goes to the workspace before or after |
| Tap with two fingers | Opens the Window menu: close, fullscreen, float, split, tabs, move to another workspace, hide, the keyboard, refresh the screen, screenshot |
| Press and hold (about half a second, a little longer with the pen), then lift | Right-click at that spot |
| Hold Super and drag a window with a finger | Moves the window, as Super and the pen do: a floating window follows your finger, a tiled one moves to where you lift it |

1. To close an app without the keyboard: tap with two fingers, then tap Close.
2. Expected: the app closes, as with Super+W.

To move a window with a finger:

1. Hold Super (the reMarkable key, or the key you chose as Super; see [Keyboard shortcuts](keyboard.md)) and drag the window with one finger.
2. Expected: a floating window follows your finger; a tiled window shows where it will go and moves there when you lift your finger. The app under your finger gets no touch while Super is held, and lifting Super after a move does not switch palm rejection.

The app grid scrolls when you drag up or down anywhere on it, also when the drag starts on an app's tile; a tap on a tile still opens the app.

In Files (Folio) a finger tap selects a file or folder (a double tap opens it), holding a finger on it for about a second opens its menu, and a swipe that starts on a file scrolls the list. Upstream's Folio 0.8.7 opened the menu on every tap (omacom/folio#658); omarkable installs a rebuild with upstream's proposed fix (omacom/folio#660) until Omarchy's Folio has it, and the next Folio update from Omarchy replaces the rebuild by itself. A file can no longer be dragged to another folder with a finger: hold it and use Cut or Copy, or drag it with the pen.

Palm rejection still applies: with the pen near the screen, or with palm rejection On, a finger does nothing.

Start a swipe right at the edge of the screen and move about 1.5 cm inward. In Xournal++ and KOReader the pen keeps drawing and selecting, so pen swipes and pen press-and-hold do nothing there; use a finger. Turn gestures off with `OMK_GESTURES=off` in `state/session.conf`.

Gestures were tested with synthetic touches and pen strokes written into the tablet's real inputs in full mode; tests with a real hand, and on the panel in light mode, are in progress.

## The pen

- A pen tap is a click too, anywhere a finger works.
- No cursor follows the pen while it hovers: on e-ink every cursor move would be a screen update.
- A mouse or touchpad (Bluetooth or USB) brings the cursor: it shows while one is connected and goes away the moment the last one is unpaired or unplugged. Typing hides it until the mouse moves. While a mouse is connected the pen moves the same cursor.
- Pressure and the eraser end reach the apps that use them, such as Xournal++.
- The pen battery shows in the bar while the pen is connected or charges in its holder; tap it for its panel (charge, holder). A pen resting in its holder with no charge due reads "In its holder, not charging" with the last charge the tablet read (the holder's charger stays off until the pen drops below the charge level set in Settings).

## Writing and reading

Two apps are made for the pen. Both open from the app grid.

**Xournal++: handwritten notes and PDF annotation.**

- Line width follows pressure. Turn the pen around and the eraser end erases.
- The toolbar sits in a column on the side away from your writing hand, with five e-ink colors: black, two grays, red and blue.
- Pages are plain white, and 100% zoom is paper size.
- Touch scrolls the page instead of drawing.
- To annotate a PDF, open it from a terminal with `xournalpp paper.pdf`, write on it, then use File > Export as PDF to save an annotated copy.

**KOReader: books and PDFs.** It reads EPUB, PDF, CBZ, DjVu, FB2 and MOBI, and it was built for e-ink.

- Tap with the pen to turn pages: one tap, one page.
- Long-press to select text, then use the highlight menu with the pen for highlights and notes.
- Your books go in `~/Documents/Books`. It starts with a few public-domain books: Walden, Pride and Prejudice, Alice's Adventures in Wonderland, Frankenstein, The Adventures of Sherlock Holmes, The Time Machine, Meditations and The Art of War from [Standard Ebooks](https://standardebooks.org), and the King James Bible from [eBible.org](https://ebible.org). They come with omarkable itself, no download needed. Delete any you do not want; they do not come back.
- More books, on the tablet, over Wi-Fi: in KOReader's file browser open the top menu, tap the search (magnifier) tab, then OPDS catalog, then Standard Ebooks. Browse by subject, author or newest, or search, tap a book and choose the EPUB download. It lands in `~/Documents/Books`. The same list has Project Gutenberg, ManyBooks, Internet Archive, textos.info (Spanish) and Gallica (French), and the + button adds your own. omarkable adds Standard Ebooks only once: if you remove it, it stays removed. Internet Archive's and Project Gutenberg's old addresses in KOReader's own list are changed once to the new ones; catalogs you added stay as they are.
- Searching every catalog at once: tap "Search all catalogs", the first row of the catalog list (it is also the first entry of the list's top-left menu), type the words and tap Search. omarkable searches each catalog of your list one after another, yours included, and shows one list: each book as "Title - Author [Catalog]", grouped by catalog. Tap a book for its download choices, exactly as inside that catalog. A catalog that has no search, finds nothing or does not answer within 15 seconds gets one line at the end, and never holds up the others; tap the progress message to stop early. Internet Archive finds the most, often as PDF scans of old printed books.
- Searching one catalog: open it, tap the menu button at the top left of the catalog list, then Search, type the words and tap Search.
- CCEL (Christian Classics Ethereal Library) is last in the list: its books are clean EPUBs made from the library's own text (church fathers, classics, commentaries). It has no catalog of its own, so omarkable reads its list of ePub books; Search there looks through that list by title and author words. omarkable adds it once; if you remove it, it stays removed.
- EPUB or PDF: when a book is offered in both, take the EPUB (KOReader shows it first). An EPUB reflows: the text follows your font, size and margins. A PDF keeps the printed page, which is small on this screen; for a PDF with a text layer, KOReader's reflow (bottom menu, the reflow toggle) re-flows the text, and for a scan without text it can only zoom. Internet Archive's books are scans: its catalog offers the PDF only.
- Example, Saint Athanasius's On the Incarnation: Project Gutenberg does not have it (its search for Athanasius lists six other books). CCEL has it as a clean EPUB (search `athanasius` in CCEL: "On the Incarnation of the Word", a modern English translation; "NPNF2-04. Athanasius: Select Works and Letters" holds Archibald Robertson's translation among Athanasius's other works). In Internet Archive search for `St. Athanasius on the incarnation` for Robertson's 1891 edition as a scanned PDF. If Internet Archive's server fails a download, omarkable tries it again on its own.
- Page layout: books open with KOReader's **Render mode** on **book** (KOReader's own default is web) and left and right margins of 20, top and bottom 15. omarkable sets these once as KOReader's defaults (what a hold on an option and Set as default does), only where you have no default of your own, and never for a book you already opened: each book keeps its own settings, so change an older book in its own bottom menu (Render mode, and the margins under the crop icon).
- From a terminal: `koreader book.epub`.

reMarkable's own notebook and reader app cannot run inside omarkable; your reMarkable notebooks stay in the reMarkable software.

## Your writing hand

Set it in the first-run questions or in Settings > Hand. It moves:

- the app grid's close button,
- the PIN pad on the lock screen,
- the Xournal++ toolbar, sidebar and scrollbar (once; your own changes later are kept).

It never turns the pen input around, so strokes always land where you write.

## Pen mode: ink speed

Pen mode is automatic, with nothing to switch on: as soon as the pen touches the screen, omarkable draws your ink the fastest way the panel allows. In Xournal++ the panel is told to draw your ink about 55 to 70 ms after the pen touches the screen (the median: 56 ms at interface size Large with color off, 69 ms at Medium with color on, [Benchmarks](../benchmarks.md)); the panel starts drawing about 0.1 s later. While you write, ink is drawn in the panel's pen waveform as solid black lines, and nothing else on the screen is cleaned up under your hand. About a second after you lift the pen, the written area is redrawn in true gray.

The screen does not turn while the pen is on it or near it: auto-rotation waits until you lift the pen.

## The e-ink screen

omarkable picks the refresh for you:

- While things change (typing, writing, scrolling), changed areas are drawn fast in black and white.
- Once an area stops changing, it is redrawn in true gray (or in color, if you turned color on). How soon is the refresh level: calm (the default), balanced or crisp. See [Display and power](display-and-power.md).
- A full refresh, with the usual e-ink flash, happens at the start and now and then when the screen is quiet.

If you see ghosting (faint traces of earlier screens):

1. Press Super+Ctrl+R, or open Settings > Display & power > Full refresh now.
2. Expected: the screen flashes once and comes back clean.

The speedometer glyph in the bar opens the refresh level's panel (Calm, Balanced, Crisp, Full refresh now). Super+Ctrl+Alt+R still cycles the drawing mode: auto (the default), always fast, always quality.

## Front light

- Settings > Front light: -, +, Off and Max, in 10% steps.
- Or Super+Ctrl+Up and Super+Ctrl+Down.

## On-screen keyboard

Without the Type Folio, the on-screen keyboard appears by itself when you tap into a text field, and goes away when you leave it. Attach the folio and it goes away too. Menus and launchers are the exception (the Omarchy menu, the Apps grid, a picker): their search line is ready as they open, but the keyboard waits until you tap that line with the pen or a finger, so their rows stay in view. A field you tap in Settings brings it at once, as in any app. To show or hide it yourself:

1. Tap the keyboard button in the bar (next to the app grid button), or press Super+Ctrl+K, or open Settings > Tools > on-screen keyboard.
2. Expected: a keyboard appears on the screen and stays above other windows.
3. Tap the button again to hide it.

The bar's keyboard button shows or hides the keyboard (with a menu or panel open, the tap closes it as well, like any tap outside it). To put the keyboard away while you are typing, tap the round X just above its top right corner. It comes back with the next text field you tap into, a tap on the menu's search line, or the bar's keyboard button.

To keep it from showing by itself, set `OMK_OSK_AUTO=off` in `state/session.conf`.

The keyboard looks and works like the reMarkable's own, on a new install and on a tablet updated from an earlier version alike (nothing to turn on; each part can be turned off from the command line, [Display and power](display-and-power.md#change-it-from-the-command-line)):

- black keys with white letters, the same height at every Interface size (about 62 mm upright, 49 mm on its side);
- Super next to Space, and shortcut keys (Undo, Redo, Copy, Paste, Cut, Select all): a row of them when the tablet is upright, columns at the sides when it lies on its side. Each app gets the shortcut it understands; in a terminal only Copy and Paste act. The Hide key puts the keyboard away (in place of the round X);
- hold a letter for a moment to see its accents, then tap the one you want; hold Shift for Caps Lock;
- in KOReader, Xournal++ and the viewer the keyboard lies over the page instead of making the window smaller.

On a tablet updated from an earlier version, `omarkable update` installs omarkable's prebuilt keyboard program (the layout with its shortcut keys, the long press and the keyboard over the page) when the tablet does not have it yet, with nothing to build on the tablet, and restarts the keyboard.

Settings > Network uses it for Wi-Fi passwords. On the lock screen the PIN pad works by touch, but a passphrase needs the Type Folio.
