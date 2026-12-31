/* Host test of the bridge's settle window (bridge/src/settle.c): scripted compositor frames on a fake
 * clock, sent to a fake engine the way main.c does (take_frame routes each frame, the loop flushes
 * what is due), counting the panel updates per change.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "settle.h"

#include <stdio.h>
#include <string.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

/* The fake engine: every swap with its time and rectangle. */
struct swap { long long t; struct omk_rect r; };
static struct swap swaps[256];
static int n_swaps;

struct sim {
    struct omk_settle s;
    long long now;     /* us */
    struct omk_settle_in in;
};

static void sim_init(struct sim *m) {
    memset(m, 0, sizeof *m);
    omk_settle_init(&m->s);
    m->now = 5000000;
    m->in.auto_policy = 1;
    n_swaps = 0;
}

static void engine_swap(struct sim *m, struct omk_rect r) {
    if (n_swaps < 256) swaps[n_swaps++] = (struct swap){m->now, r};
}

static void flush(struct sim *m) {
    struct omk_rect out[8];
    int n = omk_settle_take(&m->s, out, 8);
    for (int i = 0; i < n; i++) engine_swap(m, out[i]);
}

/* A compositor frame, as take_frame handles it. */
static void frame(struct sim *m, int x, int y, int w, int h) {
    struct omk_rect r = {x, y, w, h};
    if (omk_settle_route(&m->s, m->now, &m->in) == OMK_SETTLE_HOLD) {
        omk_settle_add(&m->s, &r, 1, m->now);
        return;
    }
    if (m->s.n) flush(m); /* what was held goes first */
    engine_swap(m, r);
}

/* Time passes in 1 ms steps with the main loop's flush at each wake-up. */
static void run(struct sim *m, int ms) {
    for (int i = 0; i < ms; i++) {
        m->now += 1000;
        if (omk_settle_due(&m->s, m->now)) flush(m);
    }
}

/* The grid opening: the layer surface maps, its content, then the idle reflow, 30 ms apart. */
static void test_one_off_change_is_one_update(void) {
    struct sim m;
    sim_init(&m);
    long long t0 = m.now;
    frame(&m, 0, 0, 2160, 1620);
    run(&m, 30);
    frame(&m, 100, 200, 1900, 1200);
    run(&m, 30);
    frame(&m, 100, 900, 1900, 300);
    run(&m, 300);
    CHECK(n_swaps == 1, "three frames of one page: %d panel updates, want 1", n_swaps);
    CHECK(n_swaps >= 1 && swaps[0].r.w == 2160 && swaps[0].r.h == 1620, "the update covers the union");
    /* 50 ms after the last frame (t0 + 60 ms): t0 + 110 ms */
    CHECK(n_swaps >= 1 && swaps[0].t - t0 == 110000, "drawn %lld us after the first frame, want 110000",
          n_swaps ? swaps[0].t - t0 : -1);
}

static void test_quiet_window_is_50ms(void) {
    struct sim m;
    sim_init(&m);
    long long t0 = m.now;
    frame(&m, 10, 10, 300, 300);
    run(&m, 49);
    CHECK(n_swaps == 0, "nothing drawn before 50 ms of quiet (%d)", n_swaps);
    CHECK(omk_settle_next_ms(&m.s, m.now) == 1, "next wake-up in 1 ms, got %d", omk_settle_next_ms(&m.s, m.now));
    run(&m, 1);
    CHECK(n_swaps == 1 && swaps[0].t - t0 == 50000, "drawn at 50 ms (%d swaps)", n_swaps);
    CHECK(omk_settle_next_ms(&m.s, m.now) == -1, "nothing held after the flush");
}

/* Frames every 20 ms (an animation, a log scrolling by): one update per 200 ms cap, never starved. */
static void test_cap_200ms(void) {
    struct sim m;
    sim_init(&m);
    long long t0 = m.now;
    for (int i = 0; i < 50; i++) {
        frame(&m, 0, 100 + i, 800, 20);
        run(&m, 20);
    }
    CHECK(n_swaps >= 4 && n_swaps <= 6, "1 s of frames every 20 ms: %d updates, want about 5", n_swaps);
    CHECK(n_swaps >= 1 && swaps[0].t - t0 == 200000, "first update at the cap (200 ms), got %lld",
          n_swaps ? swaps[0].t - t0 : -1);
}

static void test_ink_is_immediate(void) {
    struct sim m;
    sim_init(&m);
    m.in.pen_contact = 1;
    frame(&m, 500, 500, 8, 8);
    CHECK(n_swaps == 1, "ink while the pen touches goes at once (%d)", n_swaps);
    m.in.pen_contact = 0;
    m.in.pen_recent = 1;
    m.in.small = 1;
    frame(&m, 504, 504, 8, 8);
    CHECK(n_swaps == 2, "the stroke's last ink after the lift goes at once (%d)", n_swaps);
    m.in.small = 0;
    frame(&m, 0, 0, 2160, 1620);
    CHECK(n_swaps == 2, "a page the pen tap opened waits for the window (%d)", n_swaps);
    run(&m, 60);
    CHECK(n_swaps == 3, "and is drawn once (%d)", n_swaps);
}

static void test_typing_and_drags_are_immediate(void) {
    struct sim m;
    sim_init(&m);
    m.in.key_recent = 1;
    for (int i = 0; i < 5; i++) {
        frame(&m, 100 + 12 * i, 300, 12, 20);
        run(&m, 120);
    }
    CHECK(n_swaps == 5, "5 keys typed: 5 immediate updates, got %d", n_swaps);
    CHECK(swaps[0].t == 5000000, "a key's echo is not delayed");
    m.in.key_recent = 0;
    m.in.touch_drag = 1;
    frame(&m, 0, 200, 2160, 1200);
    CHECK(n_swaps == 6, "a scroll frame under a finger drag goes at once (%d)", n_swaps);
    m.in.touch_drag = 0;
    frame(&m, 0, 200, 2160, 1200);
    CHECK(n_swaps == 6, "a finger tap (no drag) settles (%d)", n_swaps);
    run(&m, 50);
    CHECK(n_swaps == 7, "drawn after the window (%d)", n_swaps);
}

