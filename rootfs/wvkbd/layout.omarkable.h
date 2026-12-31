/* omarkable's own wvkbd layout (built as wvkbd-omarkable: `make LAYOUT=omarkable` in the pinned wvkbd
 * 0.21.1 tree with these three files copied in; rootfs/wvkbd/build-wvkbd.sh). Used while the developer
 * switch osk-layout is on (rootfs/bin/omarkable-osk); wvkbd-mobintl stays the keyboard otherwise.
 * The switches: docs/development.md, Developer switches.
 *
 * - Super sits next to Space in both orientations (a one-shot modifier as wvkbd's other modifiers:
 *   Super then Space opens the app grid, Super then Return a terminal).
 * - No Compose key on the letters (a stray tap beside the layer key opened a letter's alternates);
 *   the letters carry their alternates layers (Acc*) for a long press (osk-longpress, a wvkbd patch).
 * - Portrait: a shortcut row above four letter rows (10 units per row). Landscape: the shortcuts fold
 *   into two side columns of two keys each (15 units per row), so it keeps four rows.
 * - The shortcut keys send keysyms of wvkbd's own keymap: Undo, Redo, XF86Copy, XF86Paste, XF86Cut,
 *   XF86Launch8 (Select all) and XF86Launch9 (Hide). sway binds them while osk-shortcuts is on
 *   (omarkable-osk keys -> omarkable-key); off, they reach the app as plain keys.
 * - Labels are plain text or common symbols in DejaVu Sans; every key is drawn without rounding
 *   (config.omarkable.h), so the panel shows only black and white.
 *
 * Copyright omarkable contributors. GPL-3.0-or-later, as wvkbd (it is compiled into wvkbd).
 */
#define KBD_PIXEL_HEIGHT 240
#define KBD_PIXEL_LANDSCAPE_HEIGHT 120
#define KBD_KEY_BORDER 1

#include <linux/input-event-codes.h>

enum layout_id {
	OmkFull = 0,
	OmkSym,
	OmkSym2,
	OmkLand,
	OmkLandSym,
	OmkLandSym2,
	AccA, AccC, AccD, AccE, AccG, AccI, AccL, AccN, AccO, AccR, AccS, AccT, AccU, AccY, AccZ,
	Index,
	NumLayouts,
};

static struct key keys_omk_full[], keys_omk_sym[], keys_omk_sym2[], keys_omk_land[],
  keys_omk_land_sym[], keys_omk_land_sym2[], keys_acc_a[], keys_acc_c[], keys_acc_d[], keys_acc_e[],
  keys_acc_g[], keys_acc_i[], keys_acc_l[], keys_acc_n[], keys_acc_o[], keys_acc_r[], keys_acc_s[],
  keys_acc_t[], keys_acc_u[], keys_acc_y[], keys_acc_z[], keys_omk_index[];

static struct layout layouts[NumLayouts] = {
  [OmkFull] = {keys_omk_full, "latin", "omarkable", true},
  [OmkSym] = {keys_omk_sym, "latin", "omarkable-sym", false},
  [OmkSym2] = {keys_omk_sym2, "latin", "omarkable-sym2", false},
  [OmkLand] = {keys_omk_land, "latin", "omarkable-landscape", true},
  [OmkLandSym] = {keys_omk_land_sym, "latin", "omarkable-landscape-sym", false},
  [OmkLandSym2] = {keys_omk_land_sym2, "latin", "omarkable-landscape-sym2", false},
  [AccA] = {keys_acc_a, "latin"},
  [AccC] = {keys_acc_c, "latin"},
  [AccD] = {keys_acc_d, "latin"},
  [AccE] = {keys_acc_e, "latin"},
  [AccG] = {keys_acc_g, "latin"},
  [AccI] = {keys_acc_i, "latin"},
  [AccL] = {keys_acc_l, "latin"},
  [AccN] = {keys_acc_n, "latin"},
  [AccO] = {keys_acc_o, "latin"},
  [AccR] = {keys_acc_r, "latin"},
  [AccS] = {keys_acc_s, "latin"},
  [AccT] = {keys_acc_t, "latin"},
  [AccU] = {keys_acc_u, "latin"},
  [AccY] = {keys_acc_y, "latin"},
  [AccZ] = {keys_acc_z, "latin"},
  [Index] = {keys_omk_index, "latin", "index", false},
};

