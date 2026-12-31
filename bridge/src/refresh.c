/* omarkable-panel: refresh bookkeeping (see refresh.h).
 * SPDX-License-Identifier: MIT */
#include "refresh.h"

#include <stdlib.h>
#include <string.h>

static int overlap(struct omk_rect a, struct omk_rect b) {
    /* Overlap, not mere adjacency: a finished line of text must not stay pending just because
     * the line below it (touching it) is still being typed. */
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}

static struct omk_rect box(struct omk_rect a, struct omk_rect b) {
    int x0 = a.x < b.x ? a.x : b.x, y0 = a.y < b.y ? a.y : b.y;
    int x1 = a.x + a.w > b.x + b.w ? a.x + a.w : b.x + b.w;
    int y1 = a.y + a.h > b.y + b.h ? a.y + a.h : b.y + b.h;
    return (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
}

int omk_rf_resize(struct omk_rf *rf, int w, int h) {
    int tw = (w + OMK_RF_TILE - 1) / OMK_RF_TILE, th = (h + OMK_RF_TILE - 1) / OMK_RF_TILE;
    unsigned short *t = calloc((size_t)(tw > 0 ? tw : 1) * (size_t)(th > 0 ? th : 1), sizeof *t);
    if (!t) return -1;
    free(rf->tiles);
    rf->tiles = t;
    rf->tw = tw;
    rf->th = th;
    rf->w = w;
    rf->h = h;
    omk_rf_reset(rf);
    return 0;
}

void omk_rf_reset(struct omk_rf *rf) {
    rf->n_pending = 0;
    rf->load = 0;
    if (rf->tiles) memset(rf->tiles, 0, (size_t)rf->tw * (size_t)rf->th * sizeof *rf->tiles);
}

void omk_rf_drop_pending(struct omk_rf *rf) { rf->n_pending = 0; }

void omk_rf_cover(struct omk_rf *rf, struct omk_rect r) {
    for (int i = 0; i < rf->n_pending; i++) {
        struct omk_rect p = rf->pending[i];
        if (p.x < r.x || p.y < r.y || p.x + p.w > r.x + r.w || p.y + p.h > r.y + r.h) continue;
        rf->n_pending--;
        rf->pending[i] = rf->pending[rf->n_pending];
        rf->t_last[i] = rf->t_last[rf->n_pending];
        rf->t_first[i] = rf->t_first[rf->n_pending];
        i--;
    }
}

/* The tiles a rectangle touches, clipped to the map. */
static int tile_span(const struct omk_rf *rf, struct omk_rect r, int *tx0, int *ty0, int *tx1, int *ty1) {
    if (!rf->tiles || r.w <= 0 || r.h <= 0) return 0;
    int x0 = r.x < 0 ? 0 : r.x, y0 = r.y < 0 ? 0 : r.y;
    int x1 = r.x + r.w > rf->w ? rf->w : r.x + r.w, y1 = r.y + r.h > rf->h ? rf->h : r.y + r.h;
    if (x1 <= x0 || y1 <= y0) return 0;
    *tx0 = x0 / OMK_RF_TILE;
    *ty0 = y0 / OMK_RF_TILE;
    *tx1 = (x1 - 1) / OMK_RF_TILE;
    *ty1 = (y1 - 1) / OMK_RF_TILE;
    return 1;
}

/* Size weight of one partial update: 1 from a twentieth of the screen up, less below. */
static double weight(const struct omk_rf *rf, struct omk_rect r) {
    double a = (double)r.w * r.h, ref = (double)rf->w * rf->h / 20.0;
    if (ref <= 0) return 1;
    return a >= ref ? 1.0 : a / ref;
}

void omk_rf_changed(struct omk_rf *rf, struct omk_rect r, long long now) {
    if (r.w <= 0 || r.h <= 0) return;
    rf->load += weight(rf, r);
    int tx0, ty0, tx1, ty1;
    if (tile_span(rf, r, &tx0, &ty0, &tx1, &ty1))
        for (int ty = ty0; ty <= ty1; ty++)
            for (int tx = tx0; tx <= tx1; tx++) {
                unsigned short *c = &rf->tiles[(size_t)ty * (size_t)rf->tw + (size_t)tx];
                if (*c < 65535) (*c)++;
            }
    omk_rf_touch(rf, r, now);
}

void omk_rf_touch(struct omk_rf *rf, struct omk_rect r, long long now) {
    if (r.w <= 0 || r.h <= 0) return;
    long long first = now;
    for (int i = 0; i < rf->n_pending; i++) {
        if (overlap(rf->pending[i], r)) {
            r = box(rf->pending[i], r);
            if (rf->t_first[i] < first) first = rf->t_first[i];
            rf->n_pending--;
            rf->pending[i] = rf->pending[rf->n_pending];
            rf->t_last[i] = rf->t_last[rf->n_pending];
            rf->t_first[i] = rf->t_first[rf->n_pending];
            i = -1; /* merged: rescan */
        }
    }
    if (rf->n_pending == OMK_RF_MAX_PENDING) {
        for (int i = 0; i < rf->n_pending; i++) {
            r = box(r, rf->pending[i]);
            if (rf->t_first[i] < first) first = rf->t_first[i];
        }
        rf->n_pending = 0;
    }
    rf->pending[rf->n_pending] = r;
    rf->t_last[rf->n_pending] = now;
    rf->t_first[rf->n_pending] = first;
    rf->n_pending++;
}

/* Does region r need its quality pass? Large changes always do (a new window or a scroll drawn
 * dithered); small ones once a tile under them has collected clean_after fast updates. */
static int needs_clean(const struct omk_rf *rf, struct omk_rect r) {
    if ((long long)r.w * r.h * 32 >= (long long)rf->w * rf->h) return 1;
    int tx0, ty0, tx1, ty1, n = rf->clean_after > 0 ? rf->clean_after : 1;
    if (!tile_span(rf, r, &tx0, &ty0, &tx1, &ty1)) return 1;
    for (int ty = ty0; ty <= ty1; ty++)
        for (int tx = tx0; tx <= tx1; tx++)
            if (rf->tiles[(size_t)ty * (size_t)rf->tw + (size_t)tx] >= n) return 1;
    return 0;
}

int omk_rf_take_due(struct omk_rf *rf, long long now, int blocked, int all, struct omk_rect *out, int *clean,
                    int max) {
    int n = 0;
    long long idle = (long long)rf->idle_ms * 1000, age = (long long)rf->max_age_ms * 1000;
    for (int i = 0; i < rf->n_pending && n < max;) {
        int due = all || (!blocked && (now - rf->t_last[i] >= idle || now - rf->t_first[i] >= age));
        if (!due) {
            i++;
            continue;
        }
        out[n] = rf->pending[i];
        clean[n] = all || needs_clean(rf, rf->pending[i]);
        n++;
        rf->n_pending--;
        rf->pending[i] = rf->pending[rf->n_pending];
        rf->t_last[i] = rf->t_last[rf->n_pending];
        rf->t_first[i] = rf->t_first[rf->n_pending];
    }
    return n;
}

void omk_rf_cleaned(struct omk_rf *rf, struct omk_rect r) {
    if (r.w <= 0 || r.h <= 0) return;
    rf->load += weight(rf, r);
    int tx0, ty0, tx1, ty1;
    if (tile_span(rf, r, &tx0, &ty0, &tx1, &ty1))
        for (int ty = ty0; ty <= ty1; ty++)
            for (int tx = tx0; tx <= tx1; tx++) rf->tiles[(size_t)ty * (size_t)rf->tw + (size_t)tx] = 0;
}

int omk_rf_next_ms(const struct omk_rf *rf, long long now) {
    if (!rf->n_pending) return -1;
    long long idle = (long long)rf->idle_ms * 1000, best = idle;
    for (int i = 0; i < rf->n_pending; i++) {
        long long left = idle - (now - rf->t_last[i]);
        long long age_left = (long long)rf->max_age_ms * 1000 - (now - rf->t_first[i]);
        if (age_left < left) left = age_left;
        if (left < best) best = left;
    }
    return best <= 0 ? 0 : (int)(best / 1000) + 1;
}

int omk_rf_full_due(const struct omk_rf *rf, long long now, long long last_change, int blocked) {
    return rf->full_after > 0 && rf->load >= rf->full_after && !rf->n_pending && !blocked &&
           now - last_change >= 2LL * rf->idle_ms * 1000;
}

int omk_rf_load(const struct omk_rf *rf) {
    int n = (int)rf->load;
    return (double)n < rf->load ? n + 1 : n;
}

void omk_rf_hold(struct omk_rf *rf) { rf->hold_dirty = 0; }

void omk_rf_hold_changed(struct omk_rf *rf) { rf->hold_dirty = 1; }

int omk_rf_release(struct omk_rf *rf) {
    int full = rf->hold_dirty;
    rf->hold_dirty = 0;
    return full;
}
