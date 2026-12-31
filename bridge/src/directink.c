/* omarkable-panel: direct ink (see directink.h), free of the engine and Wayland (host-testable).
 * SPDX-License-Identifier: MIT */
#include "directink.h"

#include <stdlib.h>
#include <string.h>

/* A drawn stroke whose segments mostly expired closes the gate; this many expired segments with none
 * confirmed stop the stroke at once (an eraser drawn as black ink would otherwise trail the pen). */
#define DI_EARLY_CLOSE 8
/* A normal-path stroke reopens the gate when the shadow shows it within this long after the lift. */
#define DI_TRACE_MS 1000
/* Share of a segment's center line that must be ink in the shadow (percent). */
#define DI_CONFIRM_PCT 75
/* Share of a traced stroke's reports that must be ink in the shadow to reopen the gate (percent). */
#define DI_TRACE_PCT 60
#define DI_MAX_OUT 32

static struct omk_rect empty_rect(void) { return (struct omk_rect){0, 0, 0, 0}; }

static int rect_empty(struct omk_rect r) { return r.w <= 0 || r.h <= 0; }

static struct omk_rect isect(struct omk_rect a, struct omk_rect b) {
    int x0 = a.x > b.x ? a.x : b.x, y0 = a.y > b.y ? a.y : b.y;
    int x1 = a.x + a.w < b.x + b.w ? a.x + a.w : b.x + b.w, y1 = a.y + a.h < b.y + b.h ? a.y + a.h : b.y + b.h;
    if (x1 <= x0 || y1 <= y0) return empty_rect();
    return (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
}

static struct omk_rect bbox(struct omk_rect a, struct omk_rect b) {
    if (rect_empty(a)) return b;
    if (rect_empty(b)) return a;
    int x0 = a.x < b.x ? a.x : b.x, y0 = a.y < b.y ? a.y : b.y;
    int x1 = a.x + a.w > b.x + b.w ? a.x + a.w : b.x + b.w, y1 = a.y + a.h > b.y + b.h ? a.y + a.h : b.y + b.h;
    return (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
}

static int near(struct omk_rect a, struct omk_rect b) {
    struct omk_rect g = {a.x - 2, a.y - 2, a.w + 4, a.h + 4};
    return !rect_empty(isect(g, b));
}

void omk_di_init(struct omk_di *di) {
    memset(di, 0, sizeof *di);
    di->width = 2;
    di->confirm_ms = 200;
    di->tool_ok = 1;
    di->gate = 1;
}

void omk_di_set_fb(struct omk_di *di, uint32_t *fb, long stride_px, int w, int h, omk_di_truth_fn truth, void *ctx) {
    di->fb = fb;
    di->stride_px = stride_px;
    di->w = w;
    di->h = h;
    di->truth = truth;
    di->truth_ctx = ctx;
}

void omk_di_set_zones(struct omk_di *di, const struct omk_rect *z, int n) {
    if (n < 0) n = 0;
    if (n > OMK_DI_MAX_ZONES) n = OMK_DI_MAX_ZONES;
    di->n_zones = 0;
    for (int i = 0; i < n; i++)
        if (!rect_empty(z[i])) di->zones[di->n_zones++] = z[i];
}

void omk_di_set_page(struct omk_di *di, omk_di_page_fn fn, void *ctx) {
    di->page = fn;
    di->page_ctx = ctx;
}

#define PAGE_BG_RUN 4    /* this many background pixels in a row: the app's background */
#define PAGE_PAPER_RUN 8 /* this many equal pixels in a row: the paper's margin */
#define PAGE_RIM_MAX 64  /* a page's border and shadow are at most this wide */

/* Along one line (pixel i at base[i * step], i in [a, b)), from the background's inner end s toward the
 * start point c (dir +1 or -1): the first pixel of a run of PAGE_PAPER_RUN equal pixels (the paper's
 * edge), at most PAGE_RIM_MAX from s and not beyond c; -1 when there is none (c is on the rim). */
static int paper_from(const uint32_t *base, long step, int a, int b, int s, int c, int dir) {
    for (int j = s, k = 0; k <= PAGE_RIM_MAX && (dir > 0 ? j <= c : j >= c); j += dir, k++) {
        uint32_t v = base[(long)j * step] & 0xFFFFFFu;
        int n = 1;
        while (n < PAGE_PAPER_RUN) {
            int i = j + dir * n;
            if (i < a || i >= b || (base[(long)i * step] & 0xFFFFFFu) != v) break;
            n++;
        }
        if (n == PAGE_PAPER_RUN) return j;
    }
    return -1;
}

/* The page's extent [*lo, *hi) along one line through c, within [a, b). 0: c is not on a page. */
static int page_span(const uint32_t *base, long step, int a, int b, int c, uint32_t bg, int *lo, int *hi) {
#define PX(i) (base[(long)(i) * step] & 0xFFFFFFu)
    if (PX(c) == bg) return 0;
    *lo = a;
    *hi = b;
    for (int i = c - 1; i >= a; i--) { /* toward a */
        if (PX(i) != bg) continue;
        int n = 0;
        while (i - n >= a && PX(i - n) == bg) n++;
        if (n < PAGE_BG_RUN && i - n >= a) { i -= n; continue; } /* a few pixels of that color on the page */
        int j = paper_from(base, step, a, b, i + 1, c, +1);
        if (j < 0) return 0;
        *lo = j;
        break;
    }
    for (int i = c + 1; i < b; i++) { /* toward b */
        if (PX(i) != bg) continue;
        int n = 0;
        while (i + n < b && PX(i + n) == bg) n++;
        if (n < PAGE_BG_RUN && i + n < b) { i += n; continue; }
        int j = paper_from(base, step, a, b, i - 1, c, -1);
        if (j < 0) return 0;
        *hi = j + 1;
        break;
    }
#undef PX
    return *hi > *lo;
}

int omk_di_page_find(const uint32_t *px, long stride, struct omk_rect zone, uint32_t bg, int x, int y,
                     struct omk_rect *out) {
    if (!px || zone.w <= 0 || zone.h <= 0 || x < zone.x || y < zone.y || x >= zone.x + zone.w || y >= zone.y + zone.h)
        return 0;
    bg &= 0xFFFFFFu;
    int x0, x1, y0, y1;
    if (!page_span(px + (long)y * stride, 1, zone.x, zone.x + zone.w, x, bg, &x0, &x1)) return 0;
    if (!page_span(px + x, stride, zone.y, zone.y + zone.h, y, bg, &y0, &y1)) return 0;
    *out = (struct omk_rect){x0, y0, x1 - x0, y1 - y0};
    return 1;
}

int omk_di_armed(const struct omk_di *di) {
    return di->on && di->n_zones > 0 && di->tool_ok && di->fb && di->truth;
}

static int in_zones(const struct omk_di *di, int x, int y) {
    for (int i = 0; i < di->n_zones; i++) {
        const struct omk_rect *z = &di->zones[i];
        if (x >= z->x && x < z->x + z->w && y >= z->y && y < z->y + z->h) return 1;
    }
    return 0;
}

/* One square of the line's width at (x, y), black, inside the framebuffer, the zones and clip. */
static int stamp(struct omk_di *di, int x, int y, struct omk_rect clip, struct omk_rect *bb) {
    int n = 0, x0 = x - (di->width - 1) / 2, y0 = y - (di->width - 1) / 2;
    for (int v = y0; v < y0 + di->width; v++) {
        if (v < 0 || v >= di->h || v < clip.y || v >= clip.y + clip.h) continue;
        uint32_t *row = di->fb + (size_t)v * (size_t)di->stride_px;
        for (int u = x0; u < x0 + di->width; u++) {
            if (u < 0 || u >= di->w || u < clip.x || u >= clip.x + clip.w || !in_zones(di, u, v)) continue;
            if (di->clipped && (u < di->clip.x || u >= di->clip.x + di->clip.w || v < di->clip.y ||
                                v >= di->clip.y + di->clip.h))
                continue; /* off the stroke's page */
            row[u] = OMK_DI_BLACK;
            *bb = bbox(*bb, (struct omk_rect){u, v, 1, 1});
            n++;
        }
    }
    return n;
}

/* Bresenham from (x0, y0) to (x1, y1), stamping the line's width. */
static int line(struct omk_di *di, int x0, int y0, int x1, int y1, struct omk_rect clip, struct omk_rect *bb) {
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1, dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1, err = dx + dy, n = 0;
    for (;;) {
        n += stamp(di, x0, y0, clip, bb);
        if (x0 == x1 && y0 == y1) break;
        int e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
    return n;
}

static struct omk_rect whole(const struct omk_di *di) { return (struct omk_rect){0, 0, di->w, di->h}; }

static int add_segment(struct omk_di *di, int x0, int y0, int x1, int y1, long long t, struct omk_rect *out) {
    if (di->n_seg >= OMK_DI_MAX_SEGS) return 0; /* the app is stuck: its own frames will draw it */
    struct omk_rect bb = empty_rect();
    if (!line(di, x0, y0, x1, y1, whole(di), &bb)) return 0;
    struct omk_di_seg *s = &di->seg[di->n_seg++];
    *s = (struct omk_di_seg){x0, y0, x1, y1, t, bb};
    di->segments++;
    di->stroke_drawn++;
    di->swaps++;
    *out = bb;
    return 1;
}

int omk_di_pen(struct omk_di *di, int x, int y, int contact, int rubber, long long t, struct omk_rect *out) {
    *out = empty_rect();
    if (!contact) {
        int drew = 0;
        /* With smoothing the line trails the pen: finish it at the real last report (never beyond). */
        if (di->drawing && (di->lx != di->rx || di->ly != di->ry))
            drew = add_segment(di, di->lx, di->ly, di->rx, di->ry, t, out);
        if (di->down && !di->drawing && di->tracing) di->trace_end = t;
        di->stroke = di->down = di->drawing = 0;
        return drew;
    }
    if (!di->stroke) {
        /* The first report of a stroke decides it: only a stroke that starts inside a zone. A stroke from
         * the toolbar into the page never draws, a stroke that leaves the zone is clipped to it. */
        di->stroke = 1;
        di->clipped = 0;
        if (!omk_di_armed(di) || rubber || !in_zones(di, x, y)) return 0;
        if (di->page) {
            /* on a page only (not the background beside it, its border or shadow), and clipped to it */
            struct omk_rect pg;
            if (!di->page(di->page_ctx, x, y, &pg) || pg.w <= 0 || pg.h <= 0) return 0;
            di->clip = pg;
            di->clipped = 1;
        }
        di->down = 1;
        di->rx = di->lx = x;
        di->ry = di->ly = y;
        di->sx = x;
        di->sy = y;
        if (!di->gate) {
            /* The normal path draws this stroke; remember where, to check it against the app's frame. Each
             * stroke is judged on its own (an eraser's trace would dilute the pen stroke after it). */
            di->n_trace = 0;
            di->tracing = 1;
            di->trace_end = 0;
            if (di->n_trace < OMK_DI_MAX_TRACE) {
                di->trace[di->n_trace].x = x;
                di->trace[di->n_trace].y = y;
                di->n_trace++;
            }
            return 0;
        }
        di->drawing = 1;
        return add_segment(di, x, y, x, y, t, out);
    }
    if (!di->down) return 0;
    di->rx = x;
    di->ry = y;
    if (!di->drawing) {
        if (di->tracing && di->n_trace < OMK_DI_MAX_TRACE) {
            di->trace[di->n_trace].x = x;
            di->trace[di->n_trace].y = y;
            di->n_trace++;
        }
        return 0;
    }
    if (!omk_di_armed(di)) { /* switched off or the zone went mid-stroke */
        di->drawing = 0;
        return 0;
    }
    double k = di->smooth / 100.0;
    di->sx = di->sx * k + x * (1.0 - k);
    di->sy = di->sy * k + y * (1.0 - k);
    int nx = (int)(di->sx + (di->sx >= 0 ? 0.5 : -0.5)), ny = (int)(di->sy + (di->sy >= 0 ? 0.5 : -0.5));
    if (nx == di->lx && ny == di->ly) return 0;
    int drew = add_segment(di, di->lx, di->ly, nx, ny, t, out);
    di->lx = nx;
    di->ly = ny;
    return drew;
}

int omk_di_overlay(struct omk_di *di, struct omk_rect p) {
    int n = 0;
    if (!di->fb) return 0;
    for (int i = 0; i < di->n_seg; i++) {
        struct omk_di_seg *s = &di->seg[i];
        if (rect_empty(isect(s->r, p))) continue;
        struct omk_rect bb = empty_rect();
        n += line(di, s->x0, s->y0, s->x1, s->y1, p, &bb);
    }
    return n;
}

static int dark(uint32_t v) {
    unsigned r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
    return ((r * 77 + g * 150 + b * 29) >> 8) < 128;
}

/* Is there ink in the shadow at (x, y) or right beside it (the app's line may sit a pixel off ours)? */
static int ink_near(const struct omk_di *di, int x, int y) {
    for (int v = y - 1; v <= y + 1; v++)
        for (int u = x - 1; u <= x + 1; u++)
            if (u >= 0 && v >= 0 && u < di->w && v < di->h && dark(di->truth(di->truth_ctx, u, v))) return 1;
    return 0;
}

static int confirmed(const struct omk_di *di, const struct omk_di_seg *s) {
    int x0 = s->x0, y0 = s->y0, x1 = s->x1, y1 = s->y1;
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1, dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1, err = dx + dy;
    int len = (dx > -dy ? dx : -dy) + 1, step = len > 64 ? len / 64 : 1, i = 0, seen = 0, ink = 0;
    for (;;) {
        if (i++ % step == 0) {
            seen++;
            ink += ink_near(di, x0, y0);
        }
        if (x0 == x1 && y0 == y1) break;
        int e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
    return seen && ink * 100 >= seen * DI_CONFIRM_PCT;
}

/* Redraws r from the truth, puts the still pending ink back, and returns the bounding box of what
 * changed in the framebuffer. */
static struct omk_rect reconcile(struct omk_di *di, struct omk_rect r) {
    r = isect(r, whole(di));
    struct omk_rect changed = empty_rect();
    if (rect_empty(r)) return changed;
    uint32_t *old = malloc((size_t)r.w * (size_t)r.h * sizeof *old);
    for (int v = r.y; v < r.y + r.h; v++) {
        uint32_t *row = di->fb + (size_t)v * (size_t)di->stride_px;
        if (old) memcpy(old + (size_t)(v - r.y) * (size_t)r.w, row + r.x, (size_t)r.w * sizeof *old);
        for (int u = r.x; u < r.x + r.w; u++) row[u] = di->truth(di->truth_ctx, u, v);
    }
    omk_di_overlay(di, r);
    for (int v = r.y; v < r.y + r.h; v++) {
        const uint32_t *row = di->fb + (size_t)v * (size_t)di->stride_px;
        for (int u = r.x; u < r.x + r.w; u++)
            if (!old || old[(size_t)(v - r.y) * (size_t)r.w + (size_t)(u - r.x)] != row[u])
                changed = bbox(changed, (struct omk_rect){u, v, 1, 1});
    }
    free(old);
    return changed;
}

/* Reconciles the given rectangles (merged where they touch) and fills out[] with what changed. */
static int reconcile_all(struct omk_di *di, struct omk_rect *rs, int n, struct omk_rect *out, int max) {
    for (int merged = 1; merged;) {
        merged = 0;
        for (int i = 0; i < n && !merged; i++)
            for (int j = i + 1; j < n && !merged; j++)
                if (near(rs[i], rs[j])) {
                    rs[i] = bbox(rs[i], rs[j]);
                    rs[j] = rs[--n];
                    merged = 1;
                }
    }
    int k = 0;
    for (int i = 0; i < n; i++) {
        struct omk_rect c = reconcile(di, rs[i]);
        if (rect_empty(c)) continue;
        di->reconciled++;
        if (k < max) out[k++] = c;
        else if (max > 0) out[max - 1] = bbox(out[max - 1], c);
    }
    return k;
}

static void judge(struct omk_di *di) {
    if (di->drawing || di->n_seg || di->stroke_confirmed + di->stroke_expired == 0) return;
    if (di->stroke_expired > di->stroke_confirmed && di->gate) {
        di->gate = 0;
        di->gate_closed++;
    }
    di->stroke_drawn = di->stroke_confirmed = di->stroke_expired = 0;
}

static void judge_trace(struct omk_di *di, long long now) {
    /* Checked after every frame from the lift on: a match opens the gate at once. */
    if (!di->tracing || di->down || !di->trace_end) return;
    int ink = 0;
    if (di->truth)
        for (int i = 0; i < di->n_trace; i++) ink += ink_near(di, di->trace[i].x, di->trace[i].y);
    if (di->n_trace && ink * 100 >= di->n_trace * DI_TRACE_PCT) {
        if (!di->gate) di->gate_opened++;
        di->gate = 1;
        di->tracing = 0;
        di->n_trace = 0;
    } else if (now - di->trace_end >= (long long)DI_TRACE_MS * 1000) {
        di->tracing = 0; /* the app never drew it: the gate stays closed */
        di->n_trace = 0;
    }
}

int omk_di_tick(struct omk_di *di, long long now, struct omk_rect *out, int max) {
    struct omk_rect rs[OMK_DI_MAX_SEGS];
    int n = 0, kept = 0;
    if (!di->fb || !di->truth) return 0;
    for (int i = 0; i < di->n_seg; i++) {
        struct omk_di_seg *s = &di->seg[i];
        int ok = confirmed(di, s);
        if (ok || now - s->t >= (long long)di->confirm_ms * 1000) {
            if (ok) { di->confirmed++; di->stroke_confirmed++; }
            else { di->expired++; di->stroke_expired++; }
            rs[n++] = s->r;
        } else {
            di->seg[kept++] = *s;
        }
    }
    di->n_seg = kept;
    if (di->drawing && di->stroke_expired >= DI_EARLY_CLOSE && !di->stroke_confirmed) {
        di->drawing = 0; /* the rest of this stroke takes the normal path */
        if (di->gate) di->gate_closed++;
        di->gate = 0;
    }
    int k = n ? reconcile_all(di, rs, n, out, max) : 0;
    judge(di);
    judge_trace(di, now);
    return k;
}

int omk_di_flush(struct omk_di *di, struct omk_rect *out, int max) {
    struct omk_rect rs[OMK_DI_MAX_SEGS];
    int n = 0;
    for (int i = 0; i < di->n_seg; i++) rs[n++] = di->seg[i].r;
    di->n_seg = 0;
    di->drawing = 0;
    di->stroke_drawn = di->stroke_confirmed = di->stroke_expired = 0;
    if (!di->fb || !di->truth) return 0;
    return n ? reconcile_all(di, rs, n, out, max) : 0;
}

int omk_di_next_ms(const struct omk_di *di, long long now) {
    long long best = -1;
    for (int i = 0; i < di->n_seg; i++) {
        long long left = di->seg[i].t + (long long)di->confirm_ms * 1000 - now;
        if (best < 0 || left < best) best = left < 0 ? 0 : left;
    }
    if (di->tracing && !di->down && di->trace_end) {
        /* The app's frames wake the bridge anyway; this is only the give-up time. */
        long long left = di->trace_end + (long long)DI_TRACE_MS * 1000 - now;
        if (left < 0) left = 0;
        if (best < 0 || left < best) best = left;
    }
    return best < 0 ? -1 : (int)(best / 1000) + 1;
}

int omk_di_parse_rects(const char *s, struct omk_rect *out, int max) {
    while (*s == ' ' || *s == '\t') s++;
    if (!strncmp(s, "none", 4) && (s[4] == 0 || s[4] == ' ' || s[4] == '\t' || s[4] == '\r' || s[4] == '\n')) return 0;
    int n = 0;
    while (*s) {
        char *end;
        long v[4];
        for (int i = 0; i < 4; i++) {
            v[i] = strtol(s, &end, 10);
            if (end == s || v[i] < 0 || v[i] > 100000) return -1;
            s = end;
            if (i < 3) {
                if (*s != ',') return -1;
                s++;
            }
        }
        if (v[2] <= 0 || v[3] <= 0 || n >= max) return -1;
        out[n++] = (struct omk_rect){(int)v[0], (int)v[1], (int)v[2], (int)v[3]};
        while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    }
    return n;
}