/* the shortcut keys, the same in every layer and both orientations */
#define K_ESC {"Esc", "Esc", 1.0, Code, KEY_ESC, .scheme = 1}
#define K_TAB {"Tab", "Tab", 1.0, Code, KEY_TAB, .scheme = 1}
#define K_UNDO {"Undo", "Undo", 1.0, Code, KEY_UNDO, .scheme = 1}
#define K_REDO {"Redo", "Redo", 1.0, Code, KEY_REDO, .scheme = 1}
#define K_COPY {"Copy", "Copy", 1.0, Code, KEY_COPY, .scheme = 1}
#define K_PASTE {"Paste", "Paste", 1.0, Code, KEY_PASTE, .scheme = 1}
#define K_CUT {"Cut", "Cut", 1.0, Code, KEY_CUT, .scheme = 1}
#define K_ALL {"All", "All", 1.0, Code, KEY_F17, .scheme = 1}   /* XF86Launch8: Select all */
#define K_HIDE(w) {"Hide", "Hide", w, Code, KEY_F18, .scheme = 1} /* XF86Launch9: hide the keyboard */
#define K_LEFT {"←", "←", 1.0, Code, KEY_LEFT, .scheme = 1}
#define K_RIGHT {"→", "→", 1.0, Code, KEY_RIGHT, .scheme = 1}
#define K_UP {"↑", "↑", 1.0, Code, KEY_UP, .scheme = 1}
#define K_DOWN {"↓", "↓", 1.0, Code, KEY_DOWN, .scheme = 1}
#define K_CTRL {"Ctrl", "Ctrl", 1.0, Mod, Ctrl, .scheme = 1}
#define K_ALT {"Alt", "Alt", 1.0, Mod, Alt, .scheme = 1}
#define K_SUPER {"Super", "Super", 1.0, Mod, Super, .scheme = 1}
#define K_SHIFT(w) {"⇧", "⇫", w, Mod, Shift, .scheme = 1}
#define K_BKSP(w) {"⌫", "⌫", w, Code, KEY_BACKSPACE, .scheme = 1}
#define K_ENTER(w) {"Enter", "Enter", w, Code, KEY_ENTER, .scheme = 1}
#define K_SPACE(w) {"", "Tab", w, Code, KEY_SPACE}
#define K_PAD(w) {"", "", w, Pad}
#define K_TO(l, w, dest) {l, l, w, Layout, 0, &layouts[dest], .scheme = 1}
#define K_ABC(w) {"abc", "abc", w, BackLayer, .scheme = 1}
#define K_SHORTCUT_ROW K_ESC, K_TAB, K_UNDO, K_REDO, K_COPY, K_PASTE, K_ALL, K_LEFT, K_RIGHT, K_HIDE(1.0)
#define END_ROW {"", "", 0.0, EndRow}
#define LAST {"", "", 0.0, Last}
#define SYM(c, s, code) {c, s, 1.0, Code, code}
#define SHIFTED(c, code) {c, c, 1.0, Code, code, 0, Shift}
#define UNI(c, u) {c, c, 1.0, Copy, u, 0, u}

/* the letter block's rows 1 to 3 (portrait and landscape share them) */
#define ROW_Q \
  {"q", "Q", 1.0, Code, KEY_Q}, {"w", "W", 1.0, Code, KEY_W}, {"e", "E", 1.0, Code, KEY_E, &layouts[AccE]}, \
  {"r", "R", 1.0, Code, KEY_R, &layouts[AccR]}, {"t", "T", 1.0, Code, KEY_T, &layouts[AccT]}, \
  {"y", "Y", 1.0, Code, KEY_Y, &layouts[AccY]}, {"u", "U", 1.0, Code, KEY_U, &layouts[AccU]}, \
  {"i", "I", 1.0, Code, KEY_I, &layouts[AccI]}, {"o", "O", 1.0, Code, KEY_O, &layouts[AccO]}, \
  {"p", "P", 1.0, Code, KEY_P}
