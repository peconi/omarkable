/* omarkable-panel: mirror a headless wlroots compositor onto the reMarkable Paper Pro panel.
 * SPDX-License-Identifier: MIT
 *
 * Damage-driven: every screencopy damage rectangle is drawn at once with a fast black and
 * white waveform (ordered dithering), and once the screen has been quiet for --idle-ms the
 * touched area is redrawn in true gray with a quality waveform, or in color where it lies in a
 * color zone or on the visible wallpaper and really holds color (src/colorzone.c). SIGUSR1 forces a full-panel quality refresh. The session
 * changes the refresh timings, the color zones and the rotation at run time through the
 * control FIFO. The idea of screencopy plus quill with ordered dithering comes
 * from einkbridge in android-on-remarkable-paper-pro (MIT, Maxime Rivest); this is a new
 * implementation in C. */
#define _GNU_SOURCE
#include "engine.h"
#include "colorzone.h"
#include "cursor.h"
#include "damage.h"
#include "directink.h"
#include "goodbye.h"
#include "panelpower.h"
#include "refresh.h"
#include "settle.h"
#include "feat.h"
#include "wakelock.h"
#include "wl.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/signalfd.h>
#include <sys/stat.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define VERSION "0.6.4"

enum policy { POLICY_AUTO, POLICY_FAST, POLICY_QUALITY };
enum kind { KIND_FAST, KIND_GRAY, KIND_COLOR, KIND_PEN, KIND_INK }; /* INK: color ink (src/feat.h) */

static struct {
    int rotate;
    int fast_mode, quality_mode;
    int idle_ms;      /* quality cleanup of a region this long after its last change */
    int max_age_ms;   /* ... or this long after its first uncleaned change, even while it changes */
    int color;
    int verbose;
    int full_after;   /* full refresh after this many partial updates, once the screen is idle */
    int threshold;
    int hold_s;
    int test_color;
    const char *output;
    const char *vendor;
    /* pen fast path (docs/bridge.md "Refresh policy (pen)") */
    int pen;                /* 0 = off */
    const char *pen_device; /* NULL = find "Elan marker input" */
    int pen_mode;           /* engine screen mode for ink while the pen writes */
    int pen_hold_ms;        /* the pen counts as writing this long after its last contact */
    int pen_max;            /* damage up to this size (panel pixels, each side) takes the pen path */
    int pen_stats;          /* log ink latency per stroke group */
    int clean_after;        /* fast updates in one spot before a small change gets its quality pass */
    int touch;              /* 0 = do not watch the touch screen */
    int nice;               /* the bridge's own nice level (the ink and typing path; 0 = leave it) */
    int keys;               /* 0 = do not watch keyboards (typing keeps the immediate path) */
} opt = {90, OMK_MODE_ANIMATION, OMK_MODE_UI, 1000, 4000, 0, 0, 300, 0, 3, 0, NULL, NULL,
         1, NULL, OMK_MODE_PEN, 1000, 640, 0, 3, 1, -5, 1};

/* The settle window for one-off changes and our apps' `batch` (src/settle.c). */
static struct omk_settle st;
static int settle_auto = 1; /* the refresh policy is auto (the settle window and draw-once apply only then) */
/* The panel's power chip up on input (src/panelpower.c). */
static struct omk_pp pp;
#define G2194_DIR "/sys/bus/i2c/drivers/g2194-regulator"
/* `trace on`: one ftrace marker per swap and per input that may draw (tools/bench/pen/swap-trace.sh). */
static int trace_fd = -1;
static void trace_mark(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

/* Pending quality passes, the ghost map and the ghost load (src/refresh.c). */
static struct omk_rf rf;
/* The developer switches (src/feat.h), all off by default: `feature NAME on|off` on the control FIFO. */
static struct omk_feat ft;
static int ink_flags = 0x10; /* color-ink-final: the pen path's UpdateFlag bits (0x10 color ink) */
enum { VIEW_AUTO, VIEW_GHOST, VIEW_FULL, VIEW_CLEAN };
static int view_method = VIEW_AUTO; /* flash-on-view: auto = the engine's ghostControl when it has one */
/* The mouse cursor in the captured frames, as the session daemon says (src/cursor.h). */
static struct omk_cursor cursor;
static void rf_sync(void) {
    rf.idle_ms = opt.idle_ms;
    rf.max_age_ms = opt.max_age_ms;
    rf.full_after = opt.full_after;
    rf.clean_after = opt.clean_after;
}

/* Where color may go, in source (compositor buffer) coordinates (src/colorzone.c): a quality pass
 * draws the part of a region in color, with color_mode, where it really holds color pixels; everything
 * else is drawn in gray. The session sends the sets (`zones`, `wallpaper`, `covers`, `overlay`):
 * zones are always color (the bar's strip when ticked, the color apps' windows), the wallpaper is color
 * where no window covers it, covers are the other windows (a key typed in one stays black and white),
 * overlay is the shell's open menu or panel, which the compositor's tree and screencopy do not show
 * (the shell reports it). Nothing set = a gray panel. */
static struct omk_cz cz;
static int color_mode = OMK_MODE_CONTENT;
#define MAX_ZONES OMK_CZ_MAX_ZONES

/* hold: frames are mirrored into the shadow but nothing is drawn, so a rotation or another
 * whole-screen change reaches the panel as one full refresh at `release` (or after the hold's
 * seconds, default 5). The session also holds the panel while the tablet sleeps. */
static long long hold_until;
static int need_full; /* a full refresh at the next chance (rotation, output size change) */

/* The last frame at shutdown (src/goodbye.h): --clear-at-shutdown (the full session) draws the panel white
 * with one full refresh when the bridge ends while the system goes down. panel_white: the panel shows an
 * all-white page cleaned by a full refresh, and nothing but white was drawn since (Settings > Power off's
 * goodbye page), so the shutdown adds no second flash. goodbye_shown: the `goodbye` control command's white
 * page is up (a dry run while the desktop runs); its release redraws the desktop with a full refresh. */
static int clear_at_shutdown;
static int panel_white;
static int goodbye_shown;

static struct { unsigned long fast, gray, color, full, pen, ink; } stats;
static unsigned long stats_written = ~0UL; /* sum of the counters at the last status write */

static volatile sig_atomic_t stop_flag, full_flag, cycle_flag;
static struct omk_engine eng;
static int sig_fd = -1;
static long long t_start;

/* Shadow copy of the compositor image, upright, XRGB8888 (B, G, R, X), tightly packed. */
static uint32_t *shadow;
static int src_w, src_h;

static long long now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

/* Signals are blocked in every thread (the engine's threads inherit the mask) and read
 * from a signalfd in the main loop, so they never land on an engine thread. */
static void trace_mark(const char *fmt, ...) {
    if (trace_fd < 0) return;
    char b[160];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    if (n > 0) {
        if (n >= (int)sizeof b) n = (int)sizeof b - 1;
        if (write(trace_fd, b, (size_t)n) < 0) { /* best effort */ }
    }
}

static void trace_set(int on) {
    if (!on) {
        if (trace_fd >= 0) close(trace_fd);
        trace_fd = -1;
        return;
    }
    if (trace_fd >= 0) return;
    trace_fd = open("/sys/kernel/tracing/trace_marker", O_WRONLY | O_CLOEXEC | O_NONBLOCK);
    if (trace_fd < 0) trace_fd = open("/sys/kernel/debug/tracing/trace_marker", O_WRONLY | O_CLOEXEC | O_NONBLOCK);
    if (trace_fd < 0) fprintf(stderr, "omarkable-panel: trace: no trace_marker (tracefs not mounted?)\n");
}

static int hold_active;
/* An input that may draw soon: the panel's power chip starts now, not at the swap. */
static void power_early(const char *why) {
    int r = omk_pp_kick(&pp, now_us(), hold_active);
    trace_mark("omk input %s kick=%d\n", why, r);
}

static void read_signals(void) {
    struct signalfd_siginfo si;
    while (sig_fd >= 0 && read(sig_fd, &si, sizeof si) == (ssize_t)sizeof si) {
        if (si.ssi_signo == SIGUSR1) full_flag = 1;
        else if (si.ssi_signo == SIGUSR2) cycle_flag = 1;
        else {
            stop_flag = 1;
            fprintf(stderr, "omarkable-panel: signal %u at %.1fs, stopping\n", si.ssi_signo,
                    (double)(now_us() - t_start) / 1e6);
        }
    }
}

/* Two display engines on one panel crash the tablet: refuse to start while xochitl runs.
 * Returns the pid of a running xochitl, 0 when none is found. */
static int xochitl_pid(void) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    struct dirent *de;
    int found = 0;
    while (!found && (de = readdir(d))) {
        if (de->d_name[0] < '0' || de->d_name[0] > '9') continue;
        char path[64], comm[32] = {0};
        snprintf(path, sizeof path, "/proc/%s/comm", de->d_name);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        ssize_t n = read(fd, comm, sizeof comm - 1);
        close(fd);
        if (n > 0 && !strncmp(comm, "xochitl\n", 8)) found = atoi(de->d_name);
    }
    closedir(d);
    return found;
}

/* ---- geometry ---- */

/* Output rectangle (source coordinates) to panel rectangle. */
static struct omk_rect to_panel(struct omk_rect r) {
    const int W = eng.width, H = eng.height;
    struct omk_rect p;
    switch (opt.rotate) {
    case 90: p.x = W - (r.y + r.h); p.y = r.x; p.w = r.h; p.h = r.w; break;
    case 180: p.x = W - (r.x + r.w); p.y = H - (r.y + r.h); p.w = r.w; p.h = r.h; break;
    case 270: p.x = r.y; p.y = H - (r.x + r.w); p.w = r.h; p.h = r.w; break;
    default: p = r; break;
    }
    if (p.x < 0) { p.w += p.x; p.x = 0; }
    if (p.y < 0) { p.h += p.y; p.y = 0; }
    if (p.x + p.w > W) p.w = W - p.x;
    if (p.y + p.h > H) p.h = H - p.y;
    if (p.w < 0) p.w = 0;
    if (p.h < 0) p.h = 0;
    return p;
}

static const uint8_t bayer8[8][8] = {
    {0, 32, 8, 40, 2, 34, 10, 42},   {48, 16, 56, 24, 50, 18, 58, 26},
    {12, 44, 4, 36, 14, 46, 6, 38},  {60, 28, 52, 20, 62, 30, 54, 22},
    {3, 35, 11, 43, 1, 33, 9, 41},   {51, 19, 59, 27, 49, 17, 57, 25},
    {15, 47, 7, 39, 13, 45, 5, 37},  {63, 31, 55, 23, 61, 29, 53, 21}};

static inline uint32_t src_pixel(int u, int v) {
    if (u < 0 || v < 0 || u >= src_w || v >= src_h) return 0xFFFFFFFFu;
    return shadow[(size_t)v * (size_t)src_w + (size_t)u];
}

/* Draws the panel rectangle p from the shadow image into the engine framebuffer. */
static void render(struct omk_rect p, enum kind k) {
    const int W = eng.width, H = eng.height;
    for (int y = p.y; y < p.y + p.h; y++) {
        uint32_t *row = (uint32_t *)(eng.pixels + (size_t)y * (size_t)eng.stride);
        for (int x = p.x; x < p.x + p.w; x++) {
            int u, v;
            switch (opt.rotate) {
            case 90: u = y; v = W - 1 - x; break;
            case 180: u = W - 1 - x; v = H - 1 - y; break;
            case 270: u = H - 1 - y; v = x; break;
            default: u = x; v = y; break;
            }
            uint32_t s = src_pixel(u, v);
            if (k == KIND_COLOR || k == KIND_INK) { row[x] = 0xFF000000u | (s & 0x00FFFFFFu); continue; }
            unsigned r = (s >> 16) & 255, g = (s >> 8) & 255, b = s & 255;
            unsigned l = (r * 77 + g * 150 + b * 29) >> 8;
            if (k == KIND_FAST) {
                unsigned t = opt.threshold ? 128 : (unsigned)bayer8[y & 7][x & 7] * 4 + 2;
                l = l >= t ? 255 : 0;
            } else if (k == KIND_PEN) {
                /* Ink: solid black for anything darker than light gray, no dithering (a dithered
                 * antialiased line comes out dotted). The clean pass after the pen lifts restores
                 * the grays. */
                l = l >= 192 ? 255 : 0;
            }
            row[x] = 0xFF000000u | (l << 16) | (l << 8) | l;
        }
    }
}

/* ---- direct ink (src/directink.c, docs/bridge.md "Direct ink"): a developer switch, off by default ----
 * While the pen writes inside the ink zone the session declared (Xournal++'s page area while it is focused,
 * OMK_FEAT_DIRECT_INK), the pen's own reports draw a provisional line into the engine framebuffer, swapped
 * in the Pen waveform at once; the app's frame replaces it (the shadow image is the truth). Off: none of
 * this runs (no zone, no pending ink, nothing in push or the loop). */
static struct omk_di di;
static struct omk_rect ink_src[OMK_DI_MAX_ZONES]; /* the zones as the session sent them (buffer pixels) */
static int ink_nsrc;
static long long ink_lat[4096];                   /* evdev event to the provisional swap, per report */
static int ink_lat_n;
static struct { int points; double p50, p90, max; } ink_last;

/* `ink-page RRGGBB` (the session: Xournal++'s backgroundColor): a stroke starts direct ink only on a
 * page, found in the shadow around the pen (src/directink.c omk_di_page_find), and stays on it. */
static long ink_bg = -1; /* -1: none (the zones alone) */

static int ink_page(void *ctx, int x, int y, struct omk_rect *page) {
    (void)ctx;
    const int W = eng.width, H = eng.height;
    int u, v;
    switch (opt.rotate) {
    case 90: u = y; v = W - 1 - x; break;
    case 180: u = W - 1 - x; v = H - 1 - y; break;
    case 270: u = H - 1 - y; v = x; break;
    default: u = x; v = y; break;
    }
    if (!shadow || ink_bg < 0 || u < 0 || v < 0 || u >= src_w || v >= src_h) return 0;
    for (int i = 0; i < ink_nsrc; i++) {
        struct omk_rect z = ink_src[i], r;
        if (z.x < 0) { z.w += z.x; z.x = 0; }
        if (z.y < 0) { z.h += z.y; z.y = 0; }
        if (z.x + z.w > src_w) z.w = src_w - z.x;
        if (z.y + z.h > src_h) z.h = src_h - z.y;
        if (u < z.x || v < z.y || u >= z.x + z.w || v >= z.y + z.h) continue;
        if (!omk_di_page_find(shadow, src_w, z, (uint32_t)ink_bg, u, v, &r)) continue; /* another zone may hold it */
        *page = to_panel(r);
        return 1;
    }
    return 0;
}

/* Puts pending provisional ink back over a rectangle just drawn from the shadow (an app frame that is
 * older than the newest ink must not erase it). Nothing pending (always, with the switch off): nothing. */
static void ink_overlay(struct omk_rect p) {
    if (di.n_seg) omk_di_overlay(&di, p);
}

