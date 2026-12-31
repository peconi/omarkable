/* Host test of the developer switches (src/feat.c) with a fake engine and a fake clock.
 * SPDX-License-Identifier: MIT
 *
 * The fake engine writes the bridge's command log: one line per swap (kind, rectangle, flags). A small
 * model of the bridge's frame and idle paths (main.c take_frame and mirror_loop) drives src/feat.c and
 * src/refresh.c over a fake clock:
 *   - every switch off: the command log of a long random session is byte for byte the log of today's
 *     rule (the pen waveform for small ink, else fast; cleanups by src/refresh.c; the ghost-load flash);
 *   - draw-once: one swap per one-off change (no cleanup after it), the fast path while the pen writes,
 *     a finger is down, a key was typed or the same area changes again;
 *   - flash-on-view: a full refresh only after a view change the user caused, once the screen is quiet,
 *     rate-limited, dropped when the view never settles, never at an idle moment;
 *   - color-ink-final: color ink drawn once with the color-ink flag, no color pass after the lift. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "feat.h"
#include "refresh.h"

static int passes, fails;
#define CHECK(c, ...)                                                                                        \
    do {                                                                                                     \
        if (c) passes++;                                                                                     \
        else {                                                                                               \
            fails++;                                                                                         \
            printf("FAIL %s:%d: ", __FILE__, __LINE__);                                                      \
            printf(__VA_ARGS__);                                                                             \
            printf("\n");                                                                                    \
        }                                                                                                    \
    } while (0)

#define MS 1000LL
#define INK_FLAGS 0x10

/* ---- the fake engine: the command log ---- */
struct log {
    char buf[1 << 20];
    size_t len;
    int swaps;
};

static void swap(struct log *l, const char *kind, struct omk_rect r, int flags, long long now) {
    l->swaps++;
    if (l->len >= sizeof l->buf - 64) {
        printf("FAIL: the command log is full\n");
        exit(1);
    }
    l->len += (size_t)snprintf(l->buf + l->len, sizeof l->buf - l->len, "%lld %s %d %d %d %d %d\n", now / MS, kind,
                               r.x, r.y, r.w, r.h, flags);
}

static int count(const struct log *l, const char *kind) {
    int n = 0;
    char pat[32];
    snprintf(pat, sizeof pat, " %s ", kind);
    for (const char *p = l->buf; (p = strstr(p, pat)) != NULL; p++) n++;
    return n;
}

/* ---- a model of the bridge around feat.c and refresh.c ---- */
struct sim {
    struct omk_feat f;
    struct omk_rf rf;
    struct log log;
    long long now, last_change, t_input;
    int pen, finger, key, was_pen, legacy, automatic, nav;
    struct omk_rect color_area; /* where the image holds color that may be shown */
};

static int isect(struct omk_rect a, struct omk_rect b) {
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}

static void sim_init(struct sim *s) {
    memset(s, 0, sizeof *s);
    omk_feat_init(&s->f);
    s->rf.idle_ms = 3000;
    s->rf.max_age_ms = 20000;
    s->rf.full_after = 800;
    s->rf.clean_after = 3;
    omk_rf_resize(&s->rf, 2160, 1620);
    s->now = 1000 * MS;
    s->automatic = 1;
}

static void sim_free(struct sim *s) { free(s->rf.tiles); }

