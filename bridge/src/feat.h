/* omarkable-panel: developer switches for stock-like screen behavior, free of the engine and Wayland
 * (host-testable).
 * SPDX-License-Identifier: MIT
 *
 * Each switch is off by default, so the bridge behaves exactly as before until one is turned on; the
 * session sends them from session.conf's OMK_FEAT_<NAME>=0|1 keys (`omarkable-display feature on NAME`,
 * docs/guide/display-and-power.md, Developer switches) as control FIFO lines `feature NAME on|off`.
 * One switch per change, so a measurement or a breakage points at one of them:
 *
 *   draw-once        (OMK_FEAT_DRAW_ONCE) a one-off change (a menu, a window, a dialog, a page turn by a
 *                    tap, a status row) is drawn once in its final gray or color mode and needs no
 *                    cleanup; the fast black-and-white path stays for interactions only: the pen
 *                    writing, a finger down (a scroll or a drag), a key just typed, or the same area
 *                    changing again within again_ms (an animation, terminal output, typing), and for
 *                    hold_ms after the last of them (reMarkable's ScreenDriver mono state with its hold
 *                    timer). A key that turns a page (Page Up/Down, the arrows, space, Home/End, with only
 *                    modifiers beside it) is no interaction when its change replaces a page (a quarter of
 *                    the screen or more): a reader's page turn by key is a one-off like one by a tap, while
 *                    a key that types, or moves a caret (a small change), keeps the fast path.
 *   flash-on-view    (OMK_FEAT_FLASH_ON_VIEW) the full refresh comes shortly after a view change the user
 *                    caused (the session's `view` line: a window opened or closed, a workspace switch,
 *                    within view_user_ms of a pen, touch or key input), once the screen has been quiet
 *                    view_quiet_ms, at most one per view_gap_ms, given up when the view does not settle
 *                    within view_max_ms; the automatic flash at an idle moment (the ghost load) is off
 *                    (reMarkable's GhostBuster: flashes at named view changes, never on a counter).
 *   color-ink-final  (OMK_FEAT_COLOR_INK_FINAL) pen ink that holds color where color may go is drawn in
 *                    color at once with the engine's color-ink pen flag and needs no color pass after
 *                    the lift (reMarkable's "pen (color)" path). The app's own redraw of that ink right
 *                    after the lift (Xournal++ 1.3 re-renders every finished stroke, see omk_feat_ink_again)
 *                    is the same ink: drawn once more as color ink, never a color pass.
 *
 * Host test: bridge/tests/test-feat.c. */
#ifndef OMK_FEAT_H
#define OMK_FEAT_H

#include <stddef.h>

#include "wl.h" /* struct omk_rect */

enum { OMK_FEAT_DRAW_ONCE, OMK_FEAT_FLASH_ON_VIEW, OMK_FEAT_COLOR_INK_FINAL, OMK_FEAT_N };

/* The FIFO names, in the enum's order: draw-once, flash-on-view, color-ink-final. */
extern const char *const omk_feat_names[OMK_FEAT_N];

#define OMK_FEAT_RECENT 8

/* How one changed rectangle goes to the panel. */
enum omk_feat_push {
    OMK_PUSH_FAST,  /* the fast black-and-white waveform now, a quality pass later (today's path) */
    OMK_PUSH_PEN,   /* the pen waveform now, a quality pass after the pen's hold (today's ink) */
    OMK_PUSH_FINAL, /* draw-once: its final gray or color pass now, nothing later */
    OMK_PUSH_INK,   /* color-ink-final: color ink in the pen waveform now, nothing later */
    OMK_PUSH_REINK  /* color-ink-final: the app redrew ink just drawn: color ink once more, nothing later */
};

/* What a key press is for draw-once (src/feat.c omk_feat_key_class). */
enum { OMK_KEY_TYPE, OMK_KEY_NAV, OMK_KEY_MOD };

/* What the bridge knows about input when a frame arrives. */
struct omk_feat_in {
    int pen;    /* the pen writes: tip down, or within its hold after a lift */
    int finger; /* a finger is down (a scroll, a drag, a swipe) */
    int key;    /* a key was typed within the key hold */
    int small;  /* the rectangle fits the pen path's size limit (pen-max) */
    int color;  /* the rectangle holds color where color may go (asked only for color-ink-final) */
    int automatic; /* the refresh policy is auto (fast and quality keep their own rules) */
    int nav;    /* every key within the key hold turns a page (OMK_KEY_NAV, modifiers aside) */
    int page;   /* the rectangle covers a quarter of the screen or more (a page replaced) */
};

