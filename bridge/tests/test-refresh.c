/* Host test of the bridge's refresh bookkeeping (bridge/src/refresh.c): scripted screen changes on a
 * simulated clock, counting quality passes and full refreshes the way main.c would draw them.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "refresh.h"

#include <stdio.h>
#include <string.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

enum { W = 2160, H = 1620 };
struct level { const char *name; int idle, age, full; };
static const struct level calm = {"calm", 3000, 20000, 800}, balanced = {"balanced", 1500, 8000, 400},
                          crisp = {"crisp", 700, 3000, 200};

struct sim {
    struct omk_rf rf;
    long long now, last_change;
    int blocked;
    int cleans, fulls, fast;
};

static void sim_init(struct sim *s, struct level l) {
    memset(s, 0, sizeof *s);
    s->rf.idle_ms = l.idle;
    s->rf.max_age_ms = l.age;
    s->rf.full_after = l.full;
    s->rf.clean_after = 3;
    omk_rf_resize(&s->rf, W, H);
    s->now = 1000000;
}

/* One fast update, as main.c's take_frame draws it. */
static void change(struct sim *s, int x, int y, int w, int h) {
    omk_rf_changed(&s->rf, (struct omk_rect){x, y, w, h}, s->now);
    s->last_change = s->now;
    s->fast++;
}

/* Lets simulated time pass in 50 ms steps, running main.c's idle work each step. */
static void run(struct sim *s, long long ms) {
    for (long long end = s->now + ms * 1000; s->now < end; s->now += 50000) {
        struct omk_rect r[OMK_RF_MAX_PENDING];
        int clean[OMK_RF_MAX_PENDING];
        int n = omk_rf_take_due(&s->rf, s->now, s->blocked, 0, r, clean, OMK_RF_MAX_PENDING);
        for (int i = 0; i < n; i++)
            if (clean[i]) {
                omk_rf_cleaned(&s->rf, r[i]);
                s->cleans++;
            }
        if (omk_rf_full_due(&s->rf, s->now, s->last_change, s->blocked)) {
            omk_rf_reset(&s->rf);
            s->fulls++;
        }
    }
}

/* The bar of an idle desktop: a clock digit every minute, the battery every 5 minutes, the
 * weather once in 10 minutes. */
static void idle_desktop(struct sim *s, int minutes) {
    for (int m = 0; m < minutes; m++) {
        change(s, 1110, 36, 12, 20);
        if (m % 5 == 4) change(s, 1900, 30, 60, 24);
        if (m % 10 == 7) change(s, 1180, 28, 40, 40);
        run(s, 60000);
    }
}

static void test_idle_desktop_10_minutes(void) {
    struct sim s;
    sim_init(&s, balanced);
    idle_desktop(&s, 10);
    CHECK(s.fulls == 0, "idle 10 min: %d full refreshes, want 0", s.fulls);
    CHECK(s.cleans <= 4, "idle 10 min: %d quality passes for %d small bar changes, want at most 4", s.cleans, s.fast);
    CHECK(s.cleans >= 1, "idle 10 min: the clock spot is never cleaned (%d)", s.cleans);
}

static void test_idle_desktop_8_hours_never_flashes(void) {
    struct sim s;
    sim_init(&s, crisp);
    idle_desktop(&s, 480);
    CHECK(s.fulls == 0, "idle 8 h at crisp: %d full refreshes from bar ticks, want 0", s.fulls);
}

static void test_typed_line_gets_cleaned(void) {
    struct sim s;
    sim_init(&s, balanced);
    for (int k = 0; k < 30; k++) {
        change(&s, 40 + 20 * k, 600, 20, 40);
        run(&s, 200);
    }
    int during = s.cleans;
    run(&s, 3000);
    CHECK(s.cleans > during, "a typed line is never cleaned after the pause (%d)", s.cleans);
}

static void test_single_key_after_pause_stays_fast(void) {
    struct sim s;
    sim_init(&s, balanced);
    change(&s, 40, 600, 20, 40);
    run(&s, 5000);
    CHECK(s.cleans == 0, "one small change got %d quality passes, want 0", s.cleans);
}

static void test_large_change_gets_cleaned(void) {
    struct sim s;
    sim_init(&s, balanced);
    change(&s, 200, 200, 1000, 800);
    run(&s, 3000);
    CHECK(s.cleans == 1, "a new window: %d quality passes, want 1", s.cleans);
}