/* take_frame's push loop for one changed rectangle. */
static void sim_frame(struct sim *s, struct omk_rect r) {
    int small = r.w <= 640 && r.h <= 640;
    enum omk_feat_push k;
    if (s->legacy) {
        k = s->pen && small ? OMK_PUSH_PEN : OMK_PUSH_FAST; /* today's main.c, verbatim */
    } else {
        struct omk_feat_in in = {s->pen, s->finger, s->key, small, 0, s->automatic, 0, 0};
        in.nav = s->key && s->nav;
        in.page = (long long)r.w * r.h * 4 >= 2160LL * 1620;
        /* main.c scans the image for color only when the switch could use it */
        if (s->f.on[OMK_FEAT_COLOR_INK_FINAL] && ((s->pen && small) || omk_feat_ink_again(&s->f, r, s->now)))
            in.color = isect(r, s->color_area);
        k = omk_feat_plan(&s->f, &in, r, s->now);
    }
    switch (k) {
    case OMK_PUSH_FAST: swap(&s->log, "fast", r, 0, s->now); omk_rf_changed(&s->rf, r, s->now); break;
    case OMK_PUSH_PEN: swap(&s->log, "pen", r, 0, s->now); omk_rf_changed(&s->rf, r, s->now); break;
    case OMK_PUSH_FINAL:
        swap(&s->log, isect(r, s->color_area) ? "color" : "gray", r, 0, s->now);
        omk_rf_cover(&s->rf, r);
        omk_rf_cleaned(&s->rf, r);
        break;
    case OMK_PUSH_INK:
        swap(&s->log, "ink", r, INK_FLAGS, s->now);
        omk_rf_cover(&s->rf, r);
        omk_rf_cleaned(&s->rf, r);
        break;
    case OMK_PUSH_REINK:
        swap(&s->log, "inkagain", r, INK_FLAGS, s->now);
        omk_rf_cover(&s->rf, r);
        omk_rf_cleaned(&s->rf, r);
        break;
    }
    if (!s->legacy) omk_feat_view_frame(&s->f, s->now);
    s->last_change = s->now;
}

static void full_refresh(struct sim *s, const char *why) {
    swap(&s->log, why, (struct omk_rect){0, 0, 2160, 1620}, 1, s->now);
    omk_rf_reset(&s->rf);
}

/* mirror_loop's idle path, in 10 ms steps. */
static void sim_idle(struct sim *s, int ms) {
    for (int t = 0; t < ms; t += 10) {
        s->now += 10 * MS;
        int busy = s->pen || s->finger, ended = s->was_pen && !s->pen;
        s->was_pen = s->pen;
        if (s->rf.n_pending) {
            struct omk_rect r[OMK_RF_MAX_PENDING];
            int clean[OMK_RF_MAX_PENDING];
            int n = omk_rf_take_due(&s->rf, s->now, busy, ended, r, clean, OMK_RF_MAX_PENDING);
            for (int i = 0; i < n; i++) {
                int col = isect(r[i], s->color_area);
                if (!clean[i] && !col) continue;
                swap(&s->log, col ? "color" : "gray", r[i], 0, s->now);
                omk_rf_cleaned(&s->rf, r[i]);
            }
        }
        if (!s->legacy && omk_feat_view_due(&s->f, s->now, busy)) {
            full_refresh(s, "view");
            omk_feat_view_done(&s->f, s->now);
        }
        if ((s->legacy || omk_feat_idle_full_ok(&s->f)) && omk_rf_full_due(&s->rf, s->now, s->last_change, busy))
            full_refresh(s, "full");
    }
}

static void sim_view(struct sim *s) {
    if (!s->legacy) omk_feat_view(&s->f, s->now, s->t_input);
}

static struct omk_rect R(int x, int y, int w, int h) { return (struct omk_rect){x, y, w, h}; }

/* ---- every switch off: today's command log, byte for byte ---- */
static unsigned rnd_state = 12345;
static int rnd(int n) {
    rnd_state = rnd_state * 1103515245u + 12345u;
    return (int)((rnd_state >> 16) % (unsigned)n);
}

static void random_session(struct sim *s, unsigned seed) {
    rnd_state = seed;
    for (int i = 0; i < 3000; i++) {
        s->pen = rnd(4) == 0;
        s->finger = !s->pen && rnd(5) == 0;
        s->key = rnd(3) == 0;
        if (s->pen || s->finger || s->key) s->t_input = s->now;
        int w = 1 + rnd(rnd(4) ? 300 : 2160), h = 1 + rnd(rnd(4) ? 300 : 1620);
        sim_frame(s, R(rnd(2160 - w + 1), rnd(1620 - h + 1), w, h));
        if (rnd(6) == 0) sim_view(s);
        sim_idle(s, rnd(8) == 0 ? 10 * rnd(900) : 10 * rnd(40));
    }
    s->pen = s->finger = 0;
    sim_idle(s, 30000);
}