#define ROW_A \
  {"a", "A", 1.0, Code, KEY_A, &layouts[AccA]}, {"s", "S", 1.0, Code, KEY_S, &layouts[AccS]}, \
  {"d", "D", 1.0, Code, KEY_D, &layouts[AccD]}, {"f", "F", 1.0, Code, KEY_F}, \
  {"g", "G", 1.0, Code, KEY_G, &layouts[AccG]}, {"h", "H", 1.0, Code, KEY_H}, {"j", "J", 1.0, Code, KEY_J}, \
  {"k", "K", 1.0, Code, KEY_K}, {"l", "L", 1.0, Code, KEY_L, &layouts[AccL]}
#define ROW_Z \
  {"z", "Z", 1.0, Code, KEY_Z, &layouts[AccZ]}, {"x", "X", 1.0, Code, KEY_X}, \
  {"c", "C", 1.0, Code, KEY_C, &layouts[AccC]}, {"v", "V", 1.0, Code, KEY_V}, {"b", "B", 1.0, Code, KEY_B}, \
  {"n", "N", 1.0, Code, KEY_N, &layouts[AccN]}, {"m", "M", 1.0, Code, KEY_M}
#define COMMA {",", "'", 1.0, Code, KEY_COMMA}
#define PERIOD {".", "?", 1.0, Code, KEY_DOT}

/* ---- portrait: 5 rows of 10 units ---- */
static struct key keys_omk_full[] = {
  K_SHORTCUT_ROW, END_ROW,
  ROW_Q, END_ROW,
  K_PAD(0.5), ROW_A, K_PAD(0.5), END_ROW,
  K_SHIFT(1.5), ROW_Z, K_BKSP(1.5), END_ROW,
  K_TO("123", 1.25, OmkSym), K_CTRL, K_SUPER, K_SPACE(3.5), COMMA, PERIOD, K_ENTER(1.25),
  LAST,
};

static struct key keys_omk_sym[] = {
  K_SHORTCUT_ROW, END_ROW,
  SYM("1", "!", KEY_1), SYM("2", "@", KEY_2), SYM("3", "#", KEY_3), SYM("4", "$", KEY_4),
  SYM("5", "%", KEY_5), SYM("6", "^", KEY_6), SYM("7", "&", KEY_7), SYM("8", "*", KEY_8),
  SYM("9", "(", KEY_9), SYM("0", ")", KEY_0), END_ROW,
  SYM("-", "_", KEY_MINUS), SYM("/", "?", KEY_SLASH), SHIFTED(":", KEY_SEMICOLON), SYM(";", ":", KEY_SEMICOLON),
  SHIFTED("(", KEY_9), SHIFTED(")", KEY_0), SHIFTED("$", KEY_4), SHIFTED("&", KEY_7), SHIFTED("@", KEY_2),
  SHIFTED("\"", KEY_APOSTROPHE), END_ROW,
  K_TO("#+=", 1.5, OmkSym2), SYM(".", ">", KEY_DOT), SYM(",", "<", KEY_COMMA), SHIFTED("?", KEY_SLASH),
  SHIFTED("!", KEY_1), SYM("'", "\"", KEY_APOSTROPHE), SHIFTED("*", KEY_8), SHIFTED("#", KEY_3),
  K_BKSP(1.5), END_ROW,
  K_ABC(1.25), K_ALT, K_SUPER, K_SPACE(2.5), K_UP, K_DOWN, SYM("=", "+", KEY_EQUAL), K_ENTER(1.25),
  LAST,
};

