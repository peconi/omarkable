/* Host test of the bridge's damage tightening (bridge/src/damage.c): a compositor frame against the
 * bridge's shadow image, the way main.c's take_frame shrinks each damage rectangle before drawing it.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "damage.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

enum { W = 2160, H = 1620, BAR = 77 };
#define WHITE 0xFFFFFFFFu
#define BLACK 0xFF000000u
#define GREEN 0xFF00A040u /* the bar's color item at a color level */

static uint32_t *shadow;
static uint8_t *frame; /* XRGB rows, stride W * 4 */

static void fill(uint32_t *img, int x, int y, int w, int h, uint32_t c) {
    for (int v = y; v < y + h; v++)
        for (int u = x; u < x + w; u++) img[(size_t)v * W + u] = c;
}

/* The frame starts as a copy of the shadow (an unchanged screen). */
static void frame_from_shadow(int y_invert) {
    for (int v = 0; v < H; v++) {
        int sv = y_invert ? H - 1 - v : v;
        memcpy(frame + (size_t)sv * W * 4, shadow + (size_t)v * W, (size_t)W * 4);
    }
}

static void frame_set(int x, int y, uint32_t c, int y_invert) {
    int sv = y_invert ? H - 1 - y : y;
    memcpy(frame + (size_t)sv * W * 4 + (size_t)x * 4, &c, 4);
}

static int has_chroma(const uint8_t *f, struct omk_rect r, int y_invert) {
    for (int v = r.y; v < r.y + r.h; v++)
        for (int u = r.x; u < r.x + r.w; u++) {
            int sv = y_invert ? H - 1 - v : v;
            const uint8_t *p = f + (size_t)sv * W * 4 + (size_t)u * 4;
            int mx = p[0], mn = p[0];
            for (int k = 1; k < 3; k++) { if (p[k] > mx) mx = p[k]; if (p[k] < mn) mn = p[k]; }
            if (mx - mn > 24) return 1;
        }
    return 0;
}

/* The bar: a white strip with the clock's digits (black) at 1000..1120 and the green color item at
 * 1400..1440, the rest of the screen white. */
static void bar_screen(void) {
    fill(shadow, 0, 0, W, H, WHITE);
    fill(shadow, 1000, 20, 120, 40, BLACK);
    fill(shadow, 1400, 18, 40, 40, GREEN);
}

static void test_clock_tick(int y_invert) {
    bar_screen();
    frame_from_shadow(y_invert);
    /* the minute's last digit changes: a few pixels inside 1090..1110, rows 25..55 */
    for (int v = 25; v < 56; v++)
        for (int u = 1090; u < 1111; u += 3) frame_set(u, v, (u + v) % 2 ? WHITE : BLACK, y_invert);
    frame_set(1090, 25, WHITE, y_invert);
    frame_set(1110, 55, WHITE, y_invert);
    struct omk_rect damage = {0, 0, W, BAR}, t;
    int n = omk_damage_tighten(shadow, W, H, frame, W * 4, y_invert, damage, &t);
    CHECK(n == 1, "clock tick (y_invert %d): %d rectangles", y_invert, n);
    CHECK(t.x == 1090 && t.y == 25 && t.w == 21 && t.h == 31,
          "clock tick (y_invert %d): drawn %d,%d %dx%d, want the changed digit 1090,25 21x31", y_invert, t.x, t.y,
          t.w, t.h);
    CHECK(!has_chroma(frame, t, y_invert),
          "clock tick (y_invert %d): the drawn rectangle holds the green item, so it needs a color pass", y_invert);
}

static void test_nothing_changed(void) {
    bar_screen();
    frame_from_shadow(0);
    struct omk_rect t = {0, 0, 0, 0};
    int n = omk_damage_tighten(shadow, W, H, frame, W * 4, 0, (struct omk_rect){0, 0, W, BAR}, &t);
    CHECK(n == 0, "unchanged bar reported as damaged: %d rectangles (%d,%d %dx%d)", n, t.x, t.y, t.w, t.h);
}

static void test_alpha_ignored(void) {
    bar_screen();
    frame_from_shadow(0);
    for (int u = 0; u < W; u++) frame[(size_t)5 * W * 4 + (size_t)u * 4 + 3] = 0x00; /* X byte differs only */
    struct omk_rect t;
    int n = omk_damage_tighten(shadow, W, H, frame, W * 4, 0, (struct omk_rect){0, 0, W, 10}, &t);
    CHECK(n == 0, "a row that differs only in the unused alpha byte counted as a change");
}

static void test_edges(void) {
    bar_screen();
    frame_from_shadow(0);
    /* changes exactly at the damage rectangle's corners */
    frame_set(300, 400, BLACK, 0);
    frame_set(699, 599, BLACK, 0);
    struct omk_rect t;
    int n = omk_damage_tighten(shadow, W, H, frame, W * 4, 0, (struct omk_rect){300, 400, 400, 200}, &t);
    CHECK(n == 1 && t.x == 300 && t.y == 400 && t.w == 400 && t.h == 200, "corners: %d,%d %dx%d", t.x, t.y, t.w,
          t.h);
    /* a change outside the damage rectangle is not looked at */
    frame_from_shadow(0);
    frame_set(2000, 1500, BLACK, 0);
    n = omk_damage_tighten(shadow, W, H, frame, W * 4, 0, (struct omk_rect){300, 400, 400, 200}, &t);
    CHECK(n == 0, "a change outside the damage rectangle was counted");
    /* a damage rectangle past the frame's edge is clipped */
    frame_set(2159, 1619, BLACK, 0);
    n = omk_damage_tighten(shadow, W, H, frame, W * 4, 0, (struct omk_rect){2100, 1600, 200, 100}, &t);
    CHECK(n == 1 && t.x == 2159 && t.y == 1619 && t.w == 1 && t.h == 1, "clipped corner: %d %d,%d %dx%d", n, t.x,
          t.y, t.w, t.h);
}

int main(void) {
    shadow = malloc((size_t)W * H * 4);
    frame = malloc((size_t)W * H * 4);
    if (!shadow || !frame) return 2;
    test_clock_tick(0);
    test_clock_tick(1);
    test_nothing_changed();
    test_alpha_ignored();
    test_edges();
    printf("%d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
