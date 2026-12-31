/* omarkable-panel: the settle window, free of the engine and Wayland (host-testable).
 * SPDX-License-Identifier: MIT
 *
 * An app that opens a page often draws it in several compositor frames (a window maps, then its
 * content, then a reflow), and the bridge used to send every frame to the panel as it came: two or
 * three overlapping updates per one-off change, each restarting the engine's waveform. reMarkable's
 * own UI draws such a change once (its render blockers hold the scene until it is complete). Here a
 * one-off change waits until the compositor has been quiet for quiet_ms (about 50 ms), but never
 * longer than cap_ms (about 200 ms) after its first frame, and the union of the frames goes to the
 * panel as one update.
 *
 * Interactive changes keep the immediate path (omk_settle_route): ink while the pen touches, small
 * frames during the pen's hold after a lift, a finger drag (a scroll or a swipe), a key typed in the
 * last key_hold_ms. A tap of the pen or a finger is not a drag: the page it opens settles.
 *
 * Our own apps can say that they are building a page: the control FIFO's `batch MS` holds the
 * window open for up to MS (at most batch_max_ms from the batch's start, so a stuck app never
 * freezes the panel), and `batch end` closes it; the frames that came meanwhile then settle as one
 * update. Unlike `hold`/`release`, a batch never ends in a full refresh, and the pen's ink still
 * goes through at once. Host test: bridge/tests/test-settle.c. */
#ifndef OMK_SETTLE_H
#define OMK_SETTLE_H

#include "wl.h" /* struct omk_rect */

#define OMK_SETTLE_MAX 16

struct omk_settle {
    /* settings (control FIFO: settle-ms, settle-cap-ms) */
    int quiet_ms;     /* the compositor quiet this long: the change is complete (0 = window off) */
    int cap_ms;       /* ... or this long after its first frame, even while frames keep coming */
    int batch_max_ms; /* a batch lasts at most this long from its start */
    /* state */
    struct omk_rect r[OMK_SETTLE_MAX];
    int n;
    long long t_first, t_last; /* first and last frame of what is held (us) */
    long long batch_start, batch_until;
    /* counters for the status file */
    unsigned long frames, updates, batches;
};

enum { OMK_SETTLE_NOW = 0, OMK_SETTLE_HOLD = 1 };

/* What main.c knows about the input when a frame comes. */
struct omk_settle_in {
    int auto_policy; /* the refresh policy is auto (fast and quality draw everything at once) */
    int pen_contact; /* the pen tip is down */
    int pen_recent;  /* the pen's hold after a lift (--pen-hold-ms) */
    int small;       /* every rectangle of the frame fits the pen path's size (--pen-max) */
    int touch_drag;  /* a finger is dragging, or lifted from a drag less than the touch hold ago */
    int key_recent;  /* a key was pressed less than key_hold_ms ago */
};

/* Defaults: quiet 50 ms, cap 200 ms, batches at most 2000 ms. */
void omk_settle_init(struct omk_settle *s);
/* The immediate path (OMK_SETTLE_NOW) or the window (OMK_SETTLE_HOLD) for a frame at now (us). */
int omk_settle_route(const struct omk_settle *s, long long now, const struct omk_settle_in *in);
/* Holds a frame's changed rectangles (compositor pixels), merged with what is held. */
void omk_settle_add(struct omk_settle *s, const struct omk_rect *r, int n, long long now);
/* Is what is held due for the panel now? */
int omk_settle_due(const struct omk_settle *s, long long now);
/* ms until it is due (0 = now), -1 when nothing is held. */
int omk_settle_next_ms(const struct omk_settle *s, long long now);
/* Takes what is held into out[] (at most max; more are merged into one box) and empties the window;
 * counts one panel update for them. Returns how many. */
int omk_settle_take(struct omk_settle *s, struct omk_rect *out, int max);
/* Forgets what is held (a full refresh draws everything anyway). */
void omk_settle_drop(struct omk_settle *s);
/* `batch MS` (ms > 0: start or extend a batch) and `batch end` (ms <= 0). */
void omk_settle_batch(struct omk_settle *s, int ms, long long now);
int omk_settle_batching(const struct omk_settle *s, long long now);

#endif
