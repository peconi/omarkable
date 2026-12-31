/* omarkable-panel: direct ink, free of the engine and Wayland (host-testable).
 * SPDX-License-Identifier: MIT
 *
 * Stock's pen path, made safe by the app's own frame (docs/bridge.md "Direct ink"). A developer switch,
 * off by default (OMK_FEAT_DIRECT_INK in session.conf; the session sends `ink on`). While the pen tip is
 * down inside an ink zone the session declared (Xournal++'s page area while it is focused), the bridge
 * draws a provisional black line between consecutive pen reports straight into the engine framebuffer
 * and swaps that small rectangle in the Pen waveform at once, about 50 ms before the app's own frame
 * reaches the bridge through the compositor. The shadow image (the app's frames) stays the truth:
 *
 *   - every provisional segment waits to be CONFIRMED: the shadow shows ink along its center line (the
 *     app drew the stroke there). Its rectangle is then redrawn from the shadow, so whatever the app drew
 *     differently (width, a straightened shape, a ruler line) wins at once;
 *   - a segment the app has not confirmed after confirm_ms (default 200) EXPIRES and its rectangle is
 *     redrawn from the shadow, so a tool that draws nothing dark under the pen (eraser, highlighter,
 *     selection, hand, text, a zoomed or scrolled page that moved) leaves nothing behind;
 *   - the gate: a stroke whose segments mostly expired closes it, and the next strokes take the normal
 *     path until one of them is found in the shadow again (the user went back to a pen). The app's tool
 *     is learned from its own frames, so no hint from the app is needed; `ink-tool other` closes it
 *     from outside as well (an app-side hint), the eraser end of the Marker never draws.
 *
 * Light smoothing (PEN.md R6, no prediction): an exponential average of the reports, never ahead of the
 * real pen (each smoothed point lies between the previous one and the report); 0 = off (default). */
#ifndef OMK_DIRECTINK_H
#define OMK_DIRECTINK_H

#include "wl.h" /* struct omk_rect */
#include <stdint.h>

#define OMK_DI_MAX_ZONES 4
#define OMK_DI_MAX_SEGS 512
#define OMK_DI_MAX_TRACE 256
#define OMK_DI_BLACK 0xFF000000u
#define OMK_DI_WHITE 0xFFFFFFFFu

/* The panel pixel the shadow image gives at (x, y) for ink, as the pen path draws it (black or white). */
typedef uint32_t (*omk_di_truth_fn)(void *ctx, int x, int y);
/* The page under the panel point (x, y): 1 and its rectangle in panel pixels, or 0 when the point is not
 * on a page (the app's background around its pages, a page's border or shadow). */
typedef int (*omk_di_page_fn)(void *ctx, int x, int y, struct omk_rect *page);

struct omk_di_seg {
    int x0, y0, x1, y1;
    long long t;        /* drawn at (us) */
    struct omk_rect r;  /* the pixels it may have drawn (clipped to the framebuffer) */
};

struct omk_di {
    /* settings (control FIFO) */
    int on;          /* the switch: `ink on|off`, default off */
    int width;       /* line width in panel pixels (1..8, default 2) */
    int confirm_ms;  /* an unconfirmed segment is redrawn from the shadow after this (default 200) */
    int smooth;      /* 0..90: weight in percent of the previous smoothed point (0 = the raw reports) */
    int tool_ok;     /* `ink-tool pen` (1, default) | `ink-tool other` (0): an app-side hint */
    struct omk_rect zones[OMK_DI_MAX_ZONES]; /* panel pixels */
    int n_zones;
    /* the engine framebuffer (RGB32, what the panel shows) and the truth */
    uint32_t *fb;
    long stride_px;
    int w, h;
    omk_di_truth_fn truth;
    void *truth_ctx;
    /* the page check (`ink-page RRGGBB`; NULL = none, the zones alone): a stroke must start on a page and
     * its ink stays on that page */
    omk_di_page_fn page;
    void *page_ctx;
    struct omk_rect clip; /* the page of the current stroke (panel pixels), when clipped */
    int clipped;
    /* state */
    int gate;        /* 1: draw (the app's frames confirmed the last stroke, or nothing said otherwise) */
    int stroke;      /* the tip is down (any stroke) */
    int down;        /* ... and the stroke started inside a zone: it is direct ink (or traced) */
    int drawing;     /* ... and it draws (the gate was open at its first report) */
    double sx, sy;   /* last smoothed point */
    int lx, ly;      /* last drawn point */
    int rx, ry;      /* last raw report */
    struct omk_di_seg seg[OMK_DI_MAX_SEGS];
    int n_seg;
    /* the gate's evidence */
    int stroke_drawn, stroke_confirmed, stroke_expired, stroke_open; /* drawn strokes not yet judged */
    struct { int x, y; } trace[OMK_DI_MAX_TRACE]; /* a normal-path stroke, checked against the shadow */
    int n_trace, tracing;
    long long trace_end;
    /* counters (status file) */
    unsigned long segments, swaps, confirmed, expired, reconciled, gate_closed, gate_opened;
};