static void test_off_is_today_byte_for_byte(void) {
    static struct sim today, off;
    for (unsigned seed = 1; seed <= 4; seed++) {
        sim_init(&today);
        today.legacy = 1;
        sim_init(&off);
        random_session(&today, seed);
        random_session(&off, seed);
        CHECK(today.log.len > 1000 && today.log.len == off.log.len && !memcmp(today.log.buf, off.log.buf, today.log.len),
              "seed %u: the switches off changed the command log (%zu vs %zu bytes)", seed, today.log.len,
              off.log.len);
        CHECK(count(&today.log, "full") > 0 && count(&today.log, "gray") > 0 && count(&today.log, "pen") > 0,
              "seed %u: the session exercised fast, pen, cleanups and the ghost-load flash", seed);
        CHECK(count(&off.log, "view") == 0 && count(&off.log, "ink") == 0, "seed %u: nothing new with the switches off",
              seed);
        sim_free(&today);
        sim_free(&off);
    }
}

/* ---- the registry ---- */
static void test_registry(void) {
    struct omk_feat f;
    char w[128];
    omk_feat_init(&f);
    for (int i = 0; i < OMK_FEAT_N; i++) CHECK(!f.on[i], "switch %s is off by default", omk_feat_names[i]);
    omk_feat_words(&f, w, sizeof w);
    CHECK(!strcmp(w, "draw-once=0 flash-on-view=0 color-ink-final=0"), "status words: %s", w);
    CHECK(omk_feat_index("draw-once") == OMK_FEAT_DRAW_ONCE && omk_feat_index("DRAW_ONCE") == OMK_FEAT_DRAW_ONCE &&
              omk_feat_index("flash_on_view") == OMK_FEAT_FLASH_ON_VIEW &&
              omk_feat_index("COLOR_INK_FINAL") == OMK_FEAT_COLOR_INK_FINAL,
          "names in both spellings");
    CHECK(omk_feat_index("bogus") < 0 && omk_feat_index("") < 0 && omk_feat_index("draw-onc") < 0, "unknown names");
    CHECK(omk_feat_set(&f, "bogus", 1) < 0, "an unknown switch is refused");
    CHECK(omk_feat_set(&f, "flash-on-view", 1) == 0 && f.on[OMK_FEAT_FLASH_ON_VIEW], "one switch on");
    omk_feat_words(&f, w, sizeof w);
    CHECK(!strcmp(w, "draw-once=0 flash-on-view=1 color-ink-final=0"), "only that one: %s", w);
}

