/* Host test of direct ink (bridge/src/directink.c, docs/bridge.md "Direct ink"), against a stub engine:
 * a panel framebuffer, the app's frames as the shadow image, and a swap log like
 * apps/pen/tests/stub-engine's (x, y, w, h, mode, time). The harness wires them the way main.c does: a
 * pen report goes to omk_di_pen and a returned rectangle is swapped in the Pen waveform at once; an app
 * frame is drawn from the shadow, the pending ink is put back (omk_di_overlay), then swapped; the main
 * loop runs omk_di_tick and swaps what it redrew.
 *   - switch off (the default): the framebuffer, the swaps and the loop are exactly as without it;
 *   - switch on: a provisional segment per pen report, swapped within the budget, black between the
 *     reports, clipped to the zone, never from a stroke that starts outside it or from the eraser end;
 *   - reconcile: the app's frame confirms the ink and its own line wins, a frame older than the newest
 *     ink keeps it, and once everything is resolved the panel equals the app's frame (no leftovers);
 *   - fallbacks: eraser, highlighter, a moved page (zoom, scroll) and a ruler line leave nothing behind;
 *     a stroke the app did not draw closes the gate, a normal-path stroke the app drew opens it again;
 *   - smoothing never runs ahead of the pen.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#define _GNU_SOURCE
#include "directink.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

#define W 400
#define H 300
#define MODE_PEN 0
#define BUDGET_US 2000 /* report to swap on the host; the tablet's estimate is 2 to 5 ms (PEN.md R1) */

static uint32_t fb[W * H];   /* the engine framebuffer (what the panel shows) */
static uint32_t app[W * H];  /* the shadow image: the app's frames, in panel pixels here */
static struct { int x, y, w, h, mode; long long t; } swaps[4096];
static int n_swaps;
static long long lat_max;
static long long clock_us = 1000000; /* the test's own clock (pen report times) */

static long long mono_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

/* The stub engine's swapBuffers: logs the call. */
static void stub_swap(struct omk_rect r, int mode) {
    if (n_swaps < 4096) swaps[n_swaps++] = (typeof(swaps[0])){r.x, r.y, r.w, r.h, mode, mono_us()};
}

/* main.c's ink_truth: the shadow as the pen path draws it (render's KIND_PEN: black below 192). */
static uint32_t truth(void *ctx, int x, int y) {
    (void)ctx;
    uint32_t s = app[y * W + x];
    unsigned r = (s >> 16) & 255, g = (s >> 8) & 255, b = s & 255, l = (r * 77 + g * 150 + b * 29) >> 8;
    return l >= 192 ? OMK_DI_WHITE : OMK_DI_BLACK;
}

static void render(struct omk_rect p) {
    for (int y = p.y; y < p.y + p.h; y++)
        for (int x = p.x; x < p.x + p.w; x++) fb[y * W + x] = truth(NULL, x, y);
}

static void reset(struct omk_di *di) {
    for (int i = 0; i < W * H; i++) app[i] = 0xFFFFFFFFu;
    render((struct omk_rect){0, 0, W, H});
    n_swaps = 0;
    lat_max = 0;
    omk_di_init(di);
    omk_di_set_fb(di, fb, W, W, H, truth, NULL);
}

/* main.c's pen_read at a SYN_REPORT (contact 1) or the lift (contact 0). */
static int pen(struct omk_di *di, int x, int y, int contact, int rubber) {
    struct omk_rect r;
    clock_us += 4167; /* 240 reports per second */
    long long t0 = mono_us();
    int drew = omk_di_pen(di, x, y, contact, rubber, clock_us, &r);
    if (drew) {
        stub_swap(r, MODE_PEN);
        long long lat = swaps[n_swaps - 1].t - t0;
        if (lat > lat_max) lat_max = lat;
    }
    return drew;
}

/* The app draws a line of its own width and color into its frame; main.c then draws the frame's damage
 * from the shadow, puts the pending ink back and swaps. */
