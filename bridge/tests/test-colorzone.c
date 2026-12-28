/* Host test of the bridge's color zones (bridge/src/colorzone.c): which parts of a damage rectangle get
 * the slower color waveform. Coordinates are compositor buffer pixels of the landscape output at
 * Interface size Medium (2160 x 1620, the bar 77 px high), as on the tablet.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "colorzone.h"

#include <stdio.h>
#include <string.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

enum { W = 2160, H = 1620, BAR = 77 };
static const struct omk_rect bar = {0, 0, W, BAR}, work = {0, BAR, W, H - BAR};

static struct omk_rect R(int x, int y, int w, int h) { return (struct omk_rect){x, y, w, h}; }

static long area(const struct omk_rect *r, int n) {
    long a = 0;
    for (int i = 0; i < n; i++) a += (long)r[i].w * r[i].h;
    return a;
}

static int disjoint(const struct omk_rect *r, int n) {
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j < n; j++) {
            struct omk_rect x = omk_cz_isect(r[i], r[j]);
            if (x.w > 0 && x.h > 0) return 0;
        }
    return 1;
}

static int same(struct omk_rect a, struct omk_rect b) { return a.x == b.x && a.y == b.y && a.w == b.w && a.h == b.h; }

/* His tablet: bar and wallpaper ticked, a terminal floating over the photo. */
static void his_settings(struct omk_cz *cz) {
    memset(cz, 0, sizeof *cz);
    cz->zones[cz->n_zones++] = bar;
    cz->wall[cz->n_wall++] = work;
    cz->covers[cz->n_covers++] = R(500, 400, 1100, 700); /* the terminal */
}

static void test_terminal_over_wallpaper(void) {
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES];
    his_settings(&cz);
    int n = omk_cz_pieces(&cz, R(600, 500, 40, 40), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "a key typed in the terminal over the color wallpaper takes no color pass (got %d pieces)", n);
    n = omk_cz_pieces(&cz, R(100, 200, 50, 50), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(100, 200, 50, 50)), "a change on the visible wallpaper is drawn in color");
    n = omk_cz_pieces(&cz, R(450, 450, 100, 40), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(450, 450, 50, 40)),
          "a change across the terminal's edge: only its wallpaper part in color (%d: %d,%d %dx%d)", n,
          n ? out[0].x : 0, n ? out[0].y : 0, n ? out[0].w : 0, n ? out[0].h : 0);
    n = omk_cz_pieces(&cz, R(10, 10, 30, 30), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(10, 10, 30, 30)), "the bar ticked: its change in color");
}

static void test_bar_unticked(void) {
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES];
    memset(&cz, 0, sizeof cz);
    cz.wall[cz.n_wall++] = work;
    int n = omk_cz_pieces(&cz, R(10, 10, 30, 30), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "wallpaper only: a bar icon's change stays black and white (got %d)", n);
    n = omk_cz_pieces(&cz, R(10, 60, 30, 40), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(10, BAR, 30, 23)), "a change across the bar's edge: the wallpaper part only");
    CHECK(omk_cz_any(&cz), "wallpaper alone counts as a color source");
    memset(&cz, 0, sizeof cz);
    CHECK(!omk_cz_any(&cz), "nothing ticked: no color source");
    n = omk_cz_pieces(&cz, R(0, 0, W, H), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "nothing ticked: no color anywhere");
}

static void test_color_app(void) {
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES];
    memset(&cz, 0, sizeof cz);
    cz.zones[cz.n_zones++] = R(200, 300, 400, 400);       /* the photo viewer, a color app */
    cz.covers[cz.n_covers++] = R(700, 300, 400, 400);     /* a terminal beside it */
    int n = omk_cz_pieces(&cz, R(250, 350, 20, 20), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1, "Apps only: a change in the color app's window in color");
    n = omk_cz_pieces(&cz, R(750, 350, 20, 20), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "Apps only: the terminal beside it stays black and white");
    n = omk_cz_pieces(&cz, R(100, 100, 20, 20), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "Apps only: the wallpaper stays black and white");
    /* a floating terminal over the color app hides it there */
    cz.covers[cz.n_covers++] = R(300, 400, 100, 100);
    n = omk_cz_pieces(&cz, R(320, 420, 20, 20), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "a terminal floating over a color app: typing there stays black and white");
    /* the overlay (open menu) is above every window */
    cz.overlay[cz.n_overlay++] = R(700, BAR, 300, 500);
    n = omk_cz_pieces(&cz, R(720, 350, 20, 20), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1, "the open menu over a terminal is in color");
}