/* ---- draw-once ---- */
static void test_draw_once(void) {
    static struct sim s;
    /* A tap opens a menu: today a fast pass and a gray pass; draw-once: one final pass, nothing after. */
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "draw-once", on);
        s.t_input = s.now; /* the tap, finger already up */
        sim_frame(&s, R(100, 100, 400, 600));
        sim_idle(&s, 25000);
        if (on)
            CHECK(s.log.swaps == 1 && count(&s.log, "gray") == 1, "draw-once: one update per one-off change:\n%s",
                  s.log.buf);
        else
            CHECK(s.log.swaps == 2 && count(&s.log, "fast") == 1 && count(&s.log, "gray") == 1,
                  "off: fast then gray:\n%s", s.log.buf);
        sim_free(&s);
    }
    /* A one-off change in a color zone goes out in color at once. */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    s.color_area = R(0, 0, 2160, 60);
    sim_frame(&s, R(0, 0, 300, 50));
    sim_idle(&s, 25000);
    CHECK(s.log.swaps == 1 && count(&s.log, "color") == 1, "color once:\n%s", s.log.buf);
    sim_free(&s);
    /* Interactions keep the fast path: typing, a finger scroll, the pen, policy fast or quality. */
    struct {
        int pen, finger, key, automatic;
        const char *want;
    } cases[] = {{0, 0, 1, 1, "fast"}, {0, 1, 0, 1, "fast"}, {1, 0, 0, 1, "pen"}, {0, 0, 0, 0, "fast"}};
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        sim_init(&s);
        omk_feat_set(&s.f, "draw-once", 1);
        s.pen = cases[i].pen, s.finger = cases[i].finger, s.key = cases[i].key, s.automatic = cases[i].automatic;
        sim_frame(&s, R(500, 500, 200, 40));
        CHECK(s.log.swaps == 1 && count(&s.log, cases[i].want) == 1, "case %zu: %s:\n%s", i, cases[i].want, s.log.buf);
        sim_free(&s);
    }
    /* The same area again (an animation, terminal output), or the next character beside it: fast, and for
     * the hold after it; a change after a quiet hold is a one-off again. */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    sim_frame(&s, R(500, 500, 20, 40));   /* first key echo after a pause: one-off */
    sim_idle(&s, 150);
    sim_frame(&s, R(520, 500, 20, 40));   /* the next character beside it */
    sim_idle(&s, 150);
    sim_frame(&s, R(1500, 900, 20, 40));  /* elsewhere, but within the hold */
    sim_idle(&s, 600);
    sim_frame(&s, R(100, 1200, 300, 300)); /* quiet for longer than the hold: one-off */
    CHECK(s.log.swaps == 4 && count(&s.log, "fast") == 2 && count(&s.log, "gray") == 2,
          "again, near, hold, then one-off:\n%s", s.log.buf);
    sim_free(&s);
    /* A one-off over pending fast updates covers them: no later cleanup redraws the menu. */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    s.key = 1;
    sim_frame(&s, R(200, 300, 30, 40)); /* typed: fast, pending */
    s.key = 0;
    sim_idle(&s, 600);
    sim_frame(&s, R(100, 100, 800, 800)); /* a menu over it */
    sim_idle(&s, 25000);
    CHECK(s.log.swaps == 2 && count(&s.log, "fast") == 1 && count(&s.log, "gray") == 1, "covered:\n%s", s.log.buf);
    sim_free(&s);
}