struct omk_feat {
    int on[OMK_FEAT_N];
    /* draw-once */
    int again_ms; /* the same area changed again this soon: interactive (300) */
    int near_px;  /* ... or this close to it, in source pixels (the next character typed) (32) */
    int hold_ms;  /* interactive this long after the last interactive frame (300) */
    long long t_interactive;
    struct omk_rect recent[OMK_FEAT_RECENT];
    long long t_recent[OMK_FEAT_RECENT];
    int n_recent;
    /* flash-on-view */
    int view_user_ms;  /* a view change counts as the user's this long after an input (3000) */
    int view_quiet_ms; /* the flash once the screen was quiet this long after it (600) */
    int view_max_ms;   /* ... given up this long after the view change (4000) */
    int view_gap_ms;   /* at most one view flash per this long (3000) */
    int view_pending;
    long long t_view, t_frame, t_flash;
    /* color-ink-final: the engine drops color in the pen waveform (the OS 3.27 swapBuffers draws color
     * only in modes 3 to 5), so color ink stays on the pen path with its color pass after the lift (0) */
    int ink_mono;
    int ink_after_ms;        /* the app's redraw of ink this soon after it is the same ink (1000) */
    struct omk_rect ink_area; /* the color ink drawn since the last pause of ink_after_ms */
    long long t_ink;
    /* counters for the status file */
    unsigned long final_pushes, ink_pushes, views, views_ignored, views_dropped, view_flashes;
    unsigned long ink_again, nav_finals;
};

/* All switches off, the default timings, no state. */
void omk_feat_init(struct omk_feat *f);
/* The switch's index for a FIFO or session.conf name (draw-once, DRAW_ONCE, draw_once), or -1. */
int omk_feat_index(const char *name);
/* Turns a switch on or off by name. Returns 0, or -1 for an unknown name (nothing changes). Turning
 * flash-on-view off forgets a pending view flash. */
int omk_feat_set(struct omk_feat *f, const char *name, int on);
/* "draw-once=0 flash-on-view=0 color-ink-final=0" for the status file. */
void omk_feat_words(const struct omk_feat *f, char *buf, size_t n);

/* How the changed source rectangle r goes to the panel at now (us). With every switch off this is
 * today's rule exactly: the pen waveform for a small change while the pen writes, else fast. Records r
 * as a recent change either way. */
enum omk_feat_push omk_feat_plan(struct omk_feat *f, const struct omk_feat_in *in, struct omk_rect r,
                                 long long now);

/* draw-once: OMK_KEY_NAV for a key that turns or scrolls a page (KEY_PAGEUP, KEY_PAGEDOWN, the arrows,
 * KEY_SPACE, KEY_HOME, KEY_END), OMK_KEY_MOD for a modifier (Shift, Ctrl, Alt, Meta, Caps Lock), else
 * OMK_KEY_TYPE. Linux input key codes. */
int omk_feat_key_class(int code);
/* color-ink-final: does r lie inside the color ink drawn within ink_after_ms before now (grown by
 * near_px)? Then the app redrew that ink (Xournal++ 1.3 re-renders each stroke after the lift: its
 * PageView::elementChanged compares the stroke with the handler's own, which was already moved into the
 * layer, so the check never matches), and it is the same ink. Never with the switch off. */
int omk_feat_ink_again(const struct omk_feat *f, struct omk_rect r, long long now);

/* flash-on-view. A view change at now; t_input is the last pen, touch or key input (0 = none). Arms
 * the view flash and returns 1 when the switch is on and the user caused it; else 0 (counted). */
int omk_feat_view(struct omk_feat *f, long long now, long long t_input);
/* A frame changed the screen at now. */
void omk_feat_view_frame(struct omk_feat *f, long long now);
/* Is the view flash due? Never with the switch off, never while blocked (a pen or finger down) or the
 * panel held; a view that is not quiet by view_max_ms is dropped (counted, never flashed later). */
int omk_feat_view_due(struct omk_feat *f, long long now, int blocked);
/* The view flash was drawn at now. */
void omk_feat_view_done(struct omk_feat *f, long long now);
/* ms until the pending view flash is due or dropped, -1 when none. */
int omk_feat_view_next_ms(const struct omk_feat *f, long long now);
/* May the automatic ghost-load full refresh run? Not with flash-on-view on (it comes at idle moments). */
int omk_feat_idle_full_ok(const struct omk_feat *f);

#endif
