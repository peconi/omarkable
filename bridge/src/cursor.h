/* omarkable-panel: the mouse cursor on the panel (host-testable, no engine or Wayland).
 * SPDX-License-Identifier: MIT
 *
 * sway draws its cursor only into screencopy frames that ask for it (overlay_cursor 1), so a bridge
 * that never asks never shows it. The cursor belongs on the panel only while a real mouse or touchpad
 * is connected, never for the pen or touch (docs/pen.md, "The mouse cursor"): the session daemon
 * watches sway's input events and says "cursor on" or "cursor off" on the control FIFO. A change
 * restarts the pending capture (a capture waiting for damage could keep the old setting for a long
 * time) with one whole frame, which take_frame tightens against the shadow image: when the cursor
 * goes, its last rectangle is the only difference and is redrawn, so nothing stays on the panel.
 * Its moves while on are damage frames of two small rectangles (where it was, where it is), drawn
 * in the fast waveform like any change. */
#ifndef OMK_CURSOR_H
#define OMK_CURSOR_H

struct omk_cursor {
    int on;      /* frames carry the cursor */
    int restart; /* the pending capture asked with the old setting: start a new one */
    int whole;   /* the next frame is a whole one (no wait for damage) */
};

void omk_cursor_init(struct omk_cursor *c);
/* "on" -> 1, "off" -> 0, anything else (NULL included) -> -1. */
int omk_cursor_parse(const char *word);
/* The daemon's word. Returns 1 when the state changed (then restart and whole are set), else 0. */
int omk_cursor_set(struct omk_cursor *c, int on);
/* The pending capture was dropped and a new one is about to be asked. */
void omk_cursor_restarted(struct omk_cursor *c);
/* What the next capture asks: *overlay the cursor, *with_damage = want_damage unless a whole frame
 * is owed. */
void omk_cursor_next(const struct omk_cursor *c, int want_damage, int *overlay, int *with_damage);
/* A frame arrived: a whole frame that was owed has come. */
void omk_cursor_frame(struct omk_cursor *c);
#endif
