/* omarkable: a steady text caret for Qt apps on the e-ink panel (an LD_PRELOAD shim; no Qt headers,
 * no upstream file changed). QStyleHints::cursorFlashTime() answers 0, which Qt documents as "the
 * cursor does not blink". Why: with Qt's default (1000 ms) a focused text field redraws and commits
 * its WHOLE window twice a second while nothing else changes (Omawrite on Qt Quick's software
 * renderer: 2 full-window commits/s, +580 mW on the tablet; apps/defaults/lib/README.md).
 * GTK and foot already run without a blink (rootfs/config/gtk-3.0/settings.ini, foot.ini).
 * The symbol is public Qt API (binary compatible across Qt 6), so the shim needs no rebuild per Qt
 * release. It removes itself from LD_PRELOAD at load, so programs the app starts (a browser for a
 * link) do not inherit it: only its own entry goes (by file name), every other entry and the separators
 * around them stay as written (glibc splits LD_PRELOAD on colons and spaces). Build:
 * apps/defaults/lib/build.sh. */
#include <stdlib.h>
#include <string.h>

int _ZNK11QStyleHints15cursorFlashTimeEv(const void *self)
{
    (void)self;
    return 0;
}

static int omk_noblink_is_me(const char *t, size_t l)
{
    static const char me[] = "omk-qt-noblink.so";
    const size_t ml = sizeof me - 1;
    if (l < ml || memcmp(t + l - ml, me, ml) != 0) return 0;
    return l == ml || t[l - ml - 1] == '/';
}

__attribute__((constructor)) static void omk_noblink_unexport(void)
{
    static const char seps[] = ": ";
    const char *p = getenv("LD_PRELOAD"), *s, *tok;
    char out[4096];
    size_t n, o = 0, sep, l;
    int removed = 0;
    if (!p) return;
    n = strlen(p);
    if (n >= sizeof out) return;
    /* Each kept entry keeps the separator run written before it (the first kept one none). */
    for (s = p; *s; ) {
        sep = strspn(s, seps);
        tok = s + sep;
        l = strcspn(tok, seps);
        if (l == 0) break;
        if (omk_noblink_is_me(tok, l)) removed = 1;
        else {
            if (o) { memcpy(out + o, s, sep); o += sep; }
            memcpy(out + o, tok, l);
            o += l;
        }
        s = tok + l;
    }
    if (!removed) return;
    out[o] = 0;
    if (o) setenv("LD_PRELOAD", out, 1);
    else unsetenv("LD_PRELOAD");
}