static void app_line(struct omk_di *di, int x0, int y0, int x1, int y1, int width, uint32_t color) {
    int minx = W, miny = H, maxx = -1, maxy = -1;
    int steps = abs(x1 - x0) > abs(y1 - y0) ? abs(x1 - x0) : abs(y1 - y0);
    for (int i = 0; i <= steps; i++) {
        int x = steps ? x0 + (x1 - x0) * i / steps : x0, y = steps ? y0 + (y1 - y0) * i / steps : y0;
        for (int v = y - width / 2; v < y - width / 2 + width; v++)
            for (int u = x - width / 2; u < x - width / 2 + width; u++)
                if (u >= 0 && v >= 0 && u < W && v < H) {
                    app[v * W + u] = color;
                    if (u < minx) minx = u;
                    if (v < miny) miny = v;
                    if (u > maxx) maxx = u;
                    if (v > maxy) maxy = v;
                }
    }
    if (maxx < 0) return;
    struct omk_rect p = {minx, miny, maxx - minx + 1, maxy - miny + 1};
    render(p);
    omk_di_overlay(di, p);
    stub_swap(p, MODE_PEN);
}

static int tick(struct omk_di *di, long long at) {
    struct omk_rect out[32];
    int n = omk_di_tick(di, at, out, 32);
    for (int i = 0; i < n; i++) stub_swap(out[i], MODE_PEN);
    return n;
}

static int fb_is_truth(int *bad_x, int *bad_y) {
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            if (fb[y * W + x] != truth(NULL, x, y)) {
                *bad_x = x;
                *bad_y = y;
                return 0;
            }
    return 1;
}

static int black(int x, int y) { return fb[y * W + x] == OMK_DI_BLACK; }

/* A stroke of n reports from (x0, y0) to (x1, y1), with an optional sideways wobble. */
static int stroke(struct omk_di *di, int x0, int y0, int x1, int y1, int n, int wobble, int lift) {
    int drew = 0;
    for (int i = 0; i < n; i++) {
        int x = x0 + (x1 - x0) * i / (n - 1), y = y0 + (y1 - y0) * i / (n - 1) + (wobble && (i & 1) ? wobble : 0);
        drew += pen(di, x, y, 1, 0);
    }
    if (lift) drew += pen(di, x1, y1, 0, 0);
    return drew;
}

static const struct omk_rect ZONE = {50, 40, 300, 220};

/* ---- the page check (switchfix item 1): Xournal++'s layout as night1 measured it on the panel ----
 * A source image like the tablet's: the tool column, the app's background 0xdcdad5 around the page, a
 * 3 px red border (the selected page), a shadow gradient on its right, the page from x 100 to 2096 and
 * the scroll bar; a second page below a gap of background. */
#define SW 2160
#define SH 1620
#define BG 0xdcdad5u
static uint32_t src[SW * SH];

static void xournal_image(int page_x0, int page_x1) {
    for (int y = 0; y < SH; y++)
        for (int x = 0; x < SW; x++) {
            uint32_t c = BG;
            if (x < 70) c = 0xf6f5f4u; /* tool column */
            else if (x >= 2133) c = 0xcececeu; /* scroll bar */
            else if (y < 194) c = 0xf6f5f4u; /* menu bar and toolbar */
            else if (y >= 1300 && y < 1330) c = BG; /* the gap between two pages */
            else if (x >= page_x0 && x < page_x1) c = 0xffffffu; /* paper */
            else if (x >= page_x0 - 3 && x < page_x1 + 3) c = 0xff0000u; /* selected page border */
            else if (x >= page_x0 - 18 && x < page_x1 + 25) c = 0x808080u + (unsigned)((x * 7) & 0x3f); /* shadow */
            src[y * SW + x] = 0xFF000000u | c;
        }
    for (int x = 400; x < 900; x++) src[700 * SW + x] = 0xFF1E46C8u; /* some blue ink on the page */
}

static struct omk_rect page_zone; /* source zone for the callback */
static int page_cb(void *ctx, int x, int y, struct omk_rect *pg) {
    (void)ctx;
    return omk_di_page_find(src, SW, page_zone, BG, x, y, pg);
}