static unsigned long push(struct omk_rect p, enum kind k, int flags) {
    if (p.w <= 0 || p.h <= 0) return 0;
    long long t0 = now_us();
    render(p, k);
    ink_overlay(p);
    long long t1 = now_us();
    int mode = k == KIND_FAST ? opt.fast_mode : k == KIND_PEN || k == KIND_INK ? opt.pen_mode : k == KIND_COLOR ? color_mode : opt.quality_mode;
    int content = k == KIND_COLOR || k == KIND_INK ? OMK_CONTENT_COLOR : OMK_CONTENT_MONO;
    if (k == KIND_COLOR && mode < 3) mode = OMK_MODE_CONTENT; /* modes below 3 drop color */
    trace_mark("omk swap %d %d %d %d mode=%d flags=%d\n", p.x, p.y, p.w, p.h, mode, flags);
    unsigned long token = omk_engine_swap(&eng, p.x, p.y, p.w, p.h, content, mode, flags);
    omk_pp_updated(&pp, now_us());
    if (flags & OMK_FLAG_FULL) stats.full++;
    else if (k == KIND_FAST) stats.fast++;
    else if (k == KIND_PEN || k == KIND_INK) stats.pen++;
    else if (k == KIND_GRAY) stats.gray++;
    else stats.color++;
    long long t2 = now_us();
    if (opt.verbose || token == 0)
        fprintf(stderr, "omarkable-panel: t=%.2f swap %dx%d+%d+%d kind=%s mode=%d content=%d flags=%d "
                        "token=%lu render=%lldus swap=%lldus\n",
                (double)(t0 - t_start) / 1e6, p.w, p.h, p.x, p.y,
                k == KIND_FAST ? "fast" : k == KIND_PEN ? "pen" : k == KIND_INK ? "ink" : k == KIND_GRAY ? "gray" : "color",
                mode, content, flags, token, t1 - t0, t2 - t1);
    return token;
}

/* ---- pen fast path ----
 * The bridge reads the pen's evdev device itself (read-only, never grabbed: libinput in the
 * compositor keeps getting every event). While the pen writes (tip down, or less than
 * --pen-hold-ms since it lifted), small damage rectangles go to the engine at once in the pen
 * waveform (mode 0, black and white, no dithering), the n > 8 bounding box merge is replaced by a
 * merge of nearby rectangles only, and every quality cleanup and the automatic full refresh wait;
 * when the hold ends, the written area gets its normal gray (or color) pass. With --pen-stats (or
 * --verbose) each stroke group logs the time from the evdev event of every ink point to the swap
 * that contained it. While the pen is near the panel or writing, the bridge keeps the flag file
 * $XDG_RUNTIME_DIR/omarkable-pen.active, so the session holds auto-rotation. */
static struct {
    int fd;
    int xmax, ymax;            /* digitizer ranges (KOReader maps them onto the panel unmirrored) */
    int x, y, contact, prox;
    long long t_contact;       /* last report with the tip down (us, CLOCK_MONOTONIC) */
    int was_active;
    int mono;                  /* event times are CLOCK_MONOTONIC (else read times are used) */
    int flag;                  /* the flag file exists */
    long long next_open;       /* retry time for a missing pen device */
    int rubber;                /* the Marker's eraser end is near (BTN_TOOL_RUBBER): never direct ink */
} pen = {-1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};

#define PEN_RING 1024
static struct { long long t; int x, y, done; } pen_ring[PEN_RING];
static int pen_ring_n, pen_ring_head;
#define PEN_LAT_MAX 4096
static long long pen_lat[PEN_LAT_MAX];
static int pen_lat_n, pen_points;
static struct { int points; double p50, p90, max; int missed; } pen_last; /* last stroke group */

/* ---- direct ink, the bridge's side (see "direct ink" above push) ---- */

/* Panel rectangle to output (source) rectangle: the inverse of to_panel. */
static struct omk_rect from_panel(struct omk_rect p) {
    const int W = eng.width, H = eng.height;
    switch (opt.rotate) {
    case 90: return (struct omk_rect){p.y, W - (p.x + p.w), p.h, p.w};
    case 180: return (struct omk_rect){W - (p.x + p.w), H - (p.y + p.h), p.w, p.h};
    case 270: return (struct omk_rect){H - (p.y + p.h), p.x, p.h, p.w};
    default: return p;
    }
}

/* The truth for direct ink: the shadow image at panel pixel (x, y) as the pen path draws it (render's
 * KIND_PEN: black below light gray, else white). */
static uint32_t ink_truth(void *ctx, int x, int y) {
    (void)ctx;
    const int W = eng.width, H = eng.height;
    int u, v;
    switch (opt.rotate) {
    case 90: u = y; v = W - 1 - x; break;
    case 180: u = W - 1 - x; v = H - 1 - y; break;
    case 270: u = H - 1 - y; v = x; break;
    default: u = x; v = y; break;
    }
    uint32_t s = src_pixel(u, v);
    unsigned r = (s >> 16) & 255, g = (s >> 8) & 255, b = s & 255, l = (r * 77 + g * 150 + b * 29) >> 8;
    return l >= 192 ? OMK_DI_WHITE : OMK_DI_BLACK;
}

/* Rectangles the reconcile redrew from the shadow: swapped in the Pen waveform, and marked for their
 * quality pass (a gray page under an erased line gets its grays back once the pen rests). */
static void ink_swap_reconciled(const struct omk_rect *r, int n) {
    for (int i = 0; i < n; i++) {
        omk_engine_swap(&eng, r[i].x, r[i].y, r[i].w, r[i].h, OMK_CONTENT_MONO, opt.pen_mode, 0);
        stats.ink++;
        omk_rf_touch(&rf, from_panel(r[i]), now_us());
        if (opt.verbose)
            fprintf(stderr, "omarkable-panel: ink reconciled %dx%d+%d+%d from the app's frame\n", r[i].w, r[i].h,
                    r[i].x, r[i].y);
    }
}

static void ink_tick(void) {
    /* A held panel (rotation, sleep, the goodbye page) is drawn by nothing: the release's full refresh
     * redraws it from the shadow plus the pending ink, which is reconciled after that. */
    if ((!di.n_seg && !di.tracing) || hold_active) return;
    struct omk_rect out[32];
    ink_swap_reconciled(out, omk_di_tick(&di, now_us(), out, 32));
}

static void ink_flush(void) {
    struct omk_rect out[32];
    ink_swap_reconciled(out, omk_di_flush(&di, out, 32));
}

/* The zones in panel pixels from what the session sent (again after a rotation). */
static void ink_zones_apply(void) {
    struct omk_rect z[OMK_DI_MAX_ZONES] = {{0, 0, 0, 0}};
    int n = 0;
    for (int i = 0; i < ink_nsrc && eng.width > 0; i++) {
        struct omk_rect p = to_panel(ink_src[i]);
        if (p.w > 0 && p.h > 0) z[n++] = p;
    }
    omk_di_set_zones(&di, z, n);
    if (!n && di.n_seg) ink_flush();
}

/* A pen report at a SYN_REPORT (contact 1) or the first one after the lift (contact 0), t = its evdev
 * time. With the switch off this returns at once. */
static void ink_report(int contact, long long t) {
    if (!di.on && !di.stroke) return;
    if (hold_active && contact) return; /* a held panel (rotation, sleep) draws nothing */
    struct omk_rect r;
    int x = (int)((long long)pen.x * eng.width / (pen.xmax + 1)), y = (int)((long long)pen.y * eng.height / (pen.ymax + 1));
    if (!omk_di_pen(&di, x, y, contact, pen.rubber, t, &r)) return;
    omk_engine_swap(&eng, r.x, r.y, r.w, r.h, OMK_CONTENT_MONO, opt.pen_mode, 0);
    stats.ink++;
    long long lat = now_us() - t;
    if (ink_lat_n < (int)(sizeof ink_lat / sizeof ink_lat[0])) ink_lat[ink_lat_n++] = lat;
    if (opt.verbose)
        fprintf(stderr, "omarkable-panel: ink %dx%d+%d+%d mode=%d %lldus after the report\n", r.w, r.h, r.x, r.y,
                opt.pen_mode, lat);
}

static int pen_open(void) {
    if (!opt.pen || pen.fd >= 0) return 0;
    char path[64], name[128];
    for (int i = 0; i < 32 && pen.fd < 0; i++) {
        const char *p = opt.pen_device;
        if (!p) {
            snprintf(path, sizeof path, "/dev/input/event%d", i);
            p = path;
        } else if (i > 0) {
            break;
        }
        int fd = open(p, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        memset(name, 0, sizeof name);
        if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0 ||
            (!opt.pen_device && strcmp(name, "Elan marker input") != 0)) {
            close(fd);
            continue;
        }
        struct input_absinfo ax, ay;
        if (ioctl(fd, EVIOCGABS(ABS_X), &ax) < 0 || ioctl(fd, EVIOCGABS(ABS_Y), &ay) < 0 || ax.maximum <= 0 ||
            ay.maximum <= 0) {
            close(fd);
            continue;
        }
        int clk = CLOCK_MONOTONIC; /* event times comparable with now_us() */
        pen.mono = ioctl(fd, EVIOCSCLOCKID, &clk) == 0;
        pen.fd = fd;
        pen.xmax = ax.maximum;
        pen.ymax = ay.maximum;
        /* the kernel drops a value equal to the last one: start from the current position */
        pen.x = ax.value;
        pen.y = ay.value;
        fprintf(stderr, "omarkable-panel: pen fast path on %s (%s, %dx%d), mode %d, hold %d ms\n", p, name,
                ax.maximum, ay.maximum, opt.pen_mode, opt.pen_hold_ms);
    }
    if (pen.fd < 0 && !pen.next_open) fprintf(stderr, "omarkable-panel: no pen device found; pen fast path waits\n");
    pen.next_open = now_us() + 10000000LL; /* look again in 10 s */
    return 0;
}

static void pen_close(void) {
    if (di.stroke) ink_report(0, now_us()); /* the device went: the stroke ends here */
    if (pen.fd >= 0) close(pen.fd);
    pen.fd = -1;
    pen.contact = pen.prox = pen.rubber = 0;
}

static int pen_active(long long now) {
    return pen.fd >= 0 && (pen.contact || now - pen.t_contact < (long long)opt.pen_hold_ms * 1000);
}

static int cmp_ll(const void *a, const void *b) {
    long long x = *(const long long *)a, y = *(const long long *)b;
    return x < y ? -1 : x > y;
}

/* Ink latency of the stroke group that just ended: evdev event -> swap of the region holding it. */
static void pen_flush_stats(void) {
    if (!pen_points) return;
    int missed = pen_points - pen_lat_n;
    if (pen_lat_n) {
        qsort(pen_lat, (size_t)pen_lat_n, sizeof pen_lat[0], cmp_ll);
        pen_last.points = pen_points;
        pen_last.p50 = pen_lat[pen_lat_n / 2] / 1000.0;
        pen_last.p90 = pen_lat[pen_lat_n * 9 / 10] / 1000.0;
        pen_last.max = pen_lat[pen_lat_n - 1] / 1000.0;
        pen_last.missed = missed;
        if (opt.pen_stats || opt.verbose)
            fprintf(stderr, "omarkable-panel: pen stroke group: %d points, evdev->swap p50 %.1f ms, p90 %.1f ms, "
                            "max %.1f ms, %d not swapped (pen mode %d)\n",
                    pen_points, pen_last.p50, pen_last.p90, pen_last.max, missed, opt.pen_mode);
    }
    /* Direct ink's own figure (the preview): evdev event to its provisional swap. */
    if (ink_lat_n) {
        qsort(ink_lat, (size_t)ink_lat_n, sizeof ink_lat[0], cmp_ll);
        ink_last.points = ink_lat_n;
        ink_last.p50 = ink_lat[ink_lat_n / 2] / 1000.0;
        ink_last.p90 = ink_lat[ink_lat_n * 9 / 10] / 1000.0;
        ink_last.max = ink_lat[ink_lat_n - 1] / 1000.0;
        if (opt.pen_stats || opt.verbose)
            fprintf(stderr, "omarkable-panel: pen stroke group: direct ink %d swaps, evdev->ink swap p50 %.2f ms, "
                            "p90 %.2f ms, max %.2f ms; %lu confirmed, %lu expired, gate %s\n",
                    ink_lat_n, ink_last.p50, ink_last.p90, ink_last.max, di.confirmed, di.expired,
                    di.gate ? "open" : "closed");
    }
    ink_lat_n = 0;
    pen_points = pen_lat_n = 0;
    pen_ring_n = 0;
}

static void pen_read(void) {
    if (pen.fd < 0) return;
    struct input_event ev[64];
    ssize_t n;
    while ((n = read(pen.fd, ev, sizeof ev)) > 0) {
        for (int i = 0; i < (int)(n / (ssize_t)sizeof ev[0]); i++) {
            long long t = pen.mono ? (long long)ev[i].input_event_sec * 1000000LL + ev[i].input_event_usec : now_us();
            if (ev[i].type == EV_KEY && ev[i].code == BTN_TOUCH) {
                if (ev[i].value && !pen.contact && !pen_active(now_us())) pen_flush_stats();
                if (ev[i].value && !pen.contact) power_early("pen-down");
                pen.contact = ev[i].value != 0;
                if (!pen.contact) pen.t_contact = t;
            } else if (ev[i].type == EV_KEY && (ev[i].code == BTN_TOOL_PEN || ev[i].code == BTN_TOOL_RUBBER)) {
                if (ev[i].value && !pen.prox) power_early("pen-near");
                pen.prox = ev[i].value != 0;
                if (ev[i].code == BTN_TOOL_RUBBER) pen.rubber = ev[i].value != 0;
            } else if (ev[i].type == EV_ABS && ev[i].code == ABS_X) {
                pen.x = ev[i].value;
            } else if (ev[i].type == EV_ABS && ev[i].code == ABS_Y) {
                pen.y = ev[i].value;
            } else if (ev[i].type == EV_SYN && ev[i].code == SYN_REPORT && pen.contact) {
                pen.t_contact = t;
                int k = (pen_ring_head + pen_ring_n) % PEN_RING;
                if (pen_ring_n == PEN_RING) pen_ring_head = (pen_ring_head + 1) % PEN_RING;
                else pen_ring_n++;
                pen_ring[k].t = t;
                pen_ring[k].x = (int)((long long)pen.x * eng.width / (pen.xmax + 1));
                pen_ring[k].y = (int)((long long)pen.y * eng.height / (pen.ymax + 1));
                pen_ring[k].done = 0;
                pen_points++;
                ink_report(1, t);
            } else if (ev[i].type == EV_SYN && ev[i].code == SYN_REPORT && di.stroke) {
                ink_report(0, t); /* the lift's report */
            }
        }
    }
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
        fprintf(stderr, "omarkable-panel: pen device gone; pen fast path waits for it\n");
        pen_close();
    }
}

/* Marks the ink points inside the swapped panel rectangle and records their latency. */
static int pen_account(struct omk_rect p, long long t_swap) {
    int hits = 0;
    for (int j = 0; j < pen_ring_n; j++) {
        int k = (pen_ring_head + j) % PEN_RING;
        if (pen_ring[k].done || pen_ring[k].t > t_swap) continue;
        if (pen_ring[k].x < p.x - 4 || pen_ring[k].x >= p.x + p.w + 4 || pen_ring[k].y < p.y - 4 ||
            pen_ring[k].y >= p.y + p.h + 4)
            continue;
        pen_ring[k].done = 1;
        if (pen_lat_n < PEN_LAT_MAX) pen_lat[pen_lat_n++] = t_swap - pen_ring[k].t;
        hits++;
    }
    return hits;
}