static struct key keys_omk_sym2[] = {
  K_SHORTCUT_ROW, END_ROW,
  {"F1", "F1", 1.0, Code, KEY_F1, .scheme = 1}, {"F2", "F2", 1.0, Code, KEY_F2, .scheme = 1},
  {"F3", "F3", 1.0, Code, KEY_F3, .scheme = 1}, {"F4", "F4", 1.0, Code, KEY_F4, .scheme = 1},
  {"F5", "F5", 1.0, Code, KEY_F5, .scheme = 1}, {"F6", "F6", 1.0, Code, KEY_F6, .scheme = 1},
  {"F7", "F7", 1.0, Code, KEY_F7, .scheme = 1}, {"F8", "F8", 1.0, Code, KEY_F8, .scheme = 1},
  {"F9", "F9", 1.0, Code, KEY_F9, .scheme = 1}, {"F10", "F10", 1.0, Code, KEY_F10, .scheme = 1}, END_ROW,
  {"F11", "F11", 1.0, Code, KEY_F11, .scheme = 1}, {"F12", "F12", 1.0, Code, KEY_F12, .scheme = 1},
  {"Home", "Home", 1.0, Code, KEY_HOME, .scheme = 1}, {"End", "End", 1.0, Code, KEY_END, .scheme = 1},
  {"PgUp", "PgUp", 1.0, Code, KEY_PAGEUP, .scheme = 1}, {"PgDn", "PgDn", 1.0, Code, KEY_PAGEDOWN, .scheme = 1},
  {"Del", "Del", 1.0, Code, KEY_DELETE, .scheme = 1}, {"Ins", "Ins", 1.0, Code, KEY_INSERT, .scheme = 1},
  SYM("`", "~", KEY_GRAVE), SYM("\\", "|", KEY_BACKSLASH), END_ROW,
  K_TO("123", 1.5, OmkSym), SYM("[", "{", KEY_LEFTBRACE), SYM("]", "}", KEY_RIGHTBRACE),
  SHIFTED("{", KEY_LEFTBRACE), SHIFTED("}", KEY_RIGHTBRACE), SHIFTED("<", KEY_COMMA), SHIFTED(">", KEY_DOT),
  SHIFTED("|", KEY_BACKSLASH), K_BKSP(1.5), END_ROW,
  K_ABC(1.5), SHIFTED("~", KEY_GRAVE), SHIFTED("_", KEY_MINUS), UNI("€", 0x20AC), UNI("£", 0x00A3),
  UNI("°", 0x00B0), UNI("§", 0x00A7), SHIFTED("%", KEY_5), K_ENTER(1.5),
  LAST,
};

/* ---- landscape: 4 rows of 15 units (2 + 11 + 2) ---- */
static struct key keys_omk_land[] = {
  K_ESC, K_TAB, ROW_Q, K_BKSP(1.0), K_UNDO, K_REDO, END_ROW,
  K_COPY, K_PASTE, K_PAD(0.5), ROW_A, K_ENTER(1.5), K_CUT, K_ALL, END_ROW,
  K_LEFT, K_RIGHT, K_SHIFT(1.5), ROW_Z, COMMA, PERIOD, K_PAD(0.5), K_UP, K_DOWN, END_ROW,
  K_CTRL, K_ALT, K_TO("123", 1.5, OmkLandSym), K_SUPER, K_SPACE(5.5), SYM("'", "\"", KEY_APOSTROPHE),
  SYM("-", "_", KEY_MINUS), SYM("/", "?", KEY_SLASH), K_HIDE(2.0),
  LAST,
};

static struct key keys_omk_land_sym[] = {
  K_ESC, K_TAB, SYM("1", "!", KEY_1), SYM("2", "@", KEY_2), SYM("3", "#", KEY_3), SYM("4", "$", KEY_4),
  SYM("5", "%", KEY_5), SYM("6", "^", KEY_6), SYM("7", "&", KEY_7), SYM("8", "*", KEY_8),
  SYM("9", "(", KEY_9), SYM("0", ")", KEY_0), K_BKSP(1.0), K_UNDO, K_REDO, END_ROW,
  K_COPY, K_PASTE, SYM("-", "_", KEY_MINUS), SYM("/", "?", KEY_SLASH), SHIFTED(":", KEY_SEMICOLON),
  SYM(";", ":", KEY_SEMICOLON), SHIFTED("(", KEY_9), SHIFTED(")", KEY_0), SHIFTED("$", KEY_4),
  SHIFTED("&", KEY_7), SHIFTED("@", KEY_2), SHIFTED("\"", KEY_APOSTROPHE), K_ENTER(1.0), K_CUT, K_ALL, END_ROW,
  K_LEFT, K_RIGHT, K_TO("#+=", 1.5, OmkLandSym2), SYM(".", ">", KEY_DOT), SYM(",", "<", KEY_COMMA),
  SHIFTED("?", KEY_SLASH), SHIFTED("!", KEY_1), SYM("'", "\"", KEY_APOSTROPHE), SHIFTED("*", KEY_8),
  SHIFTED("#", KEY_3), SHIFTED("%", KEY_5), K_PAD(1.5), K_UP, K_DOWN, END_ROW,
  K_CTRL, K_ALT, K_ABC(1.5), K_SUPER, K_SPACE(5.5), SYM("=", "+", KEY_EQUAL), SHIFTED("+", KEY_EQUAL),
  SHIFTED("_", KEY_MINUS), K_HIDE(2.0),
  LAST,
};

