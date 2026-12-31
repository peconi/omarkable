/* omarkable-panel: refresh bookkeeping, free of the engine and Wayland (host-testable).
 * SPDX-License-Identifier: MIT
 *
 * Every screen change is drawn at once with the fast waveform by main.c and handed here as a
 * pending region. This module decides when a region gets its quality (gray or color) pass and when
 * the whole panel gets a full refresh, from three things it keeps:
 *   - pending regions: merged changed rectangles with the time of their first and last change;
 *   - a ghost map: per 64x64 tile of the compositor image, the fast updates drawn there since its
 *     last quality pass. A region that is due gets its quality pass only when that map shows real
 *     accumulation (clean_after updates in one of its tiles) or when the change was large; a single
 *     small change (the bar's clock once a minute, a battery figure) stays a fast update, and its
 *     count waits in the map until the same spot has changed clean_after times;
 *   - a ghost load: partial updates since the last full refresh, each weighted by its size (one
 *     update of a twentieth of the screen or more counts 1, smaller ones proportionally less), so
 *     small periodic changes never add up to a full-screen flash. */
#ifndef OMK_REFRESH_H
#define OMK_REFRESH_H

#include "wl.h" /* struct omk_rect */

#define OMK_RF_MAX_PENDING 16
#define OMK_RF_TILE 64

struct omk_rf {
    /* settings (the session's refresh level, control FIFO) */
    int idle_ms;     /* quality pass of a region this long after its last change */
    int max_age_ms;  /* ... or this long after its first change, even while it keeps changing */
    int full_after;  /* full refresh once the ghost load reaches this (0 = never) */
    int clean_after; /* fast updates in one tile before a small region gets its quality pass */
    /* state */
    int w, h;        /* compositor image size */
    struct omk_rect pending[OMK_RF_MAX_PENDING];
    long long t_last[OMK_RF_MAX_PENDING], t_first[OMK_RF_MAX_PENDING];
    int n_pending;
    unsigned short *tiles;
    int tw, th;
    double load;
    int hold_dirty;  /* the image changed while the panel was held */
};

/* Sets the image size (allocates the ghost map, clears everything). Returns 0, -1 without memory. */
int omk_rf_resize(struct omk_rf *rf, int w, int h);
/* A full refresh was drawn: nothing pending, no load, a clean ghost map. */
void omk_rf_reset(struct omk_rf *rf);
/* Forgets the pending regions only (the fast policy). */
void omk_rf_drop_pending(struct omk_rf *rf);
/* Forgets the pending regions that lie wholly inside r: r was just drawn in its final mode
 * (src/feat.h, draw-once), so their cleanup would only redraw it. */
void omk_rf_cover(struct omk_rf *rf, struct omk_rect r);
/* A fast (or pen) update of r was drawn at now (us). */
void omk_rf_changed(struct omk_rf *rf, struct omk_rect r, long long now);
/* Marks r for a quality pass without counting it as a change (no ghost load, no tile count): an area
 * a closed or moved window uncovered, which needs its color back. Merges like a change. */
void omk_rf_touch(struct omk_rf *rf, struct omk_rect r, long long now);
/* Takes the pending regions that are due (all of them with all = 1; none while blocked, i.e. a pen
 * or finger is down) into out[] (at most max) and returns how many. clean[i] says whether region i
 * needs its quality pass for ghosting or size (always with all = 1); main.c adds the color need. */
int omk_rf_take_due(struct omk_rf *rf, long long now, int blocked, int all, struct omk_rect *out, int *clean,
                    int max);
/* A quality pass of r was drawn: its tiles start again from zero; it adds to the load. */
void omk_rf_cleaned(struct omk_rf *rf, struct omk_rect r);
/* ms until the next pending region is due (capped at the idle time), -1 when none. */
int omk_rf_next_ms(const struct omk_rf *rf, long long now);
/* Is a full refresh due? Needs the load at full_after, nothing pending, nothing blocking, and the
 * screen quiet for two idle periods since last_change. */
int omk_rf_full_due(const struct omk_rf *rf, long long now, long long last_change, int blocked);
/* Panel hold (rotation, sleep): nothing is drawn while held. omk_rf_hold starts one,
 * omk_rf_hold_changed records that the image changed meanwhile, and omk_rf_release says whether
 * the release needs a full refresh: only when something changed. A sleep attempt the system refused
 * (or a wake with the same screen) then costs no flash. */
void omk_rf_hold(struct omk_rf *rf);
void omk_rf_hold_changed(struct omk_rf *rf);
int omk_rf_release(struct omk_rf *rf);
/* The ghost load as the status file's partial_since_full (rounded up). */
int omk_rf_load(const struct omk_rf *rf);

#endif