/* ---- flash-on-view ---- */
static void test_flash_on_view(void) {
    static struct sim s;
    /* A view change nobody caused (no input for 10 s): no flash. Off: never a view flash. */
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "flash-on-view", on);
        s.t_input = s.now;
        sim_idle(&s, 10000);
        sim_view(&s);
        sim_frame(&s, R(0, 0, 2160, 1500));
        sim_idle(&s, 10000);
        CHECK(count(&s.log, "view") == 0, "on=%d: not the user's: no flash:\n%s", on, s.log.buf);
        /* a tap, then the view change */
        s.t_input = s.now;
        sim_idle(&s, 100);
        sim_view(&s);
        sim_frame(&s, R(0, 0, 2160, 1500));
        sim_idle(&s, 300);
        sim_frame(&s, R(0, 200, 1000, 800)); /* the view finishes drawing */
        long long t_last = s.now;
        sim_idle(&s, 590);
        CHECK(count(&s.log, "view") == 0, "on=%d: not before the screen is quiet:\n%s", on, s.log.buf);
        sim_idle(&s, 20);
        CHECK(count(&s.log, "view") == on, "on=%d: one flash %lld ms after the last frame:\n%s", on,
              (s.now - t_last) / MS, s.log.buf);
        sim_idle(&s, 10000);
        CHECK(count(&s.log, "view") == on, "on=%d: only one", on);
        if (on) CHECK(s.f.view_flashes == 1 && s.f.views_ignored == 1, "counters %lu %lu", s.f.view_flashes, s.f.views_ignored);
        sim_free(&s);
    }
    /* Rate limit: a second view 1 s after a flash waits for the gap. */
    sim_init(&s);
    omk_feat_set(&s.f, "flash-on-view", 1);
    s.t_input = s.now;
    sim_view(&s);
    sim_frame(&s, R(0, 0, 2160, 1500));
    sim_idle(&s, 1000);
    CHECK(count(&s.log, "view") == 1, "first flash:\n%s", s.log.buf);
    s.t_input = s.now;
    sim_view(&s);
    sim_frame(&s, R(0, 0, 2160, 1500));
    long long t_flash = s.f.t_flash;
    sim_idle(&s, 1500);
    CHECK(count(&s.log, "view") == 1, "the second waits for the gap");
    sim_idle(&s, 1200);
    CHECK(count(&s.log, "view") == 2 && s.f.t_flash - t_flash >= 3000 * MS, "then flashes %lld ms after the first",
          (s.f.t_flash - t_flash) / MS);
    sim_free(&s);
    /* A view that never settles (a video) is dropped, never flashed later; a pen or finger down waits. */
    sim_init(&s);
    omk_feat_set(&s.f, "flash-on-view", 1);
    s.t_input = s.now;
    sim_view(&s);
    for (int i = 0; i < 60; i++) {
        sim_frame(&s, R(0, 0, 800, 600));
        sim_idle(&s, 100);
    }
    sim_idle(&s, 10000);
    CHECK(count(&s.log, "view") == 0 && s.f.views_dropped == 1, "dropped:\n%s", s.log.buf);
    s.t_input = s.now;
    sim_view(&s);
    s.finger = 1;
    sim_idle(&s, 2000);
    CHECK(count(&s.log, "view") == 0, "no flash under a finger");
    s.finger = 0;
    sim_idle(&s, 1000);
    CHECK(count(&s.log, "view") == 1, "after it lifts");
    CHECK(omk_feat_view_next_ms(&s.f, s.now) == -1, "nothing pending");
    sim_free(&s);
    /* Never at an idle moment: the ghost load's flash is off with the switch on. */
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "flash-on-view", on);
        for (int i = 0; i < 900; i++) {
            sim_frame(&s, R(0, 0, 1000, 1000));
            omk_rf_cleaned(&s.rf, R(0, 0, 1000, 1000));
        }
        sim_idle(&s, 30000);
        CHECK(count(&s.log, "full") == !on, "on=%d: the idle flash %s:\n%.300s", on, on ? "is off" : "stays",
              s.log.buf);
        sim_free(&s);
    }
}

/* ---- color-ink-final ---- */
static void test_color_ink_final(void) {
    static struct sim s;
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "color-ink-final", on);
        s.color_area = R(0, 0, 2160, 1620); /* a color app's window */
        s.pen = 1;
        for (int i = 0; i < 10; i++) {
            sim_frame(&s, R(300 + 10 * i, 300, 12, 12));
            sim_idle(&s, 10);
        }
        s.pen = 0;
        sim_idle(&s, 25000);
        if (on)
            CHECK(s.log.swaps == 10 && count(&s.log, "ink") == 10 && count(&s.log, "color") == 0,
                  "color ink final at once, no pass after the lift:\n%s", s.log.buf);
        else
            CHECK(count(&s.log, "pen") == 10 && count(&s.log, "color") >= 1, "off: pen, then a color pass:\n%s",
                  s.log.buf);
        sim_free(&s);
    }
    /* An engine that drops color in the pen waveform (the OS 3.27 swapBuffers draws color only in modes 3
     * to 5): color ink stays on today's pen path and keeps its color pass after the lift, never gray ink
     * that nothing redraws in color. */
    sim_init(&s);
    omk_feat_set(&s.f, "color-ink-final", 1);
    s.f.ink_mono = 1;
    s.color_area = R(0, 0, 2160, 1620);
    s.pen = 1;
    for (int i = 0; i < 10; i++) {
        sim_frame(&s, R(300 + 10 * i, 300, 12, 12));
        sim_idle(&s, 10);
    }
    s.pen = 0;
    sim_idle(&s, 25000);
    CHECK(count(&s.log, "ink") == 0 && count(&s.log, "pen") == 10 && count(&s.log, "color") >= 1 &&
              s.f.ink_pushes == 0,
          "pen waveform without color: pen, then the color pass:\n%s", s.log.buf);
    sim_free(&s);
    /* Ink without color stays today's pen path; so does a change while the pen does not write. */
    sim_init(&s);
    omk_feat_set(&s.f, "color-ink-final", 1);
    s.color_area = R(0, 0, 100, 100);
    s.pen = 1;
    sim_frame(&s, R(500, 500, 12, 12));
    s.pen = 0;
    sim_frame(&s, R(10, 10, 20, 20));
    CHECK(count(&s.log, "pen") == 1 && count(&s.log, "fast") == 1 && count(&s.log, "ink") == 0, "gray ink:\n%s",
          s.log.buf);
    sim_free(&s);
}