/* ---- rectangle helpers ---- */
/* Overlap, not mere adjacency. */
static int touch(struct omk_rect a, struct omk_rect b) {
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}
static struct omk_rect bbox(struct omk_rect a, struct omk_rect b) {
    int x0 = a.x < b.x ? a.x : b.x, y0 = a.y < b.y ? a.y : b.y;
    int x1 = a.x + a.w > b.x + b.w ? a.x + a.w : b.x + b.w;
    int y1 = a.y + a.h > b.y + b.h ? a.y + a.h : b.y + b.h;
    struct omk_rect r = {x0, y0, x1 - x0, y1 - y0};
    return r;
}

/* ---- touch screen: a finger down holds cleanups and the full refresh ----
 * Read passively like the pen (read-only, never grabbed). A finger counts as down while any
 * multitouch slot tracks a contact (or BTN_TOUCH is set), and for TOUCH_HOLD_MS after the lift, so a
 * scroll or a swipe never gets a gray pass or a full-panel flash under it. */
#define TOUCH_HOLD_MS 600
#define TOUCH_SLOTS 16
static struct {
    int fd;
    int slot;
    int down[TOUCH_SLOTS];
    int btn;
    long long t_up;
    long long next_open;
    /* A drag (a scroll, a swipe) as opposed to a tap: a contact that moved more than drag_px digitizer
     * units from where it touched down. Drag frames keep the immediate path (src/settle.h). */
    int x0[TOUCH_SLOTS], y0[TOUCH_SLOTS]; /* where the contact touched down */
    int cx[TOUCH_SLOTS], cy[TOUCH_SLOTS]; /* the slot's last position (the kernel sends only changes) */
    int origin[TOUCH_SLOTS];              /* the contact's start is taken at the end of its first report */
    int drag_px;
    int dragged; /* the current (or last) contact dragged */
} tch = {-1, 0, {0}, 0, 0, 0, {0}, {0}, {0}, {0}, {0}, 40, 0};

static int touch_down(void) {
    if (tch.btn) return 1;
    for (int i = 0; i < TOUCH_SLOTS; i++)
        if (tch.down[i]) return 1;
    return 0;
}

static int touch_active(long long now) {
    return tch.fd >= 0 && (touch_down() || now - tch.t_up < (long long)TOUCH_HOLD_MS * 1000);
}

static void touch_open(void) {
    if (!opt.touch || tch.fd >= 0) return;
    char path[64], name[128];
    for (int i = 0; i < 32 && tch.fd < 0; i++) {
        snprintf(path, sizeof path, "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        memset(name, 0, sizeof name);
        if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0 || strcmp(name, "Elan touch input") != 0) {
            close(fd);
            continue;
        }
        tch.fd = fd;
        memset(tch.down, 0, sizeof tch.down);
        tch.btn = 0;
        struct input_absinfo ax;
        if (ioctl(fd, EVIOCGABS(ABS_MT_POSITION_X), &ax) == 0 && ax.maximum > 400) tch.drag_px = ax.maximum / 100;
        unsigned char keys[KEY_MAX / 8 + 1];
        memset(keys, 0, sizeof keys);
        if (ioctl(fd, EVIOCGKEY(sizeof keys), keys) >= 0) tch.btn = (keys[BTN_TOUCH / 8] >> (BTN_TOUCH % 8)) & 1;
        fprintf(stderr, "omarkable-panel: watching %s (%s): no cleanup or full refresh under a finger\n", path, name);
    }
    tch.next_open = now_us() + 10000000LL;
}

static void touch_close(void) {
    if (tch.fd >= 0) close(tch.fd);
    tch.fd = -1;
}

static void touch_read(void) {
    if (tch.fd < 0) return;
    struct input_event ev[64];
    ssize_t n;
    int was = touch_down();
    while ((n = read(tch.fd, ev, sizeof ev)) > 0) {
        for (int i = 0; i < (int)(n / (ssize_t)sizeof ev[0]); i++) {
            int sl = tch.slot >= 0 && tch.slot < TOUCH_SLOTS ? tch.slot : -1;
            if (ev[i].type == EV_ABS && ev[i].code == ABS_MT_SLOT) tch.slot = ev[i].value;
            else if (ev[i].type == EV_ABS && ev[i].code == ABS_MT_TRACKING_ID && sl >= 0) {
                int down = ev[i].value >= 0;
                if (down && !tch.down[sl]) {
                    if (!touch_down()) tch.dragged = 0; /* a new contact: a tap until it moves */
                    tch.origin[sl] = 1;
                    power_early("finger-down");
                }
                tch.down[sl] = down;
            } else if (ev[i].type == EV_ABS && (ev[i].code == ABS_MT_POSITION_X || ev[i].code == ABS_MT_POSITION_Y) &&
                       sl >= 0 && tch.down[sl]) {
                if (ev[i].code == ABS_MT_POSITION_X) tch.cx[sl] = ev[i].value;
                else tch.cy[sl] = ev[i].value;
            } else if (ev[i].type == EV_KEY && ev[i].code == BTN_TOUCH) tch.btn = ev[i].value != 0;
            else if (ev[i].type == EV_SYN && ev[i].code == SYN_REPORT)
                for (int k = 0; k < TOUCH_SLOTS; k++) {
                    if (!tch.down[k]) continue;
                    if (tch.origin[k]) {
                        tch.x0[k] = tch.cx[k];
                        tch.y0[k] = tch.cy[k];
                        tch.origin[k] = 0;
                    } else if (abs(tch.cx[k] - tch.x0[k]) > tch.drag_px || abs(tch.cy[k] - tch.y0[k]) > tch.drag_px) {
                        tch.dragged = 1;
                    }
                }
        }
    }
    if (was && !touch_down()) tch.t_up = now_us();
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
        fprintf(stderr, "omarkable-panel: touch device gone\n");
        touch_close();
    }
}

/* A finger drags (a scroll, a swipe), or lifted from a drag less than TOUCH_HOLD_MS ago. */
static int touch_drag(long long now) { return tch.dragged && touch_active(now); }

/* ---- keyboards: typing keeps the immediate path, and a key starts the panel's power chip ----
 * Every evdev device with letter keys (the Type Folio, USB and Bluetooth keyboards), read passively
 * like the pen (read-only, never grabbed). Only the time of the last key press is kept, never which
 * key, plus the time of the last page-turning key and of the last typing key (draw-once's page turn by
 * key, src/feat.h). /dev/input is watched with inotify, so a keyboard attached later is found at once. */
#define KEYS_MAX 6
#define KEY_HOLD_MS 400
static struct {
    int fd[KEYS_MAX];
    char node[KEYS_MAX][24];
    int n;
    int ino;
    long long t_key;
    long long t_nav, t_type; /* the last page-turning key, the last typing key (modifiers: neither) */
} kb = {{-1, -1, -1, -1, -1, -1}, {{0}}, 0, -1, 0, 0, 0};

static int bit_set(const unsigned char *bits, int b) { return (bits[b / 8] >> (b % 8)) & 1; }

static void keys_scan(void) {
    if (!opt.keys) return;
    for (int i = 0; i < 32 && kb.n < KEYS_MAX; i++) {
        char path[24];
        snprintf(path, sizeof path, "/dev/input/event%d", i);
        int open_already = 0;
        for (int k = 0; k < kb.n; k++)
            if (!strcmp(kb.node[k], path)) open_already = 1;
        if (open_already) continue;
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        unsigned char keys[KEY_MAX / 8 + 1];
        memset(keys, 0, sizeof keys);
        if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys) < 0 || !bit_set(keys, KEY_A) || !bit_set(keys, KEY_SPACE)) {
            close(fd);
            continue;
        }
        kb.fd[kb.n] = fd;
        snprintf(kb.node[kb.n], sizeof kb.node[0], "%s", path);
        kb.n++;
        char name[128] = {0};
        if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0) name[0] = 0;
        fprintf(stderr, "omarkable-panel: watching %s (%s): typing draws at once\n", path, name);
    }
}

static void keys_drop(int k) {
    close(kb.fd[k]);
    kb.n--;
    kb.fd[k] = kb.fd[kb.n];
    memcpy(kb.node[k], kb.node[kb.n], sizeof kb.node[0]);
    kb.fd[kb.n] = -1;
}

static void keys_open(void) {
    if (!opt.keys) return;
    if (kb.ino < 0) {
        kb.ino = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        if (kb.ino >= 0 && inotify_add_watch(kb.ino, "/dev/input", IN_CREATE | IN_ATTRIB) < 0) {
            close(kb.ino);
            kb.ino = -1;
        }
    }
    keys_scan();
}

static void keys_close(void) {
    while (kb.n) keys_drop(kb.n - 1);
    if (kb.ino >= 0) close(kb.ino);
    kb.ino = -1;
}

static void keys_inotify(void) {
    char buf[1024] __attribute__((aligned(__alignof__(struct inotify_event))));
    int seen = 0;
    while (read(kb.ino, buf, sizeof buf) > 0) seen = 1;
    if (seen) keys_scan();
}

static void keys_read(int k) {
    struct input_event ev[32];
    ssize_t n;
    while ((n = read(kb.fd[k], ev, sizeof ev)) > 0)
        for (int i = 0; i < (int)(n / (ssize_t)sizeof ev[0]); i++)
            if (ev[i].type == EV_KEY && ev[i].value == 1 && ev[i].code < BTN_MISC) {
                kb.t_key = now_us();
                int c = omk_feat_key_class(ev[i].code);
                if (c == OMK_KEY_NAV) kb.t_nav = kb.t_key;
                else if (c == OMK_KEY_TYPE) kb.t_type = kb.t_key;
                power_early("key");
            }
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) keys_drop(k);
}

static int key_recent(long long now) { return kb.t_key && now - kb.t_key < (long long)KEY_HOLD_MS * 1000; }

/* Every key within the key hold turned a page (draw-once: src/feat.h), modifiers aside. */
static int key_nav(long long now) {
    long long hold = (long long)KEY_HOLD_MS * 1000;
    return kb.t_nav && now - kb.t_nav < hold && !(kb.t_type && now - kb.t_type < hold);
}

/* Pen writing or a finger down: no quality pass and no full refresh now. */
static int input_busy(long long now) { return pen_active(now) || touch_active(now); }

/* ---- color zones ---- */
#define isect omk_cz_isect
#define subtract omk_cz_subtract

/* Does the source rectangle hold a pixel with color (not a shade of gray)? The color waveform
 * takes longer than the gray one, so a zone showing only black, white and gray stays gray. */
static int has_chroma(struct omk_rect r) {
    for (int v = r.y; v < r.y + r.h; v++) {
        if (v < 0 || v >= src_h) continue;
        const uint32_t *row = shadow + (size_t)v * (size_t)src_w;
        for (int u = r.x < 0 ? 0 : r.x; u < r.x + r.w && u < src_w; u++) {
            uint32_t s = row[u];
            int R = (s >> 16) & 255, G = (s >> 8) & 255, B = s & 255;
            int mx = R > G ? R : G, mn = R < G ? R : G;
            if (B > mx) mx = B;
            if (B < mn) mn = B;
            if (mx - mn > 24) return 1;
        }
    }
    return 0;
}

#define MAX_PIECES OMK_CZ_MAX_PIECES
/* The parts of r that may be drawn in color (src/colorzone.c) and really hold color; -1 when r broke
 * into too many pieces (the caller splits it). */
static int color_of(struct omk_rect r, struct omk_rect *col) {
    struct omk_rect p[MAX_PIECES];
    int n = omk_cz_pieces(&cz, r, p, MAX_PIECES), nc = 0;
    if (n == MAX_PIECES) return -1;
    for (int i = 0; i < n; i++)
        if (has_chroma(p[i])) col[nc++] = p[i];
    return nc;
}

/* The quality redraw of one source rectangle: in color where color may go and the image holds color,
 * in gray everywhere else. A rectangle that breaks into too many pieces is split in two; a thin strip
 * that still does stays gray. Returns how many swaps it took. */
static int quality_rect(struct omk_rect r, int gray_flags) {
    struct omk_rect col[MAX_PIECES], gray[MAX_PIECES];
    int nc = color_of(r, col), ng = 0, of = 0, swaps = 0;
    if (nc >= 0) ng = omk_cz_minus(r, col, nc, gray, 0, MAX_PIECES, &of);
    if (nc < 0 || of) {
        if (r.h >= 32) {
            struct omk_rect a = {r.x, r.y, r.w, r.h / 2}, b = {r.x, r.y + r.h / 2, r.w, r.h - r.h / 2};
            return quality_rect(a, gray_flags) + quality_rect(b, gray_flags);
        }
        return push(to_panel(r), KIND_GRAY, gray_flags) ? 1 : 0;
    }
    for (int g = 0; g < ng; g++)
        if (push(to_panel(gray[g]), KIND_GRAY, gray_flags)) swaps++;
    for (int c = 0; c < nc; c++)
        if (push(to_panel(col[c]), KIND_COLOR, 0)) swaps++;
    return swaps;
}

/* Does the source rectangle hold color where color may go? Its color needs the color pass even when
 * the change was small: the fast waveform draws black and white only. A damage inside a window that
 * is not a color app never does, whatever the wallpaper behind it. */
static int needs_color(struct omk_rect r) {
    struct omk_rect col[MAX_PIECES];
    if (!omk_cz_any(&cz)) return 0;
    int nc = color_of(r, col);
    return nc != 0; /* -1 (too many pieces): let quality_rect sort it out */
}

/* Pushes the parts of r that hold color in the color mode (the full refresh's second half). */
static void color_push(struct omk_rect r) {
    struct omk_rect col[MAX_PIECES];
    int nc = color_of(r, col);
    if (nc < 0 && r.h >= 32) {
        color_push((struct omk_rect){r.x, r.y, r.w, r.h / 2});
        color_push((struct omk_rect){r.x, r.y + r.h / 2, r.w, r.h - r.h / 2});
        return;
    }
    for (int c = 0; c < nc; c++) push(to_panel(col[c]), KIND_COLOR, 0);
}

/* The pending regions that are due (all = 1: every one): a quality pass where src/refresh.c sees
 * accumulated fast updates or a large change, or where color needs its pass; the others stay as the
 * fast waveform drew them. Returns how many quality passes were drawn. */
static int quality_pass(long long now, int all) {
    struct omk_rect r[OMK_RF_MAX_PENDING];
    int clean[OMK_RF_MAX_PENDING], done = 0;
    rf_sync();
    int n = omk_rf_take_due(&rf, now, input_busy(now), all, r, clean, OMK_RF_MAX_PENDING);
    for (int i = 0; i < n; i++) {
        if (!clean[i] && !needs_color(r[i])) continue;
        quality_rect(r[i], 0);
        omk_rf_cleaned(&rf, r[i]);
        done++;
    }
    return done;
}