static void test_page(void) {
    struct omk_rect r = {0, 0, 0, 0}, zone = {70, 194, 2133 - 70, SH - 194}; /* the view, chrome off */
    xournal_image(100, 2097);
    CHECK(omk_di_page_find(src, SW, zone, BG, 300, 800, &r) && r.x == 100 && r.x + r.w == 2097 && r.y == 194 &&
              r.y + r.h == 1300,
          "page: x 100-2096 (night1's measurement), from the toolbar to the gap: %d,%d %dx%d", r.x, r.y, r.w, r.h);
    CHECK(omk_di_page_find(src, SW, zone, BG, 150, 800, &r) && r.x == 100,
          "a stroke at x 150 (inside the left 260 px that got no direct ink) is on the page");
    CHECK(omk_di_page_find(src, SW, zone, BG, 2095, 800, &r) && r.x + r.w == 2097, "the page's last column");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 2110, 800, &r), "the background right of the page is no page");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 2098, 800, &r), "the page's border is no page");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 85, 800, &r), "the shadow left of the page is no page");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 75, 800, &r), "the background left of the page is no page");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 300, 1310, &r), "the gap between two pages is no page");
    CHECK(omk_di_page_find(src, SW, zone, BG, 300, 1400, &r) && r.y == 1330 && r.y + r.h == SH,
          "the second page: from the gap to the zone's bottom (%d,%d)", r.y, r.h);
    CHECK(omk_di_page_find(src, SW, zone, BG, 600, 700, &r) && r.x == 100 && r.x + r.w == 2097,
          "a start on ink: the same page");
    CHECK(!omk_di_page_find(src, SW, zone, BG, 30, 800, &r), "outside the zone: none");
    /* zoomed in: the page wider than the view, no background in the row */
    xournal_image(20, 2150);
    CHECK(omk_di_page_find(src, SW, zone, BG, 300, 800, &r) && r.x == zone.x && r.x + r.w == zone.x + zone.w,
          "zoomed in: the page fills the view's width");
    /* zoomed out: a narrow page */
    xournal_image(800, 1400);
    CHECK(omk_di_page_find(src, SW, zone, BG, 1000, 800, &r) && r.x == 800 && r.x + r.w == 1400,
          "zoomed out: only the page (%d..%d)", r.x, r.x + r.w);
    CHECK(!omk_di_page_find(src, SW, zone, BG, 300, 800, &r), "zoomed out: the background beside it is no page");
}

/* omk_di_pen with the page check: a stroke from the background never draws, a stroke on a page stays on
 * it. Panel pixels = source pixels here (a 400 x 300 crop, no rotation). */
static void test_page_pen(struct omk_di *di) {
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            src[y * SW + x] = 0xFF000000u | ((x >= 120 && x < 300 && y >= 60 && y < 240) ? 0xffffffu : BG);
    page_zone = ZONE;
    reset(di);
    di->on = 1;
    omk_di_set_zones(di, &ZONE, 1);
    omk_di_set_page(di, page_cb, NULL);
    CHECK(stroke(di, 80, 100, 200, 100, 20, 0, 1) == 0 && n_swaps == 0, "page: a stroke from the background never draws");
    CHECK(stroke(di, 200, 150, 340, 150, 30, 0, 1) > 0 && black(250, 150) && !black(310, 150) && !black(330, 150),
          "page: a stroke from the page is clipped to it");
    omk_di_set_page(di, NULL, NULL);
    CHECK(stroke(di, 80, 200, 200, 200, 20, 0, 1) > 0, "no page check: the zone alone, as before");
}

