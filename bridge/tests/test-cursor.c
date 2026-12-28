/* Host test of the mouse cursor on the panel (bridge/src/cursor.c). The session daemon says
 * "cursor on" while a real mouse or touchpad is connected and "cursor off" when the last one goes
 * (docs/pen.md, "The mouse cursor"). The bridge then asks sway's screencopy for frames with the
 * cursor overlaid only while it is on (sway draws its cursor only into frames that ask for it), and
 * every change restarts the capture with one whole frame, which take_frame tightens against the
 * shadow image: the cursor's last rectangle is redrawn when it goes, so nothing stays on the panel.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "cursor.h"

#include <stdio.h>
#include <string.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

static void next(struct omk_cursor *c, int want_damage, int *overlay, int *damage) {
    *overlay = -1;
    *damage = -1;
    omk_cursor_next(c, want_damage, overlay, damage);
}

int main(void) {
    struct omk_cursor c;
    int ov, dmg;

    /* A new bridge: no cursor (the pen and touch never show one), damage as the loop asks. */
    omk_cursor_init(&c);
    CHECK(!c.on && !c.restart, "starts off, nothing to restart");
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 1, "off: overlay %d damage %d", ov, dmg);
    next(&c, 0, &ov, &dmg);
    CHECK(ov == 0 && dmg == 0, "the first capture stays whole: overlay %d damage %d", ov, dmg);

    /* The control words. */
    CHECK(omk_cursor_parse("on") == 1, "on");
    CHECK(omk_cursor_parse("off") == 0, "off");
    CHECK(omk_cursor_parse("") < 0 && omk_cursor_parse("1") < 0 && omk_cursor_parse("onn") < 0 &&
          omk_cursor_parse("ON") < 0 && omk_cursor_parse(NULL) < 0, "anything else is refused");

    /* "off" while off changes nothing: no restart, no whole frame. */
    CHECK(omk_cursor_set(&c, 0) == 0, "off again: no change");
    CHECK(!c.restart, "no restart");
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 1, "still damage frames without the cursor");

    /* A mouse came: frames carry the cursor from now on, starting with one whole frame (the pending
     * capture asked for no cursor, and a wait for damage could keep that one for a long time). */
    CHECK(omk_cursor_set(&c, 1) == 1, "on: a change");
    CHECK(c.on && c.restart, "on: restart the pending capture");
    omk_cursor_restarted(&c);
    CHECK(!c.restart, "restarted");
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 1 && dmg == 0, "the first frame after on is whole: overlay %d damage %d", ov, dmg);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 1 && dmg == 0, "whole again until that frame came (a capture retried after a failure)");
    omk_cursor_frame(&c);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 1 && dmg == 1, "then damage frames with the cursor (its moves are small rectangles)");
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 1 && dmg == 1, "and they stay so");
    CHECK(omk_cursor_set(&c, 1) == 0 && !c.restart, "a second mouse: nothing changes");
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 1 && dmg == 1, "no whole frame for a second mouse");

    /* The mouse went: no cursor from the next frame on, and that frame is whole, so the shadow image
     * compare finds the cursor's last rectangle and redraws it (nothing stays on the panel). */
    CHECK(omk_cursor_set(&c, 0) == 1, "off: a change");
    CHECK(!c.on && c.restart, "off: restart the pending capture");
    omk_cursor_restarted(&c);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 0, "the first frame after off is whole: overlay %d damage %d", ov, dmg);
    omk_cursor_frame(&c);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 1, "then damage frames without the cursor");

    /* On and off before any capture was taken: one whole frame without the cursor. */
    omk_cursor_set(&c, 1);
    omk_cursor_set(&c, 0);
    CHECK(c.restart, "a restart is still due");
    omk_cursor_restarted(&c);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 0, "whole frame, no cursor: overlay %d damage %d", ov, dmg);

    omk_cursor_frame(&c);
    next(&c, 1, &ov, &dmg);
    CHECK(ov == 0 && dmg == 1, "damage frames after it");

    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