/* Lets the engine finish queued updates before the process exits: its shutdown at exit
 * crashed (SIGSEGV) when updates were still in flight. The engine runs some of its work
 * (temperature-mode updates) from Qt timers on the main thread, so keep the Qt event loop
 * turning rather than blocking in sync(). A watchdog ends the process if the engine's own
 * shutdown at exit hangs. */
static void quiesce(void) {
    long long t0 = now_us();
    for (int i = 0; i < 30; i++) {
        omk_engine_pump(&eng);
        usleep(50000);
    }
    /* the launcher SIGKILLs after 5 s; stay well inside that. The watchdog drops the wake lock
     * itself: its _exit skips atexit (src/wakelock.c). */
    omk_wakelock_watchdog(3, "omarkable-panel: engine shutdown took too long; exiting without it\n", 0);
    /* Test hook (docs/bridge.md): a shutdown that never ends, so the watchdog's path can be checked on
     * the tablet. The session starts the bridge with env -i, so it never sees this by accident. */
    if (getenv("OMK_PANEL_TEST_HANG_EXIT"))
        for (;;) pause();
    if (opt.verbose)
        fprintf(stderr, "omarkable-panel: engine drained for %lldms, exiting\n", (now_us() - t0) / 1000);
}

/* Full refresh: the whole panel in gray with the full flag (it flashes and clears ghosting),
 * then the parts of the color zones that hold color in the color mode. */
static void full_refresh(void) {
    struct omk_rect all = {0, 0, eng.width, eng.height};
    push(all, KIND_GRAY, OMK_FLAG_FULL);
    if (omk_cz_any(&cz)) color_push((struct omk_rect){0, 0, src_w, src_h});
    omk_rf_reset(&rf);
    omk_settle_drop(&st); /* drawn with the rest */
    need_full = 0;
    panel_white = shadow && omk_bye_rect_white(shadow, src_w, 0, 0, src_w, src_h);
}

/* The last pen contact or finger touch (us; 0 = none): did the user cause a view change? */
static long long last_input(void) {
    long long t = pen.t_contact;
    long long f = touch_down() ? now_us() : tch.t_up;
    if (f > t) t = f;
    return kb.t_key > t ? kb.t_key : t;
}

static const char *view_method_name(void) {
    static const char *const names[] = {"auto", "ghost", "full", "clean"};
    return names[view_method];
}

/* flash-on-view's flash (src/feat.h): the engine's own ghost removal (ghostControl BlinkNow) over the
 * finished view drawn in gray, our full refresh, or a whole-screen gray pass without the flash. */
static void view_flash(void) {
    int m = view_method == VIEW_AUTO ? (eng.has_ghost ? VIEW_GHOST : VIEW_FULL) : view_method;
    if (opt.verbose) fprintf(stderr, "omarkable-panel: view flash (%s)\n", m == VIEW_GHOST ? "ghost" : m == VIEW_CLEAN ? "clean" : "full");
    if (m == VIEW_GHOST && eng.has_ghost) {
        struct omk_rect all = {0, 0, eng.width, eng.height};
        render(all, KIND_GRAY);
        omk_engine_ghost(&eng, OMK_GHOST_BLINK_NOW);
        omk_pp_updated(&pp, now_us()); /* an update like any swap: no power kick right after it */
        stats.full++;
        if (omk_cz_any(&cz)) color_push((struct omk_rect){0, 0, src_w, src_h});
        omk_rf_reset(&rf);
        panel_white = shadow && omk_bye_rect_white(shadow, src_w, 0, 0, src_w, src_h); /* a flash, as full_refresh */
        omk_settle_drop(&st); /* drawn with the rest */
    } else if (m == VIEW_CLEAN) {
        quality_rect((struct omk_rect){0, 0, src_w, src_h}, 0);
        omk_rf_reset(&rf);
        omk_settle_drop(&st);
        /* no flash: a clean white panel stays one only if the pass drew nothing but white */
        panel_white = panel_white && shadow && omk_bye_rect_white(shadow, src_w, 0, 0, src_w, src_h);
    } else {
        full_refresh();
    }
}

/* ---- tiny 5x7 font for the test pattern ---- */
static const char font_chars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .:-/";
static const uint8_t font[][7] = {
    {14,17,17,31,17,17,17},{30,17,17,30,17,17,30},{14,17,16,16,16,17,14},{30,17,17,17,17,17,30},
    {31,16,16,30,16,16,31},{31,16,16,30,16,16,16},{14,17,16,23,17,17,15},{17,17,17,31,17,17,17},
    {14,4,4,4,4,4,14},{7,2,2,2,2,18,12},{17,18,20,24,20,18,17},{16,16,16,16,16,16,31},
    {17,27,21,21,17,17,17},{17,17,25,21,19,17,17},{14,17,17,17,17,17,14},{30,17,17,30,16,16,16},
    {14,17,17,17,21,18,13},{30,17,17,30,20,18,17},{15,16,16,14,1,1,30},{31,4,4,4,4,4,4},
    {17,17,17,17,17,17,14},{17,17,17,17,17,10,4},{17,17,17,21,21,21,10},{17,17,10,4,10,17,17},
    {17,17,17,10,4,4,4},{31,1,2,4,8,16,31},{14,17,19,21,25,17,14},{4,12,4,4,4,4,14},
    {14,17,1,2,4,8,31},{31,2,4,2,1,17,14},{2,6,10,18,31,2,2},{31,16,30,1,1,17,14},
    {6,8,16,30,17,17,14},{31,1,2,4,8,8,8},{14,17,17,14,17,17,14},{14,17,17,15,1,2,12},
    {0,0,0,0,0,0,0},{0,0,0,0,0,12,12},{0,12,12,0,12,12,0},{0,0,0,31,0,0,0},{0,1,2,4,8,16,0}};

static void fill(int x, int y, int w, int h, uint32_t c) {
    for (int v = y; v < y + h; v++)
        for (int u = x; u < x + w; u++)
            if (u >= 0 && v >= 0 && u < src_w && v < src_h) shadow[(size_t)v * src_w + u] = c;
}

static int text_width(const char *s, int scale) { return (int)strlen(s) * 6 * scale - scale; }

static void text(int x, int y, int scale, const char *s, uint32_t c) {
    for (; *s; s++, x += 6 * scale) {
        const char *p = strchr(font_chars, *s);
        if (!p) continue;
        const uint8_t *g = font[p - font_chars];
        for (int row = 0; row < 7; row++)
            for (int col = 0; col < 5; col++)
                if (g[row] & (16 >> col)) fill(x + col * scale, y + row * scale, scale, scale, c);
    }
}

static int alloc_shadow(int w, int h) {
    uint32_t *n = realloc(shadow, (size_t)w * (size_t)h * 4);
    if (!n) return -1;
    shadow = n;
    src_w = w;
    src_h = h;
    if (omk_rf_resize(&rf, w, h) < 0) return -1;
    rf_sync();
    return 0;
}

/* Frames the display controller scanned out so far: the i.MX LCDIF raises one interrupt
 * per frame, and the engine only sends frames while it drives an update. Counting them
 * around an update shows, without a camera, that the engine really drove the panel. */
static long lcdif_frames(void) {
    FILE *f = fopen("/proc/interrupts", "re");
    if (!f) return -1;
    char line[512];
    long total = -1;
    while (fgets(line, sizeof line, f)) {
        if (!strstr(line, "lcdif")) continue;
        char *p = strchr(line, ':');
        if (!p) continue;
        p++;
        total = 0;
        for (int cpu = 0; cpu < 8; cpu++) {
            char *end;
            long v = strtol(p, &end, 10);
            if (end == p) break;
            total += v;
            p = end;
        }
        break;
    }
    fclose(f);
    return total;
}

/* The whole panel white with one full refresh (the gray quality mode with the full flag, as full_refresh),
 * then waits until the panel has finished it: the engine's sync(), or about 2 s of its events without one.
 * Straight into the engine's framebuffer (B, G, R, 0xFF all 0xFF), so it needs no frame from the compositor
 * and leaves the shadow image alone. */
static void draw_goodbye(const char *why) {
    long long t0 = now_us();
    long f0 = lcdif_frames();
    for (int y = 0; y < eng.height; y++) memset(eng.pixels + (size_t)y * (size_t)eng.stride, 0xFF, (size_t)eng.width * 4);
    unsigned long token = omk_engine_swap(&eng, 0, 0, eng.width, eng.height, OMK_CONTENT_MONO, opt.quality_mode, OMK_FLAG_FULL);
    stats.full++;
    long waited = omk_engine_sync(&eng);
    if (waited < 0)
        for (int i = 0; i < 40; i++) {
            omk_engine_pump(&eng);
            usleep(50000);
        }
    omk_rf_reset(&rf);
    panel_white = 1;
    long f1 = lcdif_frames();
    fprintf(stderr, "omarkable-panel: %s: the panel cleared to white with one full refresh (token %lu, %lld ms, "
                    "%ld display frames)\n", why, token, (now_us() - t0) / 1000, f0 >= 0 && f1 >= 0 ? f1 - f0 : -1L);
}

/* On the way out: the white frame when the system is going down (src/goodbye.h). Asks systemd (at most
 * 1.5 s); a restart of the session, a crash with the system running, or no answer leave the panel as it is. */
static void goodbye_at_exit(void) {
    if (!clear_at_shutdown) return;
    char state[32];
    long long t0 = now_us();
    int q = omk_bye_query(OMK_BYE_SYSTEMCTL, state, sizeof state, 1500);
    int stopping = q == 0 && omk_bye_stopping(state);
    fprintf(stderr, "omarkable-panel: system %s (asked in %lld ms)%s\n", q == 0 ? state : "state unknown",
            (now_us() - t0) / 1000,
            !stopping ? ": the panel keeps its last frame"
            : panel_white ? ": the panel already shows a full-refreshed white page" : ": clearing the panel");
    if (!omk_bye_decide(clear_at_shutdown, stopping, panel_white)) return;
    /* The engine must not hold the shutdown: the same watchdog as quiesce(), with room for the refresh. */
    omk_wakelock_watchdog(10, "omarkable-panel: the white frame at shutdown took too long; exiting without it\n", 0);
    draw_goodbye("system going down");
}

/* Draws the test pattern in compositor (source) coordinates, so it goes through the same
 * rotation and conversion path as the mirror: upright text means --rotate is right. */
static int test_pattern(void) {
    int landscape = opt.rotate == 90 || opt.rotate == 270;
    if (alloc_shadow(landscape ? eng.height : eng.width, landscape ? eng.width : eng.height) < 0)
        return 4;
    fill(0, 0, src_w, src_h, 0xFFFFFFFFu);
    fill(0, 0, src_w, 16, 0xFF000000u);
    fill(0, src_h - 16, src_w, 16, 0xFF000000u);
    fill(0, 0, 16, src_h, 0xFF000000u);
    fill(src_w - 16, 0, 16, src_h, 0xFF000000u);
    /* 16-step gray ramp */
    int step = (src_w - 64) / 16;
    for (int i = 0; i < 16; i++) {
        unsigned l = (unsigned)(i * 255 / 15);
        fill(32 + i * step, 40, step, 160, 0xFF000000u | (l << 16) | (l << 8) | l);
    }
    char line[64];
    const char *t1 = "OMARKABLE PANEL TEST";
    text((src_w - text_width(t1, 14)) / 2, 260, 14, t1, 0xFF000000u);
    snprintf(line, sizeof line, "ROTATE %d  THIS SIDE UP", opt.rotate);
    text((src_w - text_width(line, 8)) / 2, 400, 8, line, 0xFF000000u);
    /* orientation arrow in the top-left corner */
    for (int i = 0; i < 120; i++) fill(60 + 60 - i / 2, 520 + i, i + 1, 1, 0xFF000000u);
    fill(105, 640, 30, 120, 0xFF000000u);
    /* checkerboards: 1, 2, 4, 8 px */
    for (int k = 0; k < 4; k++) {
        int c = 1 << k, x0 = 260 + k * 240, y0 = 540;
        for (int v = 0; v < 200; v++)
            for (int u = 0; u < 200; u++)
                if (((u / c) + (v / c)) & 1) fill(x0 + u, y0 + v, 1, 1, 0xFF000000u);
    }
    /* color bars (gray in gray mode) */
    static const uint32_t bars[6] = {0xFFFF0000u, 0xFF00FF00u, 0xFF0000FFu,
                                     0xFF00FFFFu, 0xFFFF00FFu, 0xFFFFFF00u};
    int bw = (src_w - 64) / 6;
    for (int i = 0; i < 6; i++) fill(32 + i * bw, src_h - 260, bw, 200, bars[i]);

    int temp = omk_engine_temperature(&eng);
    snprintf(line, sizeof line, "%dX%d QT %s TEMP %d", eng.width, eng.height, eng.qt_version, temp);
    for (char *q = line; *q; q++) if (*q >= 'a' && *q <= 'z') *q -= 32;
    text(60, src_h - 340, 6, line, 0xFF000000u);

    printf("panel: %dx%d stride=%ld format=%d qt=%s temperature=%d sync=%s\n", eng.width,
           eng.height, eng.stride, eng.format, eng.qt_version, temp, eng.has_sync ? "yes" : "no");

    struct omk_rect all = {0, 0, eng.width, eng.height};
    long idle0 = lcdif_frames();
    usleep(500000);
    long idle1 = lcdif_frames();
    printf("lcdif frames while idle for 0.5s: %ld\n", idle1 - idle0);
    long f0 = lcdif_frames();
    unsigned long tok = push(all, opt.color ? KIND_COLOR : KIND_GRAY, OMK_FLAG_FULL);
    long waited = omk_engine_sync(&eng);
    printf("full refresh (%s, mode %d, flag full): accepted=%lu sync=%ldus lcdif_frames=%ld\n",
           opt.color ? "color" : "gray", opt.quality_mode, tok, waited, lcdif_frames() - f0);

    /* A fast partial update, then its quality cleanup, measured. */
    struct omk_rect box = {src_w - 420, 520, 300, 300};
    fill(box.x, box.y, box.w, box.h, 0xFF808080u);
    text(box.x + 30, box.y + 120, 6, "FAST", 0xFF000000u);
    struct omk_rect pb = to_panel(box);
    f0 = lcdif_frames();
    tok = push(pb, KIND_FAST, 0);
    waited = omk_engine_sync(&eng);
    printf("fast partial 300x300 (mode %d): accepted=%lu sync=%ldus lcdif_frames=%ld\n", opt.fast_mode,
           tok, waited, lcdif_frames() - f0);
    f0 = lcdif_frames();
    tok = push(pb, opt.color ? KIND_COLOR : KIND_GRAY, 0);
    waited = omk_engine_sync(&eng);
    printf("quality partial 300x300 (mode %d): accepted=%lu sync=%ldus lcdif_frames=%ld\n",
           opt.quality_mode, tok, waited, lcdif_frames() - f0);
    f0 = lcdif_frames();
    usleep(500000);
    printf("lcdif frames while idle for 0.5s after the updates: %ld\n", lcdif_frames() - f0);
    if (opt.test_color) {
        /* The same color bars and a gray box drawn as a partial update in each mode: which
         * mode and content cost what, measured by the engine's own wait and LCDIF frames. */
        struct omk_rect bars_src = {32, src_h - 260, 3 * bw, 200};
        struct omk_rect gray_src = {src_w - 420, 520, 300, 300};
        static const int modes[] = {OMK_MODE_UI, OMK_MODE_CONTENT};
        for (unsigned m = 0; m < sizeof modes / sizeof modes[0]; m++) {
            int keep = color_mode;
            color_mode = modes[m];
            f0 = lcdif_frames();
            push(to_panel(bars_src), KIND_COLOR, 0);
            waited = omk_engine_sync(&eng);
            printf("color bars %dx%d as color (mode %d): sync=%ldus lcdif_frames=%ld chroma=%d\n", bars_src.w,
                   bars_src.h, modes[m], waited, lcdif_frames() - f0, has_chroma(bars_src));
            f0 = lcdif_frames();
            push(to_panel(gray_src), KIND_COLOR, 0);
            waited = omk_engine_sync(&eng);
            printf("gray box 300x300 as color (mode %d): sync=%ldus lcdif_frames=%ld chroma=%d\n", modes[m],
                   waited, lcdif_frames() - f0, has_chroma(gray_src));
            color_mode = keep;
        }
        f0 = lcdif_frames();
        push(to_panel(bars_src), KIND_GRAY, 0);
        waited = omk_engine_sync(&eng);
        printf("color bars as gray (mode %d): sync=%ldus lcdif_frames=%ld\n", opt.quality_mode, waited,
               lcdif_frames() - f0);
    }
    fflush(stdout);
    for (int i = 0; i < opt.hold_s * 10 && !stop_flag; i++) {
        omk_engine_pump(&eng);
        struct pollfd p = {sig_fd, POLLIN, 0};
        if (poll(&p, 1, 100) > 0) read_signals();
    }
    return tok ? 0 : 4;
}