int main(void) {
    static struct omk_di di;
    static uint32_t before[W * H];
    int bx = 0, by = 0;

    /* ---- switch off (the default): today's path untouched ---- */
    reset(&di);
    CHECK(!di.on && di.width == 2 && di.confirm_ms == 200 && di.smooth == 0 && di.tool_ok && di.gate,
          "defaults: off, width 2, 200 ms, no smoothing, pen, gate open");
    omk_di_set_zones(&di, &ZONE, 1);
    memcpy(before, fb, sizeof fb);
    CHECK(stroke(&di, 100, 100, 200, 150, 20, 0, 1) == 0, "off: no provisional ink");
    CHECK(!memcmp(before, fb, sizeof fb), "off: the framebuffer is untouched");
    CHECK(n_swaps == 0, "off: no swap (%d)", n_swaps);
    CHECK(omk_di_overlay(&di, (struct omk_rect){0, 0, W, H}) == 0, "off: an app frame is drawn as before");
    CHECK(tick(&di, clock_us + 10000000) == 0 && omk_di_next_ms(&di, clock_us) == -1, "off: nothing for the loop");
    CHECK(!omk_di_armed(&di), "off: not armed");

    /* ---- on, but nothing to draw into ---- */
    reset(&di);
    di.on = 1;
    CHECK(stroke(&di, 100, 100, 200, 150, 10, 0, 1) == 0 && n_swaps == 0, "on without a zone: nothing");
    omk_di_set_zones(&di, &ZONE, 1);
    CHECK(omk_di_armed(&di), "on with a zone: armed");
    for (int i = 0; i < 10; i++) pen(&di, 100 + i * 5, 100, 1, 1);
    pen(&di, 150, 100, 0, 1);
    CHECK(n_swaps == 0 && !black(120, 100), "the Marker's eraser end never draws");
    CHECK(stroke(&di, 10, 10, 200, 150, 20, 0, 1) == 0 && n_swaps == 0, "a stroke from outside the zone never draws");
    di.tool_ok = 0;
    CHECK(stroke(&di, 100, 100, 200, 150, 10, 0, 1) == 0 && n_swaps == 0, "ink-tool other: nothing");
    di.tool_ok = 1;

    /* ---- on: provisional segments, swapped within the budget ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    int pts[6][2] = {{100, 100}, {110, 104}, {121, 109}, {133, 113}, {146, 118}, {160, 122}};
    for (int i = 0; i < 6; i++) {
        int before_swaps = n_swaps;
        CHECK(pen(&di, pts[i][0], pts[i][1], 1, 0) == 1, "report %d drew", i);
        CHECK(n_swaps == before_swaps + 1 && swaps[n_swaps - 1].mode == MODE_PEN, "report %d: one Pen swap", i);
        struct omk_rect s = {swaps[n_swaps - 1].x, swaps[n_swaps - 1].y, swaps[n_swaps - 1].w, swaps[n_swaps - 1].h};
        CHECK(pts[i][0] >= s.x && pts[i][0] < s.x + s.w && pts[i][1] >= s.y && pts[i][1] < s.y + s.h,
              "report %d inside its swap", i);
        CHECK(s.w <= 2 + 15 && s.h <= 2 + 15, "report %d: a small rectangle (%dx%d)", i, s.w, s.h);
        if (i) {
            int mx = (pts[i][0] + pts[i - 1][0]) / 2, my = (pts[i][1] + pts[i - 1][1]) / 2;
            CHECK(black(mx, my) || black(mx, my + 1) || black(mx, my - 1), "segment %d is drawn between the reports", i);
        }
    }
    CHECK(lat_max < BUDGET_US, "report to swap within the budget: %lld us", lat_max);
    CHECK(di.n_seg == 6 && di.segments == 6, "six segments pending (%d)", di.n_seg);
    CHECK(omk_di_next_ms(&di, clock_us) > 0 && omk_di_next_ms(&di, clock_us) <= 201, "the loop wakes by the confirm time");
    CHECK(tick(&di, clock_us + 1000) == 0 && di.n_seg == 6, "nothing confirmed before the app's frame");

    /* An app frame older than the newest ink: the first half only. The newer ink stays on the panel. */
    app_line(&di, 100, 100, 121, 109, 3, 0xFF202020u);
    CHECK(black(140, 116) || black(140, 117) || black(140, 115), "the pending newer ink survives the older frame");
    /* A frame whose damage covers the newer ink (a diagonal stroke's bounding box, a toolbar button that
     * changed with it) before the app has drawn it there: main.c draws the shadow, the ink is put back. */
    struct omk_rect wide = {95, 95, 70, 35};
    render(wide);
    CHECK(omk_di_overlay(&di, wide) > 0, "the overlay puts pending ink back");
    stub_swap(wide, MODE_PEN);
    CHECK(black(140, 116) || black(140, 117) || black(140, 115), "a frame over the newer ink keeps it");
    CHECK(black(153, 120) || black(153, 119) || black(153, 121), "... up to the newest report");
    tick(&di, clock_us + 2000);
    CHECK(di.confirmed >= 2 && di.n_seg >= 2 && di.n_seg <= 4, "the drawn half confirmed (%lu), the rest pending (%d)",
          di.confirmed, di.n_seg);
    CHECK(black(140, 116) || black(140, 117) || black(140, 115), "the reconcile keeps the pending ink");
    /* The app's next frame draws the rest of the stroke, 3 px wide: everything confirmed, and the panel
     * shows the app's own line, nothing of ours beside it. */
    app_line(&di, 121, 109, 160, 122, 3, 0xFF202020u);
    pen(&di, 160, 122, 0, 0);
    tick(&di, clock_us + 3000);
    CHECK(di.n_seg == 0 && di.expired == 0, "all confirmed (pending %d, expired %lu)", di.n_seg, di.expired);
    CHECK(fb_is_truth(&bx, &by), "confirmed: the panel is the app's frame (first difference at %d,%d)", bx, by);
    CHECK(di.gate, "a confirmed stroke keeps the gate open");

    /* ---- fallback: the eraser chosen in the toolbar (the app draws nothing dark) ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 100, 150, 160, 150, 6, 0, 1);
    int ink_swaps = n_swaps;
    CHECK(ink_swaps == 6 && black(130, 150), "provisional ink while the app erases (%d swaps)", ink_swaps);
    CHECK(tick(&di, clock_us + 50000) == 0, "not before the confirm time");
    CHECK(tick(&di, clock_us + 250000) >= 1, "expired ink is redrawn from the shadow and swapped");
    CHECK(swaps[n_swaps - 1].mode == MODE_PEN, "in the Pen waveform");
    CHECK(fb_is_truth(&bx, &by), "eraser: no leftovers (first difference at %d,%d)", bx, by);
    CHECK(!di.gate && di.gate_closed == 1, "the stroke the app did not draw closed the gate");
    /* Next stroke with the gate closed: the normal path (nothing drawn by the bridge). */
    memcpy(before, fb, sizeof fb);
    int n0 = n_swaps;
    CHECK(stroke(&di, 100, 180, 200, 180, 10, 0, 1) == 0 && n_swaps == n0 && !memcmp(before, fb, sizeof fb),
          "gate closed: the next stroke takes the normal path");
    tick(&di, clock_us + 1500000);
    CHECK(!di.gate, "the app never drew it: still closed");
    /* The user went back to the pen: the app draws the next normal-path stroke, which reopens the gate. */
    stroke(&di, 100, 200, 200, 200, 10, 0, 1);
    app_line(&di, 100, 200, 200, 200, 2, 0xFF000000u);
    tick(&di, clock_us + 60000);
    CHECK(di.gate && di.gate_opened == 1, "a stroke found in the app's frame opens the gate");
    n0 = n_swaps;
    CHECK(stroke(&di, 100, 220, 150, 220, 5, 0, 0) == 5 && n_swaps == n0 + 5, "direct ink again");
    pen(&di, 150, 220, 0, 0);

    /* Review: a pen stroke right after an erased one (the eraser's trace still within its 1 s) is judged on
     * its own, not diluted by the eraser's reports. */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 100, 150, 160, 150, 6, 0, 1);
    tick(&di, clock_us + 250000);
    CHECK(!di.gate, "closed by the eraser");
    stroke(&di, 60, 60, 340, 60, 40, 0, 1);  /* the eraser again: a long stroke the app does not draw */
    stroke(&di, 100, 100, 160, 100, 8, 0, 1); /* back to the pen, within the eraser stroke's second */
    app_line(&di, 100, 100, 160, 100, 2, 0xFF000000u);
    tick(&di, clock_us + 60000);
    CHECK(di.gate, "the pen stroke alone reopens the gate");

    /* ---- fallback: a long eraser stroke stops drawing after a few expired segments ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    for (int i = 0; i < 12; i++) pen(&di, 60 + i * 3, 60, 1, 0);
    clock_us += 300000;
    tick(&di, clock_us);
    CHECK(!di.drawing && !di.gate, "expired segments with none confirmed stop the stroke at once");
    n0 = n_swaps;
    for (int i = 0; i < 10; i++) pen(&di, 100 + i * 3, 60, 1, 0);
    CHECK(n_swaps == n0, "the rest of the stroke draws nothing");
    pen(&di, 130, 60, 0, 0);
    tick(&di, clock_us + 2000000);
    CHECK(fb_is_truth(&bx, &by), "no leftovers (first difference at %d,%d)", bx, by);

    /* ---- fallback: the highlighter (light ink: white for the pen path) ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 80, 120, 200, 120, 8, 0, 0);
    app_line(&di, 80, 120, 200, 120, 12, 0xFFFFF060u); /* yellow, light */
    pen(&di, 200, 120, 0, 0);
    tick(&di, clock_us + 250000);
    CHECK(fb_is_truth(&bx, &by), "highlighter: no leftovers (first difference at %d,%d)", bx, by);
    CHECK(!di.gate, "highlighter closes the gate");

    /* ---- fallback: the page moved (zoom or scroll): the app's line is elsewhere ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 80, 100, 200, 160, 8, 0, 0);
    app_line(&di, 80, 130, 200, 190, 2, 0xFF000000u);
    pen(&di, 200, 160, 0, 0);
    tick(&di, clock_us + 250000);
    CHECK(fb_is_truth(&bx, &by), "moved page: no leftovers (first difference at %d,%d)", bx, by);

    /* ---- the ruler (or a shape tool): the app draws a straight line, the hand wobbles ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 80, 150, 240, 150, 17, 4, 0);
    app_line(&di, 80, 150, 240, 150, 2, 0xFF000000u);
    pen(&di, 240, 150, 0, 0);
    tick(&di, clock_us + 2000);
    tick(&di, clock_us + 250000);
    CHECK(di.n_seg == 0, "every segment resolved");
    CHECK(fb_is_truth(&bx, &by), "ruler: the app's straight line, no wobble left (first difference at %d,%d)", bx, by);

    /* ---- the zone clips a stroke that leaves it ---- */
    reset(&di);
    di.on = 1;
    omk_di_set_zones(&di, &ZONE, 1);
    stroke(&di, 300, 100, 380, 100, 9, 0, 0);
    int outside = 0;
    for (int x = ZONE.x + ZONE.w; x < W; x++) outside += black(x, 100) || black(x, 101);
    CHECK(black(340, 100) && outside == 0, "ink inside the zone only (%d pixels outside)", outside);
    /* ink off mid-stroke: everything pending is redrawn from the shadow at once */
    struct omk_rect out[32];
    di.on = 0;
    int nf = omk_di_flush(&di, out, 32);
    for (int i = 0; i < nf; i++) stub_swap(out[i], MODE_PEN);
    CHECK(nf >= 1 && di.n_seg == 0 && fb_is_truth(&bx, &by), "flush: no leftovers (first difference at %d,%d)", bx, by);
    CHECK(pen(&di, 360, 100, 1, 0) == 0, "off mid-stroke: no more ink");
    pen(&di, 360, 100, 0, 0);

    /* ---- smoothing: never ahead of the pen, ends at the real last report ---- */
    reset(&di);
    di.on = 1;
    di.smooth = 50;
    omk_di_set_zones(&di, &ZONE, 1);
    pen(&di, 100, 100, 1, 0);
    int ahead = 0, px = 100;
    for (int i = 1; i <= 10; i++) {
        int rx = 100 + i * 10;
        pen(&di, rx, 100, 1, 0);
        if (di.lx > rx || di.lx < px) ahead++;
        px = di.lx;
    }
    CHECK(ahead == 0, "every smoothed point lies between the last one and the report (%d not)", ahead);
    CHECK(di.lx < 200, "smoothing trails the pen (%d)", di.lx);
    pen(&di, 200, 100, 0, 0);
    CHECK(black(200, 100) || black(199, 100), "the lift finishes the line at the last report");
    int beyond = 0;
    for (int x = 202; x < 260; x++) beyond += black(x, 100) || black(x, 101);
    CHECK(beyond == 0, "nothing drawn beyond the pen (%d pixels)", beyond);

    /* ---- zone parsing (the control words) ---- */
    struct omk_rect z[4];
    CHECK(omk_di_parse_rects("none", z, 4) == 0, "none");
    CHECK(omk_di_parse_rects("1,2,3,4 5,6,7,8", z, 4) == 2 && z[1].x == 5 && z[1].h == 8, "two zones");
    CHECK(omk_di_parse_rects("1,2,3", z, 4) == -1, "a short word is refused");
    CHECK(omk_di_parse_rects("1,2,0,4", z, 4) == -1, "an empty zone is refused");
    CHECK(omk_di_parse_rects("1,2,3,4 1,2,3,4 1,2,3,4 1,2,3,4 1,2,3,4", z, 4) == -1, "too many zones are refused");
    CHECK(omk_di_parse_rects("1,2,3,4x", z, 4) == -1, "trailing garbage is refused");
    CHECK(omk_di_parse_rects("none\n", z, 4) == 0 && omk_di_parse_rects("1,2,3,4\n", z, 4) == 1,
          "a line end is white space (review)");

    test_page();
    test_page_pen(&di);

    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