static void test_pieces_disjoint(void) {
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES];
    memset(&cz, 0, sizeof cz);
    cz.zones[cz.n_zones++] = bar;
    cz.zones[cz.n_zones++] = R(200, 300, 400, 400); /* a color app on the wallpaper */
    cz.wall[cz.n_wall++] = work;
    cz.overlay[cz.n_overlay++] = R(150, 250, 100, 100);
    struct omk_rect d = R(150, 50, 500, 500);
    int n = omk_cz_pieces(&cz, d, out, OMK_CZ_MAX_PIECES);
    CHECK(disjoint(out, n), "pieces never overlap (no area drawn twice)");
    CHECK(area(out, n) == (long)d.w * d.h, "bar, wallpaper, app and menu together cover the damage once (%ld of %ld)",
          area(out, n), (long)d.w * d.h);
}

static void test_many_windows(void) {
    /* 24 tiled windows with 8 px gaps: the old session sent the whole workspace past 16 zones */
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES];
    memset(&cz, 0, sizeof cz);
    cz.zones[cz.n_zones++] = bar;
    cz.wall[cz.n_wall++] = work;
    int cw = (W - 8) / 6, ch = (H - BAR - 8) / 4;
    for (int r = 0; r < 4; r++)
        for (int c = 0; c < 6; c++)
            cz.covers[cz.n_covers++] = R(8 + c * cw, BAR + 8 + r * ch, cw - 8, ch - 8);
    int n = omk_cz_pieces(&cz, R(8 + 3 * cw + 20, BAR + 8 + 2 * ch + 20, 30, 30), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "24 windows: a key in one of them still takes no color pass (got %d)", n);
    n = omk_cz_pieces(&cz, R(8 + 3 * cw - 8, BAR + 8 + 2 * ch + 20, 8, 30), out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && area(out, n) == 8 * 30, "24 windows: a change in a gap between them is in color");
    n = omk_cz_pieces(&cz, work, out, OMK_CZ_MAX_PIECES);
    CHECK(n <= OMK_CZ_MAX_PIECES && disjoint(out, n), "a whole-workspace change never overflows the pieces");
}

static void test_uncovered(void) {
    struct omk_cz cz;
    struct omk_rect out[OMK_CZ_MAX_PIECES], old[2] = {R(500, 400, 1100, 700), R(1700, 200, 300, 300)};
    memset(&cz, 0, sizeof cz);
    cz.zones[cz.n_zones++] = bar;
    cz.wall[cz.n_wall++] = work;
    cz.covers[cz.n_covers++] = old[1]; /* the terminal closed, the other window stays */
    int n = omk_cz_uncovered(&cz, old, 2, out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], old[0]), "a closed window: its area of the wallpaper gets a color pass (%d)", n);
    cz.covers[cz.n_covers++] = R(600, 400, 1100, 700); /* ... or it moved 100 px to the right */
    n = omk_cz_uncovered(&cz, old, 2, out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(500, 400, 100, 700)), "a moved window: only the strip it uncovered (%d)", n);
    cz.n_covers = 0;
    cz.n_wall = 0;
    n = omk_cz_uncovered(&cz, old, 2, out, OMK_CZ_MAX_PIECES);
    CHECK(n == 0, "wallpaper not ticked: a closed window needs no color pass (%d)", n);
    cz.zones[cz.n_zones++] = R(450, 350, 200, 200); /* a color app under the closed window */
    n = omk_cz_uncovered(&cz, old, 2, out, OMK_CZ_MAX_PIECES);
    CHECK(n == 1 && same(out[0], R(500, 400, 150, 150)), "a color app the closed window uncovered gets its pass");
}

int main(void) {
    test_terminal_over_wallpaper();
    test_bar_unticked();
    test_color_app();
    test_pieces_disjoint();
    test_many_windows();
    test_uncovered();
    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