/* ---- mirror ---- */
/* A change of a quarter of the screen or more: a page replaced (draw-once's page turn by key). */
static int page_sized(struct omk_rect r) { return (long long)r.w * r.h * 4 >= (long long)src_w * src_h; }

/* What the settle window held goes to the panel as one fast update (one swap per rectangle; more
 * than 8 become their bounding box, as in take_frame). */
static void settle_flush(void) {
    struct omk_rect r[8];
    int n = omk_settle_take(&st, r, 8);
    for (int i = 0; i < n; i++) {
        struct omk_rect p = to_panel(r[i]);
        if (p.w <= 0 || p.h <= 0) continue;
        /* draw-once (src/feat.h): a settled one-off change goes out once in its final pass; with the
         * switch off (or the same area changing again) the fast pass, as before */
        long long now = now_us();
        struct omk_feat_in in = {0, touch_drag(now), key_recent(now), p.w <= opt.pen_max && p.h <= opt.pen_max, 0,
                                 settle_auto, 0, 0};
        in.nav = in.key && key_nav(now);
        in.page = page_sized(r[i]);
        /* color-ink-final: the app's redraw of the ink just drawn (src/feat.h omk_feat_ink_again) */
        if (omk_feat_ink_again(&ft, r[i], now)) in.color = needs_color(r[i]);
        enum omk_feat_push plan = omk_feat_plan(&ft, &in, r[i], now);
        if (plan == OMK_PUSH_FINAL) {
            quality_rect(r[i], 0);
            omk_rf_cover(&rf, r[i]);
            omk_rf_cleaned(&rf, r[i]);
            continue;
        }
        if (plan == OMK_PUSH_REINK) {
            push(p, KIND_INK, ink_flags);
            omk_rf_cover(&rf, r[i]);
            omk_rf_cleaned(&rf, r[i]);
            continue;
        }
        push(p, KIND_FAST, 0);
        omk_rf_changed(&rf, r[i], now_us());
    }
    if (n) omk_feat_view_frame(&ft, now_us());
}

static void take_frame(const struct omk_frame *f) {
    int resized = 0;
    if (f->width != src_w || f->height != src_h) {
        if (alloc_shadow(f->width, f->height) < 0) { stop_flag = 1; return; }
        resized = 1; /* a new output size (rotation): copy all of it, then one full refresh */
        fprintf(stderr, "omarkable-panel: output is now %dx%d\n", f->width, f->height);
    }
    struct omk_rect rects[OMK_MAX_DAMAGE];
    int n = 0;
    if (f->full || resized) {
        rects[n++] = (struct omk_rect){0, 0, f->width, f->height};
    } else {
        for (int i = 0; i < f->n_damage; i++) {
            struct omk_rect r = f->damage[i];
            if (f->y_invert) r.y = f->height - (r.y + r.h);
            if (r.x < 0) { r.w += r.x; r.x = 0; }
            if (r.y < 0) { r.h += r.y; r.y = 0; }
            if (r.x + r.w > f->width) r.w = f->width - r.x;
            if (r.y + r.h > f->height) r.h = f->height - r.y;
            if (r.w > 0 && r.h > 0) rects[n++] = r;
        }
    }
    /* Each damage rectangle shrinks to what really changed (src/damage.c): screencopy damage can be
     * much wider (the bar reports most of its strip for a clock digit), and redrawing unchanged
     * colored pixels in the fast waveform made them need a color pass, during which the engine
     * starts no other update. A rectangle with no change is dropped. */
    int kept = 0;
    for (int i = 0; i < n; i++) {
        struct omk_rect r = rects[i], t = r;
        int changed = resized || omk_damage_tighten(shadow, src_w, src_h, f->pixels, f->stride, f->y_invert, r, &t);
        for (int v = r.y; v < r.y + r.h; v++) {
            int sv = f->y_invert ? f->height - 1 - v : v;
            uint32_t *dst = shadow + (size_t)v * src_w + r.x;
            const uint8_t *src = f->pixels + (size_t)sv * f->stride + (size_t)r.x * 4;
            memcpy(dst, src, (size_t)r.w * 4);
        }
        if (!changed) continue;
        if (hold_active && !resized) omk_rf_hold_changed(&rf);
        /* Anything but white drawn over a full-refreshed white page: no longer a clean white panel. A held
         * frame is not drawn, so the panel stays as it is (the `goodbye` dry run keeps its white page). */
        if (panel_white && (resized || (!hold_active && !omk_bye_rect_white(shadow, src_w, t.x, t.y, t.w, t.h))))
            panel_white = 0;
        rects[kept++] = t;
    }
    if (opt.verbose && kept != n)
        fprintf(stderr, "omarkable-panel: %d of %d damage rectangles changed nothing\n", n - kept, n);
    n = kept;
    if (resized) need_full = 1;
    if (resized || hold_active) {
        omk_rf_drop_pending(&rf); /* the full refresh at release covers everything */
        if (resized) omk_settle_drop(&st);
        return;
    }
    pen_read();
    int penning = pen_active(now_us());
    ft.ink_mono = eng.swap_abi == 4 && opt.pen_mode < OMK_MODE_UI; /* color-ink-final: see push() */
    /* While the pen writes, merge only rectangles that are close to each other: one bounding box
     * over the ink and, say, the bar's clock would be a near full-screen update. */
    if (n > 8 && penning) {
        for (int merged = 1; merged && n > 1;) {
            merged = 0;
            for (int i = 0; i < n && !merged; i++)
                for (int j = i + 1; j < n && !merged; j++) {
                    struct omk_rect a = rects[i], g = {a.x - 32, a.y - 32, a.w + 64, a.h + 64};
                    if (touch(g, rects[j])) {
                        rects[i] = bbox(rects[i], rects[j]);
                        rects[j] = rects[--n];
                        merged = 1;
                    }
                }
        }
    }
    /* Too many small rectangles cost more in swaps than one bounding box. */
    if (n > 8) {
        struct omk_rect b = rects[0];
        for (int i = 1; i < n; i++) b = bbox(b, rects[i]);
        rects[0] = b;
        n = 1;
    }
    /* One-off changes wait for the compositor to be quiet (src/settle.h); ink, typing and drags,
     * and the fast and quality policies, go at once, after anything held. */
    if (n) {
        long long now = now_us();
        int small = 1;
        for (int i = 0; i < n; i++) {
            struct omk_rect p = to_panel(rects[i]);
            if (p.w > opt.pen_max || p.h > opt.pen_max) small = 0;
        }
        struct omk_settle_in in = {settle_auto, pen.fd >= 0 && pen.contact, penning, small, touch_drag(now),
                                   key_recent(now)};
        if (omk_settle_route(&st, now, &in) == OMK_SETTLE_HOLD) {
            omk_settle_add(&st, rects, n, now);
            omk_feat_view_frame(&ft, now); /* the view is still being drawn */
            return;
        }
    }
    if (st.n) settle_flush();
    /* How each rectangle goes out (src/feat.h): with every switch off the pen waveform for small ink
     * while the pen writes, else fast, each with its cleanup later. One frame time for all of them, so
     * draw-once never takes a frame's own rectangles for an area changing again. */
    long long t_frame = now_us();
    for (int i = 0; i < n; i++) {
        struct omk_rect p = to_panel(rects[i]);
        if (p.w <= 0 || p.h <= 0) continue;
        int small = p.w <= opt.pen_max && p.h <= opt.pen_max;
        /* Interactive: the pen writing, a finger dragging, a key just typed, or by its damage (the same
         * area or the next character changing again within again-ms). */
        struct omk_feat_in in = {penning, touch_drag(t_frame), key_recent(t_frame), small, 0, settle_auto, 0, 0};
        in.nav = in.key && key_nav(t_frame);
        in.page = page_sized(rects[i]);
        if (ft.on[OMK_FEAT_COLOR_INK_FINAL] && ((penning && small) || omk_feat_ink_again(&ft, rects[i], t_frame)))
            in.color = needs_color(rects[i]);
        enum omk_feat_push plan = omk_feat_plan(&ft, &in, rects[i], t_frame);
        if (plan == OMK_PUSH_FINAL) {
            /* draw-once: its final gray or color pass now; it covers older pending fast updates */
            quality_rect(rects[i], 0);
            omk_rf_cover(&rf, rects[i]);
            omk_rf_cleaned(&rf, rects[i]);
            continue;
        }
        if (plan == OMK_PUSH_INK) {
            /* color-ink-final: in color in the pen waveform with the color-ink flag, final at once */
            push(p, KIND_INK, ink_flags);
            if (pen.fd >= 0) pen_account(p, now_us());
            omk_rf_cover(&rf, rects[i]);
            omk_rf_cleaned(&rf, rects[i]);
            continue;
        }
        if (plan == OMK_PUSH_REINK) {
            /* the app redrew the color ink just drawn (Xournal++ 1.3 after each lift): the same ink */
            push(p, KIND_INK, ink_flags);
            omk_rf_cover(&rf, rects[i]);
            omk_rf_cleaned(&rf, rects[i]);
            continue;
        }
        enum kind k = plan == OMK_PUSH_PEN ? KIND_PEN : KIND_FAST;
        push(p, k, 0);
        if (pen.fd >= 0) pen_account(p, now_us());
        omk_rf_changed(&rf, rects[i], now_us());
    }
    if (n) omk_feat_view_frame(&ft, t_frame);
}

/* ---- control FIFO: $XDG_RUNTIME_DIR/omarkable-panel.ctl ----
 * Lets the session (a sway key binding inside the chroot, as the session user) talk to the
 * bridge, which runs as root on the stock side: `echo full > $XDG_RUNTIME_DIR/omarkable-panel.ctl`.
 * Commands, one per line (docs/bridge.md):
 *   full | clean | auto | fast | quality | cycle      refresh now, or the refresh policy
 *   idle-ms N | max-age-ms N | full-after N           cleanup timings (the session's refresh level)
 *   zones none | all | X,Y,W,H ...                    always-color zones in compositor buffer pixels
 *                                                     (the ticked bar, the color apps' windows)
 *   wallpaper none | X,Y,W,H ...                      the wallpaper (at most 4): color where no
 *                                                     cover hides it
 *   covers none | X,Y,W,H ...                         the windows that are not color apps (at most 32);
 *                                                     what a change uncovers gets one color pass
 *   overlay none | X,Y,W,H ...                        the shell's layer surfaces (at most 4), color
 *   color-mode N                                      engine mode for color (default 4, Content)
 *   rotate 0|90|180|270                               compositor image onto the panel
 *   hold [SECS] | release                             draw nothing until release (or SECS, default
 *                                                     5), then one full refresh
 *   goodbye [SECS]                                    the white frame of a shutdown now (a dry run): the
 *                                                     panel white with one full refresh, held SECS
 *                                                     (default 10) or until release, then the desktop
 *   pen on|off | pen-mode N | pen-hold-ms N | pen-max N | pen-stats on|off
 *                                                     the pen fast path at run time
 *   ink on|off | ink-zone none|X,Y,W,H... | ink-width N | ink-confirm-ms N | ink-smooth N | ink-tool pen|other
 *   ink-page none|RRGGBB                              the color around the app's pages: direct ink only
 *                                                     from a page and on it (src/directink.h)
 *                                                     direct ink (developer switch, off by default):
 *                                                     provisional pen ink inside the zones (buffer pixels,
 *                                                     at most 4), replaced by the app's frame
 *   cursor on|off                                     the compositor's cursor in the frames (on only
 *                                                     while a real mouse is connected; src/cursor.h)
 *   batch [MS] | batch end                            our app builds a page: its frames become one
 *                                                     update (default 500, at most 2000; src/settle.h)
 *   settle-ms N | settle-cap-ms N                     the settle window: quiet (50, 0 = off) and cap (200)
 *   power-early on|off                                the panel's power chip up on pen, finger or key
 *                                                     (src/panelpower.h; default on)
 *   trace on|off                                      ftrace markers per swap and input (trace_marker;
 *                                                     tools/bench/pen/swap-trace.sh)
 *   status                                            rewrite omarkable-panel.status now
 *   dump                                              the panel image as omarkable-panel.ppm
 * The bridge rewrites $XDG_RUNTIME_DIR/omarkable-panel.status after every command. */
static int ctl_fd = -1;
static char ctl_path[512];
static char rt_dir[512];
static uid_t rt_uid;
static gid_t rt_gid;

static void open_control(void) {
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !*rt) return;
    struct stat st;
    if (stat(rt, &st) < 0 || !S_ISDIR(st.st_mode)) return;
    snprintf(rt_dir, sizeof rt_dir, "%s", rt);
    rt_uid = st.st_uid;
    rt_gid = st.st_gid;
    snprintf(ctl_path, sizeof ctl_path, "%s/omarkable-panel.ctl", rt);
    unlink(ctl_path);
    if (mkfifo(ctl_path, 0600) < 0) {
        fprintf(stderr, "omarkable-panel: control fifo %s: %s\n", ctl_path, strerror(errno));
        ctl_path[0] = 0;
        return;
    }
    if (chown(ctl_path, st.st_uid, st.st_gid) < 0) { /* the session user owns the runtime dir */ }
    ctl_fd = open(ctl_path, O_RDWR | O_NONBLOCK | O_CLOEXEC); /* RDWR: never sees EOF */
    if (ctl_fd < 0) {
        unlink(ctl_path);
        ctl_path[0] = 0;
    }
}

static void close_control(void) {
    if (ctl_fd >= 0) close(ctl_fd);
    if (ctl_path[0]) unlink(ctl_path);
    ctl_fd = -1;
}

/* Writes NAME in the runtime dir for the session user: a new file renamed over the old one
 * (rename never follows a symlink planted there), owned by the runtime dir's owner. */