/* Defaults: off, width 2, confirm 200 ms, no smoothing, tool pen, gate open, no zones. */
void omk_di_init(struct omk_di *di);
/* Where to draw and how to read the truth. stride_px in pixels (uint32_t). */
void omk_di_set_fb(struct omk_di *di, uint32_t *fb, long stride_px, int w, int h, omk_di_truth_fn truth, void *ctx);
/* The ink zones in panel pixels (n = 0: none). A pending segment outside the new zones is reconciled by
 * the next omk_di_flush or omk_di_tick. */
void omk_di_set_zones(struct omk_di *di, const struct omk_rect *z, int n);
/* The page check: fn NULL turns it off (the zones alone decide, as before `ink-page`). */
void omk_di_set_page(struct omk_di *di, omk_di_page_fn fn, void *ctx);
/* The page around the source pixel (x, y) inside zone (source pixels, XRGB rows of stride pixels), with
 * bg the app's background color around its pages (0xRRGGBB, Xournal++'s settings.xml backgroundColor):
 * along the point's row and column, the nearest run of at least 4 background pixels (or the zone's edge)
 * bounds the page; between it and the page lie the page's border and shadow, skipped up to the first run
 * of 8 equal pixels (the paper's margin), at most 64 pixels. Returns 1 and the page in *out (source
 * pixels, inside the zone), or 0 when the point is on the background, a border or a shadow. */
int omk_di_page_find(const uint32_t *px, long stride, struct omk_rect zone, uint32_t bg, int x, int y,
                     struct omk_rect *out);
/* Is direct ink armed: on, a zone, the tool hint pen? (The gate is checked per stroke.) */
int omk_di_armed(const struct omk_di *di);
/* A pen report (panel pixels): contact 1 at every report with the tip down, contact 0 once at the lift.
 * rubber: the Marker's eraser end. Returns 1 and the rectangle to swap in the Pen waveform when it drew
 * provisional ink into the framebuffer, else 0 (the framebuffer is untouched). */
int omk_di_pen(struct omk_di *di, int x, int y, int contact, int rubber, long long t, struct omk_rect *out);
/* After main.c drew the panel rectangle p from the shadow (an app frame): puts the still pending
 * provisional ink inside p back, so a frame that is older than the newest ink does not erase it until
 * it is confirmed or expires. Returns how many pixels it drew. */
int omk_di_overlay(struct omk_di *di, struct omk_rect p);
/* Confirms or expires pending segments at now and redraws their rectangles from the truth (keeping the
 * other pending ink). Returns how many rectangles changed in the framebuffer (in out, at most max): each
 * needs a Pen swap. Also judges finished strokes for the gate. */
int omk_di_tick(struct omk_di *di, long long now, struct omk_rect *out, int max);
/* Every pending segment reconciled now (ink off, zones gone, rotation). Same return as omk_di_tick. */
int omk_di_flush(struct omk_di *di, struct omk_rect *out, int max);
/* ms until the next segment expires or a traced stroke is judged, -1 when nothing waits. */
int omk_di_next_ms(const struct omk_di *di, long long now);
/* Parses "none" or up to max words X,Y,W,H (w, h > 0). Returns the count, -1 on a malformed list. */
int omk_di_parse_rects(const char *s, struct omk_rect *out, int max);

#endif