static void test_nothing_while_pen_or_finger_down(void) {
    struct sim s;
    sim_init(&s, balanced);
    for (int i = 0; i < 500; i++) change(&s, 0, 100, W, 400); /* enough load for a full refresh */
    s.blocked = 1;
    run(&s, 10000);
    CHECK(s.cleans == 0 && s.fulls == 0, "while blocked: %d cleans, %d fulls, want 0 and 0", s.cleans, s.fulls);
    CHECK(!omk_rf_full_due(&s.rf, s.now + 60000000, s.last_change, 1), "full refresh due while a finger is down");
    s.blocked = 0;
    run(&s, 10000);
    CHECK(s.cleans == 1 && s.fulls == 1, "after the lift: %d cleans, %d fulls, want 1 and 1", s.cleans, s.fulls);
}

/* The refresh levels still order the automatic full refresh: crisp before balanced before calm. */
static int switches_until_full(struct level l) {
    struct sim s;
    sim_init(&s, l);
    for (int i = 1; i <= 2000; i++) {
        change(&s, 0, 0, W, H / 2);
        run(&s, 2 * l.idle + 200);
        if (s.fulls) return i;
    }
    return 0;
}

static void test_levels_stay_meaningful(void) {
    int c = switches_until_full(calm), b = switches_until_full(balanced), k = switches_until_full(crisp);
    CHECK(k > 0 && b > k && c > b, "window switches until a full refresh: crisp %d, balanced %d, calm %d", k, b, c);
    CHECK(b <= 400, "balanced waits %d large changes for its full refresh, want at most 400", b);
}

/* A refused sleep (hold, then release with the same screen) costs no full refresh; a rotation or any
 * change while held still gets one. */
static void test_release_without_change_no_flash(void) {
    struct sim s;
    sim_init(&s, balanced);
    omk_rf_hold(&s.rf);
    CHECK(omk_rf_release(&s.rf) == 0, "a release with nothing changed asks for a full refresh");
    omk_rf_hold(&s.rf);
    omk_rf_hold_changed(&s.rf);
    CHECK(omk_rf_release(&s.rf) == 1, "a release after a change while held gives no full refresh");
    omk_rf_hold(&s.rf);
    CHECK(omk_rf_release(&s.rf) == 0, "the change of an earlier hold leaks into the next one");
}

/* A window closed and uncovered the color wallpaper: the bridge marks that area for one quality pass
 * (omk_rf_touch) without counting it as a change: no ghost load, no tile count, merged with the
 * damage the compositor already sent there, so the area gets one pass, not two. */
static void test_uncovered_area_one_pass(void) {
    struct omk_rf rf;
    memset(&rf, 0, sizeof rf);
    rf.idle_ms = 1500;
    rf.max_age_ms = 8000;
    rf.full_after = 400;
    rf.clean_after = 3;
    omk_rf_resize(&rf, W, H);
    long long t = 1000000;
    struct omk_rect out[OMK_RF_MAX_PENDING];
    int clean[OMK_RF_MAX_PENDING];
    omk_rf_touch(&rf, (struct omk_rect){500, 400, 100, 700}, t);
    CHECK(omk_rf_load(&rf) == 0, "an uncovered area adds no ghost load (load %d)", omk_rf_load(&rf));
    CHECK(omk_rf_take_due(&rf, t + 1000000, 0, 0, out, clean, OMK_RF_MAX_PENDING) == 0, "not due before the idle time");
    int n = omk_rf_take_due(&rf, t + 1600000, 0, 0, out, clean, OMK_RF_MAX_PENDING);
    CHECK(n == 1 && out[0].x == 500 && out[0].w == 100 && !clean[0], "due once after the idle time, as a color-only pass");
    /* the compositor's damage of the closed window and the uncovered area merge into one region */
    omk_rf_changed(&rf, (struct omk_rect){500, 400, 1100, 700}, t);
    omk_rf_touch(&rf, (struct omk_rect){500, 400, 1100, 700}, t + 300000);
    n = omk_rf_take_due(&rf, t + 2000000, 0, 0, out, clean, OMK_RF_MAX_PENDING);
    CHECK(n == 1, "the damage and the uncovered area give one pass (%d regions)", n);
}

int main(void) {
    test_uncovered_area_one_pass();
    test_idle_desktop_10_minutes();
    test_idle_desktop_8_hours_never_flashes();
    test_typed_line_gets_cleaned();
    test_single_key_after_pause_stays_fast();
    test_large_change_gets_cleaned();
    test_nothing_while_pen_or_finger_down();
    test_levels_stay_meaningful();
    test_release_without_change_no_flash();
    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