static FILE *rt_create(const char *name, char *tmp, size_t tmplen) {
    if (!rt_dir[0]) return NULL;
    snprintf(tmp, tmplen, "%s/.%s.%d", rt_dir, name, (int)getpid());
    unlink(tmp);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0) return NULL;
    if (fchown(fd, rt_uid, rt_gid) < 0) { /* best effort */ }
    FILE *f = fdopen(fd, "w");
    if (!f) close(fd);
    return f;
}

static void rt_commit(FILE *f, const char *tmp, const char *name) {
    char path[600];
    int bad = ferror(f);
    if (fclose(f) != 0 || bad) { unlink(tmp); return; }
    snprintf(path, sizeof path, "%s/%s", rt_dir, name);
    if (rename(tmp, path) < 0) unlink(tmp);
}

static const char *policy_name(enum policy p) {
    return p == POLICY_AUTO ? "auto" : p == POLICY_FAST ? "fast" : "quality";
}

static void write_status(enum policy policy) {
    char tmp[600];
    FILE *f = rt_create("omarkable-panel.status", tmp, sizeof tmp);
    if (!f) return;
    fprintf(f, "version=%s\nrotate=%d\nsource=%dx%d\npolicy=%s\nidle_ms=%d\nmax_age_ms=%d\nfull_after=%d\n",
            VERSION, opt.rotate, src_w, src_h, policy_name(policy), opt.idle_ms, opt.max_age_ms,
            opt.full_after);
    fprintf(f, "color_mode=%d\nzones=%d\n", color_mode, cz.n_zones);
    for (int z = 0; z < cz.n_zones; z++)
        fprintf(f, "zone%d=%d,%d,%d,%d\n", z, cz.zones[z].x, cz.zones[z].y, cz.zones[z].w, cz.zones[z].h);
    fprintf(f, "wallpaper=%d\n", cz.n_wall);
    for (int z = 0; z < cz.n_wall; z++)
        fprintf(f, "wallpaper%d=%d,%d,%d,%d\n", z, cz.wall[z].x, cz.wall[z].y, cz.wall[z].w, cz.wall[z].h);
    fprintf(f, "covers=%d\n", cz.n_covers);
    fprintf(f, "overlay=%d\n", cz.n_overlay);
    for (int o = 0; o < cz.n_overlay; o++)
        fprintf(f, "overlay%d=%d,%d,%d,%d\n", o, cz.overlay[o].x, cz.overlay[o].y, cz.overlay[o].w, cz.overlay[o].h);
    stats_written = stats.fast + stats.gray + stats.color + stats.full + stats.pen + stats.ink;
    fprintf(f, "hold=%d\nupdates_fast=%lu\nupdates_gray=%lu\nupdates_color=%lu\nupdates_full=%lu\n"
               "partial_since_full=%d\nlcdif_frames=%ld\n",
            hold_active, stats.fast, stats.gray, stats.color, stats.full, omk_rf_load(&rf), lcdif_frames());
    fprintf(f, "cursor=%s\n", cursor.on ? "on" : "off");
    fprintf(f, "clean_after=%d\ntouch=%s\ntouch_active=%d\n", opt.clean_after,
            !opt.touch ? "off" : tch.fd >= 0 ? "on" : "absent", touch_active(now_us()));
    fprintf(f, "pen=%s\npen_mode=%d\npen_hold_ms=%d\npen_max=%d\npen_active=%d\nupdates_pen=%lu\n",
            !opt.pen ? "off" : pen.fd >= 0 ? "on" : "absent", opt.pen_mode, opt.pen_hold_ms, opt.pen_max,
            pen_active(now_us()), stats.pen);
    char fw[128];
    omk_feat_words(&ft, fw, sizeof fw);
    fprintf(f, "features=%s\nview_flash=%s\nghost_control=%s\nink_flags=%d\nupdates_final=%lu\n"
               "updates_color_ink=%lu\nviews=%lu\nviews_ignored=%lu\nviews_dropped=%lu\nview_flashes=%lu\n"
               "updates_color_again=%lu\nupdates_final_nav=%lu\n",
            fw, view_method_name(), eng.has_ghost ? "yes" : "no", ink_flags, ft.final_pushes, ft.ink_pushes, ft.views,
            ft.views_ignored, ft.views_dropped, ft.view_flashes, ft.ink_again, ft.nav_finals);
    fprintf(f, "settle_ms=%d\nsettle_cap_ms=%d\nsettle_frames=%lu\nsettle_updates=%lu\nbatches=%lu\nbatch=%d\n",
            st.quiet_ms, st.cap_ms, st.frames, st.updates, st.batches, omk_settle_batching(&st, now_us()));
    fprintf(f, "power_early=%s\npower_kicks=%lu\npower_errors=%lu\nkeyboards=%d\nnice=%d\n",
            !pp.path[0] ? "absent" : pp.enabled ? "on" : "off", pp.kicks, pp.errors, kb.n, getpriority(PRIO_PROCESS, 0));
    if (pen_last.points)
        fprintf(f, "pen_last=%d,%.1f,%.1f,%.1f,%d\n", pen_last.points, pen_last.p50, pen_last.p90, pen_last.max,
                pen_last.missed);
    fprintf(f, "ink=%s\nink_zones=%d\n", di.on ? "on" : "off", di.n_zones);
    for (int z = 0; z < di.n_zones; z++)
        fprintf(f, "ink_zone%d=%d,%d,%d,%d\n", z, di.zones[z].x, di.zones[z].y, di.zones[z].w, di.zones[z].h);
    fprintf(f, "ink_gate=%s\nink_tool=%s\nink_width=%d\nink_smooth=%d\nink_confirm_ms=%d\nupdates_ink=%lu\n"
               "ink_segments=%lu\nink_confirmed=%lu\nink_expired=%lu\nink_reconciled=%lu\n",
            di.gate ? "open" : "closed", di.tool_ok ? "pen" : "other", di.width, di.smooth, di.confirm_ms, stats.ink,
            di.segments, di.confirmed, di.expired, di.reconciled);
    if (ink_last.points)
        fprintf(f, "ink_last=%d,%.2f,%.2f,%.2f\n", ink_last.points, ink_last.p50, ink_last.p90, ink_last.max);
    rt_commit(f, tmp, "omarkable-panel.status");
}

/* The engine framebuffer (what the panel shows, portrait 1620x2160) as a binary PPM. */
static void dump_panel(void) {
    char tmp[600];
    FILE *f = rt_create("omarkable-panel.ppm", tmp, sizeof tmp);
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", eng.width, eng.height);
    unsigned char *line = malloc((size_t)eng.width * 3);
    if (!line) { fclose(f); unlink(tmp); return; }
    for (int y = 0; y < eng.height; y++) {
        const uint32_t *row = (const uint32_t *)(eng.pixels + (size_t)y * (size_t)eng.stride);
        for (int x = 0; x < eng.width; x++) {
            line[x * 3] = (row[x] >> 16) & 255;
            line[x * 3 + 1] = (row[x] >> 8) & 255;
            line[x * 3 + 2] = row[x] & 255;
        }
        fwrite(line, 3, (size_t)eng.width, f);
    }
    free(line);
    rt_commit(f, tmp, "omarkable-panel.ppm");
}

static void set_policy(enum policy *policy, enum policy p) {
    *policy = p;
    fprintf(stderr, "omarkable-panel: policy %s\n", policy_name(p));
}

static int parse_int(const char *s, int lo, int hi, int *out) {
    char *end;
    long v = strtol(s, &end, 10);
    while (*end == ' ' || *end == '\t' || *end == '\r') end++;
    if (end == s || *end || v < lo || v > hi) return -1;
    *out = (int)v;
    return 0;
}

/* Appends to out (from index nr) the parts of the zones a[] not covered by any zone of b[] that
 * hold color; returns the new count. */
static int zone_diff(const struct omk_rect *a, int na, const struct omk_rect *b, int nb, struct omk_rect *out, int nr) {
    struct omk_rect src = {0, 0, src_w, src_h};
    for (int z = 0; z < na; z++) {
        struct omk_rect parts[MAX_PIECES];
        int np = 1;
        parts[0] = isect(src, a[z]);
        for (int o = 0; o < nb && np > 0; o++) {
            struct omk_rect next[MAX_PIECES];
            int nn = 0;
            for (int k = 0; k < np; k++) {
                struct omk_rect cut[4];
                int c = subtract(parts[k], b[o], cut);
                for (int j = 0; j < c && nn < MAX_PIECES; j++) next[nn++] = cut[j];
            }
            memcpy(parts, next, sizeof(struct omk_rect) * (size_t)nn);
            np = nn;
        }
        for (int k = 0; k < np && nr < MAX_PIECES; k++)
            if (parts[k].w > 0 && parts[k].h > 0 && has_chroma(parts[k])) out[nr++] = parts[k];
    }
    return nr;
}

/* Parses "none", "all" (when allowed) or up to max "X,Y,W,H" words; -1 on a bad word. */
static int parse_zones(char *args, struct omk_rect *nz, int max, int allow_all) {
    int n = 0;
    if (!strcmp(args, "none") || !*args) return 0;
    if (allow_all && !strcmp(args, "all")) {
        nz[0] = (struct omk_rect){0, 0, 1 << 20, 1 << 20};
        return 1;
    }
    for (char *tok = strtok(args, " \t"); tok; tok = strtok(NULL, " \t")) {
        struct omk_rect r;
        if (n == max || sscanf(tok, "%d,%d,%d,%d", &r.x, &r.y, &r.w, &r.h) != 4 || r.w <= 0 || r.h <= 0 ||
            r.x < -100000 || r.y < -100000 || r.w > 1 << 20 || r.h > 1 << 20) {
            fprintf(stderr, "omarkable-panel: bad zones: %.60s\n", tok);
            return -1;
        }
        nz[n++] = r;
    }
    return n;
}

/* After a set of color rectangles changed from old[] to now[]: redraw only what changes, the old
 * set's parts outside the new one (color may turn gray) and the new set's parts outside the old one
 * (gray may turn color), where they hold color. quality_rect applies the new sets. */
static void redraw_zone_change(const struct omk_rect *old, int nold, const struct omk_rect *now, int nnow,
                               const char *what) {
    struct omk_rect redraw[MAX_PIECES];
    int nr = 0;
    nr = zone_diff(old, nold, now, nnow, redraw, nr);
    nr = zone_diff(now, nnow, old, nold, redraw, nr);
    fprintf(stderr, "omarkable-panel: %d %s zone%s, %d region%s to redraw\n", nnow, what, nnow == 1 ? "" : "s", nr,
            nr == 1 ? "" : "s");
    if (hold_active && nr) omk_rf_hold_changed(&rf); /* drawn by the full refresh at release */
    if (shadow && !hold_active)
        for (int k = 0; k < nr; k++) {
            quality_rect(redraw[k], 0);
            omk_rf_cleaned(&rf, redraw[k]);
        }
}

/* Replaces one set of rectangles (n of them, -1 = a bad command) and redraws what changes. */
static void set_rects(struct omk_rect *set, int *nset, const struct omk_rect *nz, int n, const char *what) {
    if (n < 0) return;
    struct omk_rect old[MAX_PIECES];
    int nold = *nset;
    memcpy(old, set, sizeof(struct omk_rect) * (size_t)nold);
    memcpy(set, nz, sizeof(struct omk_rect) * (size_t)n);
    *nset = n;
    redraw_zone_change(old, nold, set, n, what);
}

static void set_zones(char *args) {
    struct omk_rect nz[OMK_CZ_MAX_ZONES];
    set_rects(cz.zones, &cz.n_zones, nz, parse_zones(args, nz, OMK_CZ_MAX_ZONES, 1), "color");
}

static void set_wallpaper(char *args) {
    struct omk_rect nz[OMK_CZ_MAX_WALL];
    set_rects(cz.wall, &cz.n_wall, nz, parse_zones(args, nz, OMK_CZ_MAX_WALL, 0), "wallpaper");
}

static void set_overlay(char *args) {
    struct omk_rect no[OMK_CZ_MAX_OVERLAY];
    set_rects(cz.overlay, &cz.n_overlay, no, parse_zones(args, no, OMK_CZ_MAX_OVERLAY, 0), "overlay");
}

/* The windows that are not color apps moved, opened or closed: nothing is redrawn for them (a window's
 * own damage draws it), but what they no longer hide gets one quality pass where it may hold color
 * (src/colorzone.c omk_cz_uncovered), merged with the damage the compositor sent there, so a photo a
 * closed window uncovered comes back in color and never stays gray. */
static void set_covers(char *args) {
    struct omk_rect nc[OMK_CZ_MAX_COVERS], old[OMK_CZ_MAX_COVERS], un[MAX_PIECES];
    int n = parse_zones(args, nc, OMK_CZ_MAX_COVERS, 0), nold = cz.n_covers, nu = 0, marked = 0;
    if (n < 0) return;
    memcpy(old, cz.covers, sizeof(struct omk_rect) * (size_t)nold);
    memcpy(cz.covers, nc, sizeof(struct omk_rect) * (size_t)n);
    cz.n_covers = n;
    if (shadow && !hold_active && omk_cz_any(&cz)) {
        nu = omk_cz_uncovered(&cz, old, nold, un, MAX_PIECES);
        for (int k = 0; k < nu; k++)
            if (has_chroma(un[k])) {
                omk_rf_touch(&rf, un[k], now_us());
                marked++;
            }
    }
    if (opt.verbose || marked)
        fprintf(stderr, "omarkable-panel: %d cover%s, %d uncovered region%s for a color pass\n", n, n == 1 ? "" : "s",
                marked, marked == 1 ? "" : "s");
}

/* $XDG_RUNTIME_DIR/omarkable-pen.active exists while the pen is near the panel or writing: the
 * session's rotation helper (omarkable-display) holds auto-rotation while it is there. */
static void pen_flag(int near) {
    if (near == pen.flag || !rt_dir[0]) return;
    char path[600];
    snprintf(path, sizeof path, "%s/omarkable-pen.active", rt_dir);
    if (near) {
        char tmp[600];
        FILE *f = rt_create("omarkable-pen.active", tmp, sizeof tmp);
        if (!f) return;
        fprintf(f, "1\n");
        rt_commit(f, tmp, "omarkable-pen.active");
    } else {
        unlink(path);
    }
    pen.flag = near;
}

static void begin_hold(int secs) {
    if (!hold_active) omk_rf_hold(&rf);
    hold_active = 1;
    hold_until = now_us() + (long long)secs * 1000000LL; /* monotonic: a suspend does not count */
}

static void end_hold(void) {
    if (!hold_active) return;
    hold_active = 0;
    /* A full refresh only when the image changed while held (a rotation sets need_full itself): a
     * sleep the system refused, or a wake to the same screen, flashes nothing. */
    if (omk_rf_release(&rf)) need_full = 1;
    /* After the `goodbye` dry run the panel shows white, not the shadow image: redraw it all. */
    if (goodbye_shown) need_full = 1;
    goodbye_shown = 0;
}