/* switchfix item 2: night1 found KOReader's page turns by key unchanged by draw-once (8 turns: fast 8,
 * gray 9, final 1), because any key within 400 ms kept the fast path. */
static void test_page_turn_by_key(void) {
    static struct sim s;
    CHECK(omk_feat_key_class(104) == OMK_KEY_NAV && omk_feat_key_class(109) == OMK_KEY_NAV &&
              omk_feat_key_class(57) == OMK_KEY_NAV && omk_feat_key_class(106) == OMK_KEY_NAV &&
              omk_feat_key_class(105) == OMK_KEY_NAV && omk_feat_key_class(103) == OMK_KEY_NAV &&
              omk_feat_key_class(108) == OMK_KEY_NAV,
          "Page Up/Down, space and the arrows turn pages");
    CHECK(omk_feat_key_class(30) == OMK_KEY_TYPE && omk_feat_key_class(28) == OMK_KEY_TYPE &&
              omk_feat_key_class(14) == OMK_KEY_TYPE,
          "a letter, Enter and Backspace type");
    CHECK(omk_feat_key_class(42) == OMK_KEY_MOD && omk_feat_key_class(29) == OMK_KEY_MOD &&
              omk_feat_key_class(125) == OMK_KEY_MOD,
          "Shift, Ctrl and Meta are modifiers (Shift+Space turns back)");
    struct omk_rect page = R(0, 60, 2160, 1560);
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "draw-once", on);
        for (int i = 0; i < 8; i++) { /* 8 page turns by key, 1 s apart */
            s.key = 1;
            s.nav = 1;
            sim_frame(&s, page);
            sim_idle(&s, 400);
            s.key = 0;
            sim_idle(&s, 600);
        }
        sim_idle(&s, 25000);
        if (on)
            CHECK(count(&s.log, "gray") == 8 && count(&s.log, "fast") == 0 && s.log.swaps == 8 && s.f.nav_finals == 8,
                  "draw-once: 8 key page turns, each drawn once in its final mode:\n%s", s.log.buf);
        else
            CHECK(count(&s.log, "fast") == 8 && count(&s.log, "gray") >= 1, "off: fast, then gray:\n%s", s.log.buf);
        sim_free(&s);
    }
    /* page turns by tap: one-off as well */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    for (int i = 0; i < 8; i++) {
        sim_frame(&s, page);
        sim_idle(&s, 1000);
    }
    sim_idle(&s, 25000);
    CHECK(count(&s.log, "gray") == 8 && s.log.swaps == 8, "draw-once: 8 tap page turns, once each:\n%s", s.log.buf);
    sim_free(&s);
    /* real typing keeps the fast path: a letter (even when it scrolls the page), an arrow moving a caret */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    s.key = 1;
    s.nav = 0;
    sim_frame(&s, page);
    sim_idle(&s, 1000);
    s.nav = 1;
    sim_frame(&s, R(500, 500, 20, 30));
    CHECK(count(&s.log, "fast") == 2 && count(&s.log, "gray") == 0,
          "typing: a page-sized change after a letter and a caret move after an arrow stay fast:\n%s", s.log.buf);
    sim_free(&s);
    /* a page turned again within again_ms (held key, an animation): interactive */
    sim_init(&s);
    omk_feat_set(&s.f, "draw-once", 1);
    s.key = 1;
    s.nav = 1;
    sim_frame(&s, page);
    sim_idle(&s, 100);
    sim_frame(&s, page);
    CHECK(count(&s.log, "gray") == 1 && count(&s.log, "fast") == 1, "a page changing again stays fast:\n%s", s.log.buf);
    sim_free(&s);
}