static void test_immediate_frame_flushes_held_first(void) {
    struct sim m;
    sim_init(&m);
    frame(&m, 0, 0, 1000, 800);
    run(&m, 10);
    m.in.pen_contact = 1;
    frame(&m, 1500, 1200, 6, 6);
    CHECK(n_swaps == 2, "held change and ink: 2 updates, got %d", n_swaps);
    CHECK(n_swaps == 2 && swaps[0].r.w == 1000 && swaps[1].r.w == 6, "the held change first, then the ink");
}

static void test_policy_and_off_switch(void) {
    struct sim m;
    sim_init(&m);
    m.in.auto_policy = 0;
    frame(&m, 0, 0, 100, 100);
    CHECK(n_swaps == 1, "fast and quality policies draw at once (%d)", n_swaps);
    m.in.auto_policy = 1;
    m.s.quiet_ms = 0;
    frame(&m, 0, 0, 100, 100);
    CHECK(n_swaps == 2, "settle-ms 0 turns the window off (%d)", n_swaps);
}

/* `batch 600` from the grid: the page's frames over 400 ms (two delayed rebuilds) are one update. */
static void test_batch_merges_a_slow_build(void) {
    struct sim m;
    sim_init(&m);
    long long t0 = m.now;
    omk_settle_batch(&m.s, 600, m.now);
    CHECK(omk_settle_batching(&m.s, m.now), "batching after `batch 600`");
    frame(&m, 0, 0, 2160, 1620);
    run(&m, 150);
    frame(&m, 200, 300, 1700, 900);
    run(&m, 250);
    frame(&m, 200, 300, 1700, 1000);
    run(&m, 30);
    CHECK(n_swaps == 0, "nothing drawn while the batch runs (%d)", n_swaps);
    omk_settle_batch(&m.s, 0, m.now); /* `batch end` */
    CHECK(!omk_settle_batching(&m.s, m.now), "`batch end` ends it");
    run(&m, 10);
    frame(&m, 200, 1250, 1700, 60); /* the last frame lands after the app's `batch end` */
    run(&m, 100);
    CHECK(n_swaps == 1, "a slow page build is one panel update, got %d", n_swaps);
    CHECK(n_swaps == 1 && swaps[0].t - t0 == 490000, "drawn 50 ms after the last frame (%lld)",
          n_swaps ? swaps[0].t - t0 : -1);
}

static void test_batch_ends_by_itself_and_is_capped(void) {
    struct sim m;
    sim_init(&m);
    long long t0 = m.now;
    omk_settle_batch(&m.s, 300, m.now);
    frame(&m, 0, 0, 500, 500);
    run(&m, 299);
    CHECK(n_swaps == 0, "held for the batch's 300 ms (%d)", n_swaps);
    run(&m, 1);
    CHECK(n_swaps == 1 && swaps[0].t - t0 == 300000, "drawn when the batch runs out (%d)", n_swaps);
    /* An app that keeps extending its batch never holds the panel past batch_max_ms (2 s). */
    sim_init(&m);
    t0 = m.now;
    for (int i = 0; i < 40; i++) {
        omk_settle_batch(&m.s, 500, m.now);
        frame(&m, 0, i, 400, 10);
        run(&m, 100);
    }
    CHECK(n_swaps >= 1 && swaps[0].t - t0 <= 2000000, "first update by 2 s, got %lld",
          n_swaps ? swaps[0].t - t0 : -1);
    CHECK(m.s.batches >= 2, "a new batch starts after the capped one (%lu)", m.s.batches);
}

static void test_ink_goes_through_a_batch(void) {
    struct sim m;
    sim_init(&m);
    omk_settle_batch(&m.s, 1000, m.now);
    frame(&m, 0, 0, 900, 900);
    m.in.pen_contact = 1;
    frame(&m, 1500, 1500, 5, 5);
    CHECK(n_swaps == 2, "the pen's ink is never held by a batch (%d)", n_swaps);
    m.in.pen_contact = 0;
    m.in.key_recent = 1;
    frame(&m, 0, 0, 900, 900);
    CHECK(n_swaps == 2, "inside a batch our app's page waits even after a key (%d)", n_swaps);
}

static void test_many_rectangles_stay_bounded(void) {
    struct sim m;
    sim_init(&m);
    for (int i = 0; i < 40; i++) frame(&m, (i % 10) * 200, (i / 10) * 300, 50, 50);
    CHECK(m.s.n <= OMK_SETTLE_MAX, "held rectangles bounded (%d)", m.s.n);
    run(&m, 60);
    CHECK(n_swaps >= 1 && n_swaps <= 8, "40 scattered rectangles: %d swaps", n_swaps);
    CHECK(m.s.updates == 1, "one panel update counted (%lu)", m.s.updates);
    CHECK(m.s.frames == 40, "40 frames counted (%lu)", m.s.frames);
}

int main(void) {
    test_one_off_change_is_one_update();
    test_quiet_window_is_50ms();
    test_cap_200ms();
    test_ink_is_immediate();
    test_typing_and_drags_are_immediate();
    test_immediate_frame_flushes_held_first();
    test_policy_and_off_switch();
    test_batch_merges_a_slow_build();
    test_batch_ends_by_itself_and_is_capped();
    test_ink_goes_through_a_batch();
    test_many_rectangles_stay_bounded();
    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