static struct key keys_omk_land_sym2[] = {
  K_ESC, K_TAB, {"F1", "F1", 1.0, Code, KEY_F1, .scheme = 1}, {"F2", "F2", 1.0, Code, KEY_F2, .scheme = 1},
  {"F3", "F3", 1.0, Code, KEY_F3, .scheme = 1}, {"F4", "F4", 1.0, Code, KEY_F4, .scheme = 1},
  {"F5", "F5", 1.0, Code, KEY_F5, .scheme = 1}, {"F6", "F6", 1.0, Code, KEY_F6, .scheme = 1},
  {"F7", "F7", 1.0, Code, KEY_F7, .scheme = 1}, {"F8", "F8", 1.0, Code, KEY_F8, .scheme = 1},
  {"F9", "F9", 1.0, Code, KEY_F9, .scheme = 1}, {"F10", "F10", 1.0, Code, KEY_F10, .scheme = 1},
  K_BKSP(1.0), K_UNDO, K_REDO, END_ROW,
  K_COPY, K_PASTE, {"F11", "F11", 1.0, Code, KEY_F11, .scheme = 1}, {"F12", "F12", 1.0, Code, KEY_F12, .scheme = 1},
  {"Home", "Home", 1.0, Code, KEY_HOME, .scheme = 1}, {"End", "End", 1.0, Code, KEY_END, .scheme = 1},
  {"PgUp", "PgUp", 1.0, Code, KEY_PAGEUP, .scheme = 1}, {"PgDn", "PgDn", 1.0, Code, KEY_PAGEDOWN, .scheme = 1},
  {"Del", "Del", 1.0, Code, KEY_DELETE, .scheme = 1}, {"Ins", "Ins", 1.0, Code, KEY_INSERT, .scheme = 1},
  SYM("`", "~", KEY_GRAVE), SYM("\\", "|", KEY_BACKSLASH), K_ENTER(1.0), K_CUT, K_ALL, END_ROW,
  K_LEFT, K_RIGHT, K_TO("123", 1.5, OmkLandSym), SYM("[", "{", KEY_LEFTBRACE), SYM("]", "}", KEY_RIGHTBRACE),
  SHIFTED("{", KEY_LEFTBRACE), SHIFTED("}", KEY_RIGHTBRACE), SHIFTED("<", KEY_COMMA), SHIFTED(">", KEY_DOT),
  SHIFTED("|", KEY_BACKSLASH), SHIFTED("^", KEY_6), K_PAD(1.5), K_UP, K_DOWN, END_ROW,
  K_CTRL, K_ALT, K_ABC(1.5), K_SUPER, K_SPACE(5.5), UNI("€", 0x20AC), UNI("£", 0x00A3), UNI("°", 0x00B0),
  K_HIDE(2.0),
  LAST,
};

