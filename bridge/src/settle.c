/* omarkable-panel: the settle window (see settle.h).
 * SPDX-License-Identifier: MIT */
#include "settle.h"

#include <string.h>

static int overlap(struct omk_rect a, struct omk_rect b) {
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}

static struct omk_rect box(struct omk_rect a, struct omk_rect b) {
    int x0 = a.x < b.x ? a.x : b.x, y0 = a.y < b.y ? a.y : b.y;
    int x1 = a.x + a.w > b.x + b.w ? a.x + a.w : b.x + b.w;
    int y1 = a.y + a.h > b.y + b.h ? a.y + a.h : b.y + b.h;
    return (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
}

void omk_settle_init(struct omk_settle *s) {
    memset(s, 0, sizeof *s);
    s->quiet_ms = 50;
    s->cap_ms = 200;
    s->batch_max_ms = 2000;
}

int omk_settle_batching(const struct omk_settle *s, long long now) { return s->batch_until > now; }

int omk_settle_route(const struct omk_settle *s, long long now, const struct omk_settle_in *in) {
    if (!in->auto_policy || s->quiet_ms <= 0) return OMK_SETTLE_NOW;
    if (in->pen_contact) return OMK_SETTLE_NOW;               /* ink, even inside a batch */
    if (in->pen_recent && in->small) return OMK_SETTLE_NOW;   /* the last ink of a stroke */
    if (omk_settle_batching(s, now)) return OMK_SETTLE_HOLD;  /* our app builds a page */
    if (in->touch_drag || in->key_recent) return OMK_SETTLE_NOW; /* scrolling, typing */
    return OMK_SETTLE_HOLD;
}

void omk_settle_add(struct omk_settle *s, const struct omk_rect *r, int n, long long now) {
    int added = 0, empty = !s->n;
    for (int k = 0; k < n; k++) {
        struct omk_rect a = r[k];
        if (a.w <= 0 || a.h <= 0) continue;
        for (int i = 0; i < s->n; i++)
            if (overlap(s->r[i], a)) {
                a = box(s->r[i], a);
                s->r[i] = s->r[--s->n];
                i = -1; /* merged: rescan */
            }
        if (s->n == OMK_SETTLE_MAX) {
            for (int i = 1; i < s->n; i++) s->r[0] = box(s->r[0], s->r[i]);
            a = box(s->r[0], a);
            s->n = 0;
        }
        s->r[s->n++] = a;
        added = 1;
    }
    if (!added) return;
    if (empty) s->t_first = now;
    s->t_last = now;
    s->frames++;
}

/* The cap counts from the first frame, or from the end of a batch that held it. */
static long long cap_from(const struct omk_settle *s) {
    return s->batch_until > s->t_first ? s->batch_until : s->t_first;
}

int omk_settle_due(const struct omk_settle *s, long long now) {
    if (!s->n || omk_settle_batching(s, now)) return 0;
    if (s->quiet_ms <= 0) return 1;
    return now - s->t_last >= (long long)s->quiet_ms * 1000 || now - cap_from(s) >= (long long)s->cap_ms * 1000;
}

int omk_settle_next_ms(const struct omk_settle *s, long long now) {
    if (!s->n) return -1;
    long long left;
    if (omk_settle_batching(s, now)) {
        left = s->batch_until - now;
    } else {
        if (s->quiet_ms <= 0) return 0;
        left = (long long)s->quiet_ms * 1000 - (now - s->t_last);
        long long cap = (long long)s->cap_ms * 1000 - (now - cap_from(s));
        if (cap < left) left = cap;
    }
    return left <= 0 ? 0 : (int)((left + 999) / 1000);
}

int omk_settle_take(struct omk_settle *s, struct omk_rect *out, int max) {
    int n = s->n;
    if (!n || max <= 0) {
        s->n = 0;
        return 0;
    }
    if (n > max) {
        struct omk_rect b = s->r[0];
        for (int i = 1; i < n; i++) b = box(b, s->r[i]);
        out[0] = b;
        n = 1;
    } else {
        memcpy(out, s->r, (size_t)n * sizeof *out);
    }
    s->n = 0;
    s->t_first = s->t_last = 0;
    s->updates++;
    return n;
}

void omk_settle_drop(struct omk_settle *s) {
    s->n = 0;
    s->t_first = s->t_last = 0;
}

void omk_settle_batch(struct omk_settle *s, int ms, long long now) {
    if (ms <= 0) {
        if (omk_settle_batching(s, now)) s->batch_until = now; /* the cap counts from here */
        return;
    }
    if (!omk_settle_batching(s, now)) {
        s->batch_start = now;
        s->batches++;
    }
    long long until = now + (long long)ms * 1000, last = s->batch_start + (long long)s->batch_max_ms * 1000;
    if (until > last) until = last;
    if (until > s->batch_until) s->batch_until = until;
}