/* switchfix item 3: night1 found color-ink-final still giving 4 color updates after the lift per
 * 4-stroke group. Xournal++ 1.3 re-renders each finished stroke (PageView::elementChanged), a frame
 * covering the stroke's box after the lift: the bridge must take it for the same ink. */
static void test_color_ink_again(void) {
    static struct sim s;
    for (int on = 0; on <= 1; on++) {
        sim_init(&s);
        omk_feat_set(&s.f, "color-ink-final", on);
        s.color_area = R(0, 0, 2160, 1620);
        for (int k = 0; k < 4; k++) { /* 4 strokes, each 800 px long, 0.2 s apart */
            int y = 400 + 150 * k;
            s.pen = 1;
            for (int i = 0; i < 40; i++) {
                sim_frame(&s, R(300 + 20 * i, y, 24, 24));
                sim_idle(&s, 10);
            }
            sim_idle(&s, 60);                    /* the lift; Xournal++'s render job */
            sim_frame(&s, R(298, y - 2, 826, 28)); /* its redraw of the whole stroke */
            sim_idle(&s, 140);
        }
        s.pen = 0;
        sim_idle(&s, 25000);
        if (on)
            CHECK(count(&s.log, "color") == 0 && count(&s.log, "fast") == 0 && count(&s.log, "inkagain") == 4 &&
                      s.f.ink_again == 4,
                  "color-ink-final: the redraw after each lift is the same ink, no color pass:\n%.2000s", s.log.buf);
        else
            CHECK(count(&s.log, "fast") == 4 && count(&s.log, "color") >= 1 && count(&s.log, "inkagain") == 0,
                  "off: today's fast redraw and color pass");
        sim_free(&s);
    }
    /* not the same ink: elsewhere, too late, a key, the switch's pen waveform without color */
    sim_init(&s);
    omk_feat_set(&s.f, "color-ink-final", 1);
    s.color_area = R(0, 0, 2160, 1620);
    s.pen = 1;
    for (int i = 0; i < 10; i++) sim_frame(&s, R(300 + 20 * i, 400, 24, 24));
    s.pen = 0;
    sim_idle(&s, 50);
    sim_frame(&s, R(1200, 900, 700, 300));
    CHECK(count(&s.log, "inkagain") == 0 && count(&s.log, "fast") == 1, "a change outside the ink is no redraw of it");
    s.key = 1;
    sim_frame(&s, R(298, 398, 210, 28));
    s.key = 0;
    CHECK(count(&s.log, "inkagain") == 0, "a change right after a key is typing");
    sim_idle(&s, 1100);
    sim_frame(&s, R(298, 398, 210, 28));
    CHECK(count(&s.log, "inkagain") == 0, "more than ink_after_ms later it is a new change");
    sim_free(&s);
    sim_init(&s);
    omk_feat_set(&s.f, "color-ink-final", 1);
    s.f.ink_mono = 1;
    s.color_area = R(0, 0, 2160, 1620);
    s.pen = 1;
    for (int i = 0; i < 10; i++) sim_frame(&s, R(300 + 20 * i, 400, 24, 24));
    s.pen = 0;
    sim_frame(&s, R(298, 398, 210, 28));
    CHECK(count(&s.log, "inkagain") == 0, "an engine without color in the pen waveform: today's path");
    sim_free(&s);
}

int main(void) {
    test_page_turn_by_key();
    test_color_ink_again();
    test_registry();
    test_off_is_today_byte_for_byte();
    test_draw_once();
    test_flash_on_view();
    test_color_ink_final();
    printf("%d passed, %d failed\n", passes, fails);
    return fails ? 1 : 0;
}