/* ---- a letter's alternates (stock reMarkable's lists, plus the Central European letters) ---- */
#define ACC(l, u, cl, cu) {l, u, 1.0, Copy, cl, 0, cu}
#define ACC_TAIL K_SHIFT(1.5), K_PAD(7.0), K_ABC(1.5), LAST
static struct key keys_acc_a[] = {
  ACC("à", "À", 0x00E0, 0x00C0), ACC("á", "Á", 0x00E1, 0x00C1), ACC("â", "Â", 0x00E2, 0x00C2),
  ACC("ä", "Ä", 0x00E4, 0x00C4), ACC("æ", "Æ", 0x00E6, 0x00C6), ACC("ã", "Ã", 0x00E3, 0x00C3),
  ACC("å", "Å", 0x00E5, 0x00C5), ACC("ā", "Ā", 0x0101, 0x0100), K_PAD(2.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_c[] = {
  ACC("ç", "Ç", 0x00E7, 0x00C7), ACC("ć", "Ć", 0x0107, 0x0106), ACC("č", "Č", 0x010D, 0x010C),
  K_PAD(7.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_d[] = {
  ACC("ð", "Ð", 0x00F0, 0x00D0), ACC("đ", "Đ", 0x0111, 0x0110), ACC("ď", "Ď", 0x010F, 0x010E),
  K_PAD(7.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_e[] = {
  ACC("è", "È", 0x00E8, 0x00C8), ACC("é", "É", 0x00E9, 0x00C9), ACC("ê", "Ê", 0x00EA, 0x00CA),
  ACC("ë", "Ë", 0x00EB, 0x00CB), ACC("ē", "Ē", 0x0113, 0x0112), ACC("ė", "Ė", 0x0117, 0x0116),
  ACC("ę", "Ę", 0x0119, 0x0118), ACC("ě", "Ě", 0x011B, 0x011A), K_PAD(2.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_g[] = { ACC("ğ", "Ğ", 0x011F, 0x011E), K_PAD(9.0), END_ROW, ACC_TAIL };
static struct key keys_acc_i[] = {
  ACC("ì", "Ì", 0x00EC, 0x00CC), ACC("í", "Í", 0x00ED, 0x00CD), ACC("î", "Î", 0x00EE, 0x00CE),
  ACC("ï", "Ï", 0x00EF, 0x00CF), ACC("ī", "Ī", 0x012B, 0x012A), ACC("į", "Į", 0x012F, 0x012E),
  K_PAD(4.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_l[] = {
  ACC("ł", "Ł", 0x0142, 0x0141), ACC("ľ", "Ľ", 0x013E, 0x013D), K_PAD(8.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_n[] = {
  ACC("ñ", "Ñ", 0x00F1, 0x00D1), ACC("ń", "Ń", 0x0144, 0x0143), ACC("ň", "Ň", 0x0148, 0x0147),
  K_PAD(7.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_o[] = {
  ACC("ò", "Ò", 0x00F2, 0x00D2), ACC("ó", "Ó", 0x00F3, 0x00D3), ACC("ô", "Ô", 0x00F4, 0x00D4),
  ACC("ö", "Ö", 0x00F6, 0x00D6), ACC("õ", "Õ", 0x00F5, 0x00D5), ACC("ø", "Ø", 0x00F8, 0x00D8),
  ACC("ō", "Ō", 0x014D, 0x014C), ACC("œ", "Œ", 0x0153, 0x0152), K_PAD(2.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_r[] = { ACC("ř", "Ř", 0x0159, 0x0158), K_PAD(9.0), END_ROW, ACC_TAIL };
static struct key keys_acc_s[] = {
  ACC("ß", "ß", 0x00DF, 0x00DF), ACC("ś", "Ś", 0x015B, 0x015A), ACC("š", "Š", 0x0161, 0x0160),
  K_PAD(7.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_t[] = {
  ACC("þ", "Þ", 0x00FE, 0x00DE), ACC("ť", "Ť", 0x0165, 0x0164), K_PAD(8.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_u[] = {
  ACC("ù", "Ù", 0x00F9, 0x00D9), ACC("ú", "Ú", 0x00FA, 0x00DA), ACC("û", "Û", 0x00FB, 0x00DB),
  ACC("ü", "Ü", 0x00FC, 0x00DC), ACC("ū", "Ū", 0x016B, 0x016A), ACC("ů", "Ů", 0x016F, 0x016E),
  K_PAD(4.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_y[] = {
  ACC("ý", "Ý", 0x00FD, 0x00DD), ACC("ÿ", "Ÿ", 0x00FF, 0x0178), K_PAD(8.0), END_ROW, ACC_TAIL,
};
static struct key keys_acc_z[] = {
  ACC("ž", "Ž", 0x017E, 0x017D), ACC("ź", "Ź", 0x017A, 0x0179), ACC("ż", "Ż", 0x017C, 0x017B),
  K_PAD(7.0), END_ROW, ACC_TAIL,
};

/* wvkbd shows Index after a Compose key and then Space; this layout has no Compose key on its letters */
static struct key keys_omk_index[] = { K_ABC(1.0), K_TO("123", 1.0, OmkSym), LAST };