static void control_line(char *line, enum policy *policy) {
    while (*line == ' ' || *line == '\t') line++;
    char *end = line + strlen(line);
    while (end > line && (end[-1] == ' ' || end[-1] == '\t' || end[-1] == '\r')) *--end = 0;
    if (!*line) return;
    char *args = line;
    while (*args && *args != ' ' && *args != '\t') args++;
    if (*args) *args++ = 0;
    while (*args == ' ' || *args == '\t') args++;
    int v;
    if (!strcmp(line, "full")) full_flag = 1;
    else if (!strcmp(line, "clean")) quality_pass(now_us(), 1);
    else if (!strcmp(line, "cycle")) set_policy(policy, (enum policy)((*policy + 1) % 3));
    else if (!strcmp(line, "auto")) set_policy(policy, POLICY_AUTO);
    else if (!strcmp(line, "fast")) set_policy(policy, POLICY_FAST);
    else if (!strcmp(line, "quality")) set_policy(policy, POLICY_QUALITY);
    else if (!strcmp(line, "idle-ms") && !parse_int(args, 0, 600000, &v)) opt.idle_ms = v;
    else if (!strcmp(line, "max-age-ms") && !parse_int(args, 0, 3600000, &v)) opt.max_age_ms = v;
    else if (!strcmp(line, "full-after") && !parse_int(args, 0, 100000, &v)) opt.full_after = v;
    else if (!strcmp(line, "clean-after") && !parse_int(args, 1, 1000, &v)) opt.clean_after = v;
    else if (!strcmp(line, "color-mode") && !parse_int(args, 0, 5, &v)) color_mode = v;
    else if (!strcmp(line, "zones")) set_zones(args);
    else if (!strcmp(line, "overlay")) set_overlay(args);
    else if (!strcmp(line, "wallpaper")) set_wallpaper(args);
    else if (!strcmp(line, "covers")) set_covers(args);
    else if (!strcmp(line, "rotate") && !parse_int(args, 0, 270, &v) && v % 90 == 0) {
        if (v != opt.rotate) {
            ink_flush(); /* pending ink was drawn for the old rotation; the full refresh redraws it all */
            opt.rotate = v;
            need_full = 1;
            ink_zones_apply();
        }
    }
    else if (!strcmp(line, "hold")) begin_hold(*args && !parse_int(args, 1, 3600, &v) ? v : 5);
    else if (!strcmp(line, "release")) end_hold();
    else if (!strcmp(line, "goodbye")) {
        /* A dry run of the white frame at shutdown while the desktop runs: drawn now, held SECS (default
         * 10) or until `release`, then the desktop again with a full refresh. */
        int secs = *args && !parse_int(args, 1, 600, &v) ? v : 10;
        draw_goodbye("goodbye (control)");
        goodbye_shown = 1;
        begin_hold(secs);
    }
    else if (!strcmp(line, "dump")) dump_panel();
    else if (!strcmp(line, "pen") && (!strcmp(args, "on") || !strcmp(args, "off"))) {
        opt.pen = !strcmp(args, "on");
        if (!opt.pen) pen_close();
        pen.next_open = 0;
    }
    else if (!strcmp(line, "pen-mode") && !parse_int(args, 0, 5, &v)) opt.pen_mode = v;
    else if (!strcmp(line, "pen-hold-ms") && !parse_int(args, 0, 60000, &v)) opt.pen_hold_ms = v;
    else if (!strcmp(line, "pen-max") && !parse_int(args, 0, 4096, &v)) opt.pen_max = v;
    else if (!strcmp(line, "pen-stats") && (!strcmp(args, "on") || !strcmp(args, "off"))) opt.pen_stats = !strcmp(args, "on");
    else if (!strcmp(line, "cursor") && omk_cursor_parse(args) >= 0) omk_cursor_set(&cursor, omk_cursor_parse(args));
    else if (!strcmp(line, "feature")) {
        /* the developer switches (src/feat.h): feature NAME on|off */
        char *val = args;
        while (*val && *val != ' ' && *val != '\t') val++;
        if (*val) *val++ = 0;
        while (*val == ' ' || *val == '\t') val++;
        if ((strcmp(val, "on") && strcmp(val, "off")) || omk_feat_set(&ft, args, !strcmp(val, "on")) < 0) {
            fprintf(stderr, "omarkable-panel: unknown feature or value: %.40s %.10s\n", args, val);
            return;
        }
        if (val > args) val[-1] = ' '; /* the log line below shows NAME VALUE */
    }
    else if (!strcmp(line, "view")) {
        /* the session saw a view change (a window opened or closed, a workspace switch) */
        if (omk_feat_view(&ft, now_us(), last_input()) && opt.verbose)
            fprintf(stderr, "omarkable-panel: view change %.40s: flash once it is drawn\n", args);
        return; /* frequent: no log line */
    }
    else if (!strcmp(line, "view-flash") && (!strcmp(args, "auto") || !strcmp(args, "ghost") || !strcmp(args, "full") || !strcmp(args, "clean")))
        view_method = !strcmp(args, "auto") ? VIEW_AUTO : !strcmp(args, "ghost") ? VIEW_GHOST : !strcmp(args, "full") ? VIEW_FULL : VIEW_CLEAN;
    else if (!strcmp(line, "ink-flags") && !parse_int(args, 0, 255, &v)) ink_flags = v;
    else if (!strcmp(line, "batch")) {
        /* Our apps around a page build (src/settle.h): `batch [MS]` (default 500), `batch end`. */
        if (!strcmp(args, "end")) omk_settle_batch(&st, 0, now_us());
        else if (!*args) omk_settle_batch(&st, 500, now_us());
        else if (!parse_int(args, 1, 2000, &v)) omk_settle_batch(&st, v, now_us());
        else { fprintf(stderr, "omarkable-panel: batch: MS 1 to 2000 or end, not %.40s\n", args); return; }
        return; /* sent around every page build: not logged */
    }
    else if (!strcmp(line, "settle-ms") && !parse_int(args, 0, 1000, &v)) st.quiet_ms = v;
    else if (!strcmp(line, "settle-cap-ms") && !parse_int(args, 0, 2000, &v)) st.cap_ms = v;
    else if (!strcmp(line, "power-early") && (!strcmp(args, "on") || !strcmp(args, "off"))) pp.enabled = !strcmp(args, "on");
    else if (!strcmp(line, "trace") && (!strcmp(args, "on") || !strcmp(args, "off"))) trace_set(!strcmp(args, "on"));
    else if (!strcmp(line, "ink") && (!strcmp(args, "on") || !strcmp(args, "off"))) {
        di.on = !strcmp(args, "on");
        if (!di.on) ink_flush(); /* nothing provisional stays on the panel */
    }
    else if (!strcmp(line, "ink-zone")) {
        struct omk_rect z[OMK_DI_MAX_ZONES];
        int n = omk_di_parse_rects(args, z, OMK_DI_MAX_ZONES);
        if (n < 0) { fprintf(stderr, "omarkable-panel: bad ink-zone: %.80s\n", args); return; }
        memcpy(ink_src, z, sizeof z[0] * (size_t)n);
        ink_nsrc = n;
        ink_zones_apply();
    }
    else if (!strcmp(line, "ink-page")) {
        char *end = NULL;
        long bg = strtol(args, &end, 16);
        if (!strcmp(args, "none")) ink_bg = -1;
        else if (end && end != args && !*end && strlen(args) == 6 && bg >= 0) ink_bg = bg;
        else { fprintf(stderr, "omarkable-panel: bad ink-page: %.80s\n", args); return; }
        omk_di_set_page(&di, ink_bg < 0 ? NULL : ink_page, NULL);
    }
    else if (!strcmp(line, "ink-width") && !parse_int(args, 1, 8, &v)) di.width = v;
    else if (!strcmp(line, "ink-confirm-ms") && !parse_int(args, 50, 2000, &v)) di.confirm_ms = v;
    else if (!strcmp(line, "ink-smooth") && !parse_int(args, 0, 90, &v)) di.smooth = v;
    else if (!strcmp(line, "ink-tool") && (!strcmp(args, "pen") || !strcmp(args, "other"))) di.tool_ok = !strcmp(args, "pen");
    else if (!strcmp(line, "status")) { /* written below */ }
    else { fprintf(stderr, "omarkable-panel: unknown control command: %.40s %.40s\n", line, args); return; }
    if (strcmp(line, "status") && strcmp(line, "dump") && strcmp(line, "full") && strcmp(line, "clean"))
        fprintf(stderr, "omarkable-panel: control: %s%s%.80s\n", line, *args ? " " : "", args);
}

static void read_control(enum policy *policy) {
    static char buf[4096];
    static size_t len;
    ssize_t n = read(ctl_fd, buf + len, sizeof buf - 1 - len);
    if (n <= 0) return;
    len += (size_t)n;
    buf[len] = 0;
    char *start = buf, *nl;
    while ((nl = strchr(start, '\n'))) {
        *nl = 0;
        control_line(start, policy);
        start = nl + 1;
    }
    len = strlen(start);
    if (len == sizeof buf - 1) len = 0; /* an endless line: drop it */
    memmove(buf, start, len);
    write_status(*policy);
}

static int mirror_loop(void);

static int mirror(void) {
    open_control();
    pen_open();
    touch_open();
    keys_open();
    int rc = mirror_loop();
    pen_flag(0);
    pen_close();
    touch_close();
    keys_close();
    trace_set(0);
    close_control();
    return rc;
}

/* Asks for the next frame, with the cursor overlaid while a mouse is connected, and whole (no wait
 * for damage) right after the cursor came or went (src/cursor.h). */
static int capture(struct omk_wl *w, int want_damage) {
    int overlay, with_damage;
    omk_cursor_next(&cursor, want_damage, &overlay, &with_damage);
    return omk_wl_capture(w, with_damage, overlay);
}

static int mirror_loop(void) {
    int err = 0;
    struct omk_wl *w = omk_wl_connect(opt.output, opt.verbose, &err);
    if (!w) return err;
    enum policy policy = POLICY_AUTO;
    int first = 1;
    long long last_change = 0;
    omk_di_set_fb(&di, (uint32_t *)eng.pixels, eng.stride / 4, eng.width, eng.height, ink_truth, NULL);
    if (capture(w, 0) < 0) return 7;
    while (!stop_flag) {
        struct omk_frame f;
        int r = omk_wl_dispatch(w, &f);
        if (r == -2) {
            fprintf(stderr, "omarkable-panel: compositor connection lost\n");
            return 7;
        }
        if (r == -1) {
            if (opt.verbose) fprintf(stderr, "omarkable-panel: capture failed, retrying\n");
            usleep(200000);
            if (capture(w, !first) < 0) return 7;
            continue;
        }
        if (r == 1) {
            long long t0 = now_us();
            omk_cursor_frame(&cursor);
            if (first) {
                /* Clean start: the whole image in quality mode with a full refresh. */
                if (alloc_shadow(f.width, f.height) < 0) return 4;
                for (int v = 0; v < f.height; v++) {
                    int sv = f.y_invert ? f.height - 1 - v : v;
                    memcpy(shadow + (size_t)v * src_w, f.pixels + (size_t)sv * f.stride, (size_t)f.width * 4);
                }
                fprintf(stderr, "omarkable-panel: mirroring %dx%d, rotate %d, fast mode %d, quality mode %d%s\n",
                        f.width, f.height, opt.rotate, opt.fast_mode, opt.quality_mode,
                        opt.color ? ", color" : "");
                full_refresh();
                first = 0;
                write_status(policy);
            } else if (hold_active) {
                take_frame(&f);
            } else if (policy == POLICY_QUALITY) {
                settle_auto = 0;
                take_frame(&f);
                quality_pass(now_us(), 1);
            } else {
                settle_auto = policy == POLICY_AUTO;
                take_frame(&f);
                if (policy == POLICY_FAST) omk_rf_drop_pending(&rf);
            }
            ink_tick(); /* the app's frame may confirm provisional ink */
            last_change = now_us();
            if (opt.verbose)
                fprintf(stderr, "omarkable-panel: frame damage=%d full=%d handled in %lldus\n",
                        f.n_damage, f.full, last_change - t0);
            if (capture(w, 1) < 0) return 7;
            continue;
        }

        int timeout = 250;
        if (opt.pen && pen.fd < 0 && now_us() >= pen.next_open) pen_open();
        if (opt.touch && tch.fd < 0 && now_us() >= tch.next_open) touch_open();
        rf_sync();
        int penning = pen_active(now_us()), busy = input_busy(now_us());
        /* While the pen writes or a finger is down, cleanups wait (src/refresh.c takes none), so
         * their deadlines do not count: wake up when the hold ends instead. */
        int due = hold_active || busy ? -1 : omk_rf_next_ms(&rf, now_us());
        if (due >= 0 && due < timeout) timeout = due;
        int sdue = hold_active ? -1 : omk_settle_next_ms(&st, now_us());
        if (sdue >= 0 && sdue < timeout) timeout = sdue;
        if (penning && !pen.contact) {
            long long left = (long long)opt.pen_hold_ms * 1000 - (now_us() - pen.t_contact);
            int t = left <= 0 ? 0 : (int)(left / 1000) + 1;
            if (t < timeout) timeout = t;
        }
        if (tch.fd >= 0 && !touch_down() && touch_active(now_us())) {
            long long left = (long long)TOUCH_HOLD_MS * 1000 - (now_us() - tch.t_up);
            int t = left <= 0 ? 0 : (int)(left / 1000) + 1;
            if (t < timeout) timeout = t;
        }
        /* -1 unless flash-on-view waits for a view; under a pen or finger the flash waits, and the input's own
         * hold timers wake the loop (a 0 here would spin until the view is dropped) */
        int view_due = busy ? -1 : omk_feat_view_next_ms(&ft, now_us());
        if (view_due >= 0 && view_due < timeout) timeout = view_due;
        int ink_due = omk_di_next_ms(&di, now_us());
        if (ink_due >= 0 && ink_due < timeout) timeout = ink_due;
        if (omk_feat_idle_full_ok(&ft) && rf.full_after > 0 && rf.load >= rf.full_after && !rf.n_pending && !busy) {
            long long left = 2LL * opt.idle_ms * 1000 - (now_us() - last_change);
            int t = left <= 0 ? 0 : (int)(left / 1000) + 1;
            if (t < timeout) timeout = t;
        }
        struct pollfd p[6 + KEYS_MAX] = {{omk_wl_fd(w), POLLIN, 0}, {sig_fd, POLLIN, 0}, {ctl_fd, POLLIN, 0},
                                         {pen.fd, POLLIN, 0}, {tch.fd, POLLIN, 0}, {kb.ino, POLLIN, 0}};
        int nk = kb.n;
        for (int k = 0; k < nk; k++) p[6 + k] = (struct pollfd){kb.fd[k], POLLIN, 0};
        int pr = poll(p, (nfds_t)(6 + nk), timeout); /* poll ignores negative fds */
        if (pr > 0 && (p[3].revents & (POLLIN | POLLERR | POLLHUP))) pen_read();
        ink_tick();
        if (pr > 0 && (p[4].revents & (POLLIN | POLLERR | POLLHUP))) touch_read();
        /* backwards: keys_read may drop a keyboard (the last one moves into its place) */
        for (int k = nk - 1; pr > 0 && k >= 0; k--)
            if (p[6 + k].revents & (POLLIN | POLLERR | POLLHUP)) keys_read(k);
        if (pr > 0 && (p[5].revents & POLLIN)) keys_inotify();
        int pen_now = pen_active(now_us());
        int pen_ended = pen.was_active && !pen_now;
        if (pen_ended) pen_flush_stats();
        pen.was_active = pen_now;
        pen_flag(pen.fd >= 0 && (pen.prox || pen_now));
        if (pr < 0 && errno != EINTR) return 7;
        if (pr > 0 && (p[1].revents & POLLIN)) read_signals();
        if (pr > 0 && (p[0].revents & (POLLERR | POLLHUP)) && !(p[0].revents & POLLIN)) {
            fprintf(stderr, "omarkable-panel: compositor connection lost\n");
            return 7;
        }
        omk_engine_pump(&eng);
        if (cycle_flag) {
            cycle_flag = 0;
            set_policy(&policy, (enum policy)((policy + 1) % 3));
        }
        if (ctl_fd >= 0 && pr > 0 && (p[2].revents & POLLIN)) read_control(&policy);
        /* The cursor came or went: the pending capture asked with the old setting and may wait for
         * damage a long time, so drop it and take one whole frame now. Tightened against the shadow
         * image, it redraws just the cursor's rectangle (when it goes: nothing stays on the panel). */
        if (cursor.restart) {
            omk_wl_cancel(w);
            omk_cursor_restarted(&cursor);
            if (capture(w, !first) < 0) return 7;
        }
        if (hold_active && now_us() >= hold_until) {
            fprintf(stderr, "omarkable-panel: hold expired, releasing\n");
            end_hold();
        }
        if (hold_active) continue;
        if ((full_flag || need_full) && !first) {
            full_flag = 0;
            full_refresh();
            write_status(policy);
        }
        /* A one-off change is complete (quiet, capped, or its batch ended): one panel update. */
        if (omk_settle_due(&st, now_us())) settle_flush();
        /* The pen hold just ended: the written area gets its quality (or color) pass now, not an idle
         * period later, so ink in a color zone turns to its color about pen-hold-ms after the lift. */
        if (pen_ended && rf.n_pending) quality_pass(now_us(), 1);
        else if (rf.n_pending) quality_pass(now_us(), 0);
        int busy_now = input_busy(now_us());
        /* Keep the status file's counters current once the screen settles (no pending cleanup). */
        if (!rf.n_pending && !busy_now && stats.fast + stats.gray + stats.color + stats.full + stats.pen + stats.ink != stats_written)
            write_status(policy);
        /* Accumulated ghosting: a full refresh once the size-weighted partial updates reach full_after,
         * only when the whole screen has been quiet for two idle periods (never mid-typing) and no pen
         * or finger is down. */
        /* flash-on-view: the full refresh shortly after a view change the user caused (src/feat.h) */
        if (omk_feat_view_due(&ft, now_us(), busy_now)) {
            view_flash();
            omk_feat_view_done(&ft, now_us());
            write_status(policy);
        }
        /* ... and with it on, never at an idle moment */
        if (omk_feat_idle_full_ok(&ft) && omk_rf_full_due(&rf, now_us(), last_change, busy_now)) {
            if (opt.verbose)
                fprintf(stderr, "omarkable-panel: full refresh after a ghost load of %d\n", omk_rf_load(&rf));
            full_refresh();
        }
    }
    return 0;
}

static void usage(FILE *o) {
    fprintf(o,
            "omarkable-panel %s: mirror a wlroots compositor onto the reMarkable Paper Pro panel\n"
            "usage: omarkable-panel [options]\n"
            "  --probe            load and initialize the engine, print geometry, draw nothing\n"
            "  --test-pattern     draw a test pattern (no compositor needed), then exit\n"
            "  --hold N           with --test-pattern: keep running N seconds afterwards (default 3)\n"
            "  --rotate N         0, 90, 180, 270: compositor image onto the portrait panel (default 90)\n"
            "  --fast-mode N      engine screen mode for changes (default 2)\n"
            "  --quality-mode N   engine screen mode for the idle pass (default 3)\n"
            "  --idle-ms N        quality cleanup of a region N ms after its last change (default 1000)\n"
            "  --max-age-ms N     ... or N ms after its first change, even while typing goes on (default 4000)\n"
            "  --full-after N     full refresh once the size-weighted partial updates reach N, when idle\n"
            "                     (default 300, 0 = off; an update of 1/20 of the screen or more counts 1)\n"
            "  --clean-after N    a small change gets its quality pass once its spot changed N times\n"
            "                     (default 3; large changes always get it)\n"
            "  --threshold        fast updates thresholded instead of dithered\n"
            "  --color            start with the whole screen as one color zone (the session's\n"
            "                     `zones` command changes it later)\n"
            "  --color-mode N     engine screen mode for color regions (default 4)\n"
            "  --test-color       with --test-pattern: also time color and gray boxes per mode\n"
            "  --output NAME      compositor output to mirror (default: the first)\n"
            "  --vendor DIR       vendor runtime dir (default $OMK_VENDOR_DIR or /home/root/omarkable/vendor)\n"
            "  --verbose          log every update\n"
            "  --pen-device PATH  pen evdev device for the pen fast path (default: find \"Elan marker input\")\n"
            "  --pen-mode N       engine screen mode for ink while the pen writes (default 0, Pen)\n"
            "  --pen-hold-ms N    the pen counts as writing N ms after its last contact (default 1000)\n"
            "  --pen-max N        damage up to N panel pixels per side takes the pen path (default 640)\n"
            "  --pen-stats        log ink latency (evdev event to swap) per stroke group\n"
            "  --no-pen           no pen fast path\n"
            "  --no-touch         do not watch the touch screen (a finger down holds cleanups and the full\n"
            "                     refresh)\n"
            "  --fixed-waveforms  the engine's fixed waveforms for UI and Content instead of its automatic\n"
            "                     ones (sets EPFB_NO_AUTO_WF=1 for the engine; docs/bridge.md)\n"
            "  --clear-at-shutdown  on exit while the system goes down (systemctl is-system-running says\n"
            "                     stopping: power off, reboot, the power key's long press), the whole panel\n"
            "                     white with one full refresh, waited for; a session restart keeps the frame\n"
            "  --shutdown-check   print the system state and what --clear-at-shutdown would do now, then exit\n"
            "  --nice N           the bridge's nice level, -20 to 19 (default -5: the ink and typing path\n"
            "                     ahead of background work; 0 leaves it as started)\n"
            "  --no-keys          do not watch keyboards (typing then waits for the settle window)\n"
            "signals: SIGTERM/SIGINT exit 0, SIGUSR1 full refresh, SIGUSR2 cycle policy auto/fast/quality\n"
            "control: echo CMD > $XDG_RUNTIME_DIR/omarkable-panel.ctl, CMD one of full, clean, auto, fast,\n"
            "  quality, cycle, idle-ms N, max-age-ms N, full-after N, clean-after N, zones none|all|X,Y,W,H...,\n"
            "  wallpaper none|X,Y,W,H..., covers none|X,Y,W,H..., overlay none|X,Y,W,H..., color-mode N,\n"
            "  rotate N, hold [SECS], release, goodbye [SECS], status, dump, pen on|off, pen-mode N, pen-hold-ms N, pen-max N,\n"
            "  pen-stats on|off, batch [MS]|end, settle-ms N, settle-cap-ms N, power-early on|off, trace on|off,\n"
            "  ink on|off, ink-zone none|X,Y,W,H..., ink-width N, ink-confirm-ms N, ink-smooth N, ink-tool pen|other\n"
            "  (docs/bridge.md)\n",
            VERSION);
}

int main(int argc, char **argv) {
    omk_feat_init(&ft);
    static const struct option longopts[] = {
        {"probe", no_argument, 0, 'p'},         {"test-pattern", no_argument, 0, 't'},
        {"hold", required_argument, 0, 'H'},    {"rotate", required_argument, 0, 'r'},
        {"fast-mode", required_argument, 0, 'f'}, {"quality-mode", required_argument, 0, 'q'},
        {"idle-ms", required_argument, 0, 'i'}, {"full-after", required_argument, 0, 'F'},
        {"max-age-ms", required_argument, 0, 'A'},
        {"threshold", no_argument, 0, 'T'},     {"color", no_argument, 0, 'c'},
        {"color-mode", required_argument, 0, 'C'}, {"test-color", no_argument, 0, 'X'},
        {"output", required_argument, 0, 'o'},  {"vendor", required_argument, 0, 'V'},
        {"verbose", no_argument, 0, 'v'},       {"help", no_argument, 0, 'h'},
        {"version", no_argument, 0, 'n'},       {"pen-device", required_argument, 0, 'P'},
        {"pen-mode", required_argument, 0, 'M'}, {"pen-hold-ms", required_argument, 0, 'D'},
        {"pen-max", required_argument, 0, 'x'},  {"pen-stats", no_argument, 0, 'S'},
        {"no-pen", no_argument, 0, 'N'},         {"clean-after", required_argument, 0, 'K'},
        {"no-touch", no_argument, 0, 'U'},        {"fixed-waveforms", no_argument, 0, 'W'},
        {"clear-at-shutdown", no_argument, 0, 'Z'}, {"shutdown-check", no_argument, 0, 'Y'},
        {"nice", required_argument, 0, 'e'},       {"no-keys", no_argument, 0, 'k'},
        {0, 0, 0, 0}};
    int probe = 0, pattern = 0, shutdown_check = 0, c;
    omk_di_init(&di); /* direct ink: off until the session says `ink on` */
    while ((c = getopt_long(argc, argv, "", longopts, NULL)) != -1) {
        switch (c) {
        case 'p': probe = 1; break;
        case 't': pattern = 1; break;
        case 'H': opt.hold_s = atoi(optarg); break;
        case 'r': opt.rotate = atoi(optarg); break;
        case 'f': opt.fast_mode = atoi(optarg); break;
        case 'q': opt.quality_mode = atoi(optarg); break;
        case 'i': opt.idle_ms = atoi(optarg); break;
        case 'F': opt.full_after = atoi(optarg); break;
        case 'A': opt.max_age_ms = atoi(optarg); break;
        case 'T': opt.threshold = 1; break;
        case 'c': opt.color = 1; break;
        case 'C': color_mode = atoi(optarg); break;
        case 'X': opt.test_color = 1; break;
        case 'o': opt.output = optarg; break;
        case 'V': opt.vendor = optarg; break;
        case 'v': opt.verbose = 1; break;
        case 'P': opt.pen_device = optarg; break;
        case 'M': opt.pen_mode = atoi(optarg); break;
        case 'D': opt.pen_hold_ms = atoi(optarg); break;
        case 'x': opt.pen_max = atoi(optarg); break;
        case 'S': opt.pen_stats = 1; break;
        case 'N': opt.pen = 0; break;
        case 'K': opt.clean_after = atoi(optarg); break;
        case 'U': opt.touch = 0; break;
        case 'W': setenv("EPFB_NO_AUTO_WF", "1", 1); break; /* read once by the engine, before the first swap */
        case 'Z': clear_at_shutdown = 1; break;
        case 'Y': shutdown_check = 1; break;
        case 'e': opt.nice = atoi(optarg); break;
        case 'k': opt.keys = 0; break;
        case 'h': usage(stdout); return 0;
        case 'n': printf("omarkable-panel %s\n", VERSION); return 0;
        default: usage(stderr); return 2;
        }
    }
    if (optind < argc || (opt.rotate != 0 && opt.rotate != 90 && opt.rotate != 180 && opt.rotate != 270) ||
        opt.fast_mode < 0 || opt.fast_mode > 5 || opt.quality_mode < 0 || opt.quality_mode > 5 ||
        opt.idle_ms < 0 || opt.max_age_ms < 0 || opt.full_after < 0 || opt.hold_s < 0 || color_mode < 0 ||
        color_mode > 5 || opt.pen_mode < 0 || opt.pen_mode > 5 || opt.pen_hold_ms < 0 || opt.pen_max < 0 ||
        opt.clean_after < 1 || opt.nice < -20 || opt.nice > 19) {
        usage(stderr);
        return 2;
    }
    if (shutdown_check) {
        /* What the bridge would decide if it ended now (no engine, nothing drawn): docs/bridge.md. */
        char state[32];
        int q = omk_bye_query(OMK_BYE_SYSTEMCTL, state, sizeof state, 1500);
        int stopping = q == 0 && omk_bye_stopping(state);
        printf("system: %s\nat exit with --clear-at-shutdown: %s\n", q == 0 ? state : "unknown",
               omk_bye_decide(1, stopping, 0) ? "the panel is cleared to white (one full refresh)"
                                              : "the panel keeps its last frame");
        return 0;
    }
    if (opt.color) set_zones((char[]){"all"});
    if (!opt.vendor) opt.vendor = getenv("OMK_VENDOR_DIR");
    if (!opt.vendor) opt.vendor = "/home/root/omarkable/vendor";

    t_start = now_us();
    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGHUP);
    sigaddset(&mask, SIGUSR1);
    sigaddset(&mask, SIGUSR2);
    sigprocmask(SIG_BLOCK, &mask, NULL); /* before any thread exists */
    sig_fd = signalfd(-1, &mask, SFD_NONBLOCK | SFD_CLOEXEC);
    if (sig_fd < 0) {
        perror("omarkable-panel: signalfd");
        return 2;
    }
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stderr, NULL, _IOLBF, 0);
    setvbuf(stdout, NULL, _IOLBF, 0); /* the engine logs to stdout; keep it if we _exit */

    int xp = xochitl_pid();
    if (xp) {
        fprintf(stderr, "omarkable-panel: xochitl is running (pid %d); stop it first, two display "
                        "engines on one panel crash the tablet\n", xp);
        return 4;
    }
    /* Dropped at every exit the bridge sees: a normal one (atexit), the shutdown watchdog, a crash. */
    omk_wakelock_init("/sys/power", "omarkable-panel");
    omk_settle_init(&st);
    if (omk_pp_init(&pp, G2194_DIR))
        fprintf(stderr, "omarkable-panel: panel power-up on pen, finger and key (%s)\n", pp.path);
    /* The ink and typing path ahead of background work (docs/pen.md, priorities): the bridge runs as
     * root, so it can raise itself; the plugin's own engine threads set their priority themselves. */
    if (opt.nice && setpriority(PRIO_PROCESS, 0, opt.nice) != 0 && opt.verbose)
        fprintf(stderr, "omarkable-panel: nice %d: %s\n", opt.nice, strerror(errno));
    omk_wakelock_take();
    atexit(omk_wakelock_release);
    omk_wakelock_guard_crashes();

    int rc = omk_engine_open(&eng, opt.vendor, opt.verbose || probe);
    if (rc) return rc;
    if (probe) {
        printf("panel: %dx%d stride=%ld format=%d qt=%s engine=%s swap_abi=%d sync=%s temperature=%d\n",
               eng.width, eng.height, eng.stride, eng.format, eng.qt_version, eng.library, eng.swap_abi,
               eng.has_sync ? "yes" : "no", omk_engine_temperature(&eng));
        return 0;
    }
    if (pattern) rc = test_pattern();
    else {
        rc = mirror();
        goodbye_at_exit(); /* the system going down: the panel white (--clear-at-shutdown) */
    }
    quiesce();
    return rc;
}
