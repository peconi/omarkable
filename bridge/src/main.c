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
#include "goodbye.h"
#include "refresh.h"
#include "wakelock.h"
#include "wl.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/signalfd.h>
#include <sys/stat.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define VERSION "0.5.3"

enum policy { POLICY_AUTO, POLICY_FAST, POLICY_QUALITY };
enum kind { KIND_FAST, KIND_GRAY, KIND_COLOR, KIND_PEN };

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
} opt = {90, OMK_MODE_ANIMATION, OMK_MODE_UI, 1000, 4000, 0, 0, 300, 0, 3, 0, NULL, NULL,
         1, NULL, OMK_MODE_PEN, 1000, 640, 0, 3, 1};

/* Pending quality passes, the ghost map and the ghost load (src/refresh.c). */
static struct omk_rf rf;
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
static int hold_active;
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

static struct { unsigned long fast, gray, color, full, pen; } stats;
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
            if (k == KIND_COLOR) { row[x] = 0xFF000000u | (s & 0x00FFFFFFu); continue; }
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

static unsigned long push(struct omk_rect p, enum kind k, int flags) {
    if (p.w <= 0 || p.h <= 0) return 0;
    long long t0 = now_us();
    render(p, k);
    long long t1 = now_us();
    int mode = k == KIND_FAST ? opt.fast_mode : k == KIND_PEN ? opt.pen_mode : k == KIND_COLOR ? color_mode : opt.quality_mode;
    int content = k == KIND_COLOR ? OMK_CONTENT_COLOR : OMK_CONTENT_MONO;
    if (k == KIND_COLOR && mode < 3) mode = OMK_MODE_CONTENT; /* modes below 3 drop color */
    unsigned long token = omk_engine_swap(&eng, p.x, p.y, p.w, p.h, content, mode, flags);
    if (flags & OMK_FLAG_FULL) stats.full++;
    else if (k == KIND_FAST) stats.fast++;
    else if (k == KIND_PEN) stats.pen++;
    else if (k == KIND_GRAY) stats.gray++;
    else stats.color++;
    long long t2 = now_us();
    if (opt.verbose || token == 0)
        fprintf(stderr, "omarkable-panel: t=%.2f swap %dx%d+%d+%d kind=%s mode=%d content=%d flags=%d "
                        "token=%lu render=%lldus swap=%lldus\n",
                (double)(t0 - t_start) / 1e6, p.w, p.h, p.x, p.y,
                k == KIND_FAST ? "fast" : k == KIND_PEN ? "pen" : k == KIND_GRAY ? "gray" : "color",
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
} pen = {-1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0};

#define PEN_RING 1024
static struct { long long t; int x, y, done; } pen_ring[PEN_RING];
static int pen_ring_n, pen_ring_head;
#define PEN_LAT_MAX 4096
static long long pen_lat[PEN_LAT_MAX];
static int pen_lat_n, pen_points;
static struct { int points; double p50, p90, max; int missed; } pen_last; /* last stroke group */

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
    if (pen.fd >= 0) close(pen.fd);
    pen.fd = -1;
    pen.contact = pen.prox = 0;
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
                pen.contact = ev[i].value != 0;
                if (!pen.contact) pen.t_contact = t;
            } else if (ev[i].type == EV_KEY && (ev[i].code == BTN_TOOL_PEN || ev[i].code == BTN_TOOL_RUBBER)) {
                pen.prox = ev[i].value != 0;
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
} tch = {-1, 0, {0}, 0, 0, 0};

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
            if (ev[i].type == EV_ABS && ev[i].code == ABS_MT_SLOT) tch.slot = ev[i].value;
            else if (ev[i].type == EV_ABS && ev[i].code == ABS_MT_TRACKING_ID && tch.slot >= 0 && tch.slot < TOUCH_SLOTS)
                tch.down[tch.slot] = ev[i].value >= 0;
            else if (ev[i].type == EV_KEY && ev[i].code == BTN_TOUCH) tch.btn = ev[i].value != 0;
        }
    }
    if (was && !touch_down()) tch.t_up = now_us();
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
        fprintf(stderr, "omarkable-panel: touch device gone\n");
        touch_close();
    }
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
    need_full = 0;
    panel_white = shadow && omk_bye_rect_white(shadow, src_w, 0, 0, src_w, src_h);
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
        return;
    }
    pen_read();
    int penning = pen_active(now_us());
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
    for (int i = 0; i < n; i++) {
        struct omk_rect p = to_panel(rects[i]);
        if (p.w <= 0 || p.h <= 0) continue;
        enum kind k = penning && p.w <= opt.pen_max && p.h <= opt.pen_max ? KIND_PEN : KIND_FAST;
        push(p, k, 0);
        if (pen.fd >= 0) pen_account(p, now_us());
        omk_rf_changed(&rf, rects[i], now_us());
    }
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
 *   cursor on|off                                     the compositor's cursor in the frames (on only
 *                                                     while a real mouse is connected; src/cursor.h)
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
    stats_written = stats.fast + stats.gray + stats.color + stats.full + stats.pen;
    fprintf(f, "hold=%d\nupdates_fast=%lu\nupdates_gray=%lu\nupdates_color=%lu\nupdates_full=%lu\n"
               "partial_since_full=%d\nlcdif_frames=%ld\n",
            hold_active, stats.fast, stats.gray, stats.color, stats.full, omk_rf_load(&rf), lcdif_frames());
    fprintf(f, "cursor=%s\n", cursor.on ? "on" : "off");
    fprintf(f, "clean_after=%d\ntouch=%s\ntouch_active=%d\n", opt.clean_after,
            !opt.touch ? "off" : tch.fd >= 0 ? "on" : "absent", touch_active(now_us()));
    fprintf(f, "pen=%s\npen_mode=%d\npen_hold_ms=%d\npen_max=%d\npen_active=%d\nupdates_pen=%lu\n",
            !opt.pen ? "off" : pen.fd >= 0 ? "on" : "absent", opt.pen_mode, opt.pen_hold_ms, opt.pen_max,
            pen_active(now_us()), stats.pen);
    if (pen_last.points)
        fprintf(f, "pen_last=%d,%.1f,%.1f,%.1f,%d\n", pen_last.points, pen_last.p50, pen_last.p90, pen_last.max,
                pen_last.missed);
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
        if (v != opt.rotate) { opt.rotate = v; need_full = 1; }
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
    int rc = mirror_loop();
    pen_flag(0);
    pen_close();
    touch_close();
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
                take_frame(&f);
                quality_pass(now_us(), 1);
            } else {
                take_frame(&f);
                if (policy == POLICY_FAST) omk_rf_drop_pending(&rf);
            }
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
        if (rf.full_after > 0 && rf.load >= rf.full_after && !rf.n_pending && !busy) {
            long long left = 2LL * opt.idle_ms * 1000 - (now_us() - last_change);
            int t = left <= 0 ? 0 : (int)(left / 1000) + 1;
            if (t < timeout) timeout = t;
        }
        struct pollfd p[5] = {{omk_wl_fd(w), POLLIN, 0}, {sig_fd, POLLIN, 0}, {ctl_fd, POLLIN, 0}, {pen.fd, POLLIN, 0},
                              {tch.fd, POLLIN, 0}};
        int pr = poll(p, 5, timeout); /* poll ignores negative fds */
        if (pr > 0 && (p[3].revents & (POLLIN | POLLERR | POLLHUP))) pen_read();
        if (pr > 0 && (p[4].revents & (POLLIN | POLLERR | POLLHUP))) touch_read();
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
        /* The pen hold just ended: the written area gets its quality (or color) pass now, not an idle
         * period later, so ink in a color zone turns to its color about pen-hold-ms after the lift. */
        if (pen_ended && rf.n_pending) quality_pass(now_us(), 1);
        else if (rf.n_pending) quality_pass(now_us(), 0);
        int busy_now = input_busy(now_us());
        /* Keep the status file's counters current once the screen settles (no pending cleanup). */
        if (!rf.n_pending && !busy_now && stats.fast + stats.gray + stats.color + stats.full + stats.pen != stats_written)
            write_status(policy);
        /* Accumulated ghosting: a full refresh once the size-weighted partial updates reach full_after,
         * only when the whole screen has been quiet for two idle periods (never mid-typing) and no pen
         * or finger is down. */
        if (omk_rf_full_due(&rf, now_us(), last_change, busy_now)) {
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
            "signals: SIGTERM/SIGINT exit 0, SIGUSR1 full refresh, SIGUSR2 cycle policy auto/fast/quality\n"
            "control: echo CMD > $XDG_RUNTIME_DIR/omarkable-panel.ctl, CMD one of full, clean, auto, fast,\n"
            "  quality, cycle, idle-ms N, max-age-ms N, full-after N, clean-after N, zones none|all|X,Y,W,H...,\n"
            "  wallpaper none|X,Y,W,H..., covers none|X,Y,W,H..., overlay none|X,Y,W,H..., color-mode N,\n"
            "  rotate N, hold [SECS], release, goodbye [SECS], status, dump, pen on|off, pen-mode N, pen-hold-ms N, pen-max N,\n"
            "  pen-stats on|off (docs/bridge.md)\n",
            VERSION);
}

int main(int argc, char **argv) {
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
        {0, 0, 0, 0}};
    int probe = 0, pattern = 0, shutdown_check = 0, c;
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
        case 'h': usage(stdout); return 0;
        case 'n': printf("omarkable-panel %s\n", VERSION); return 0;
        default: usage(stderr); return 2;
        }
    }
    if (optind < argc || (opt.rotate != 0 && opt.rotate != 90 && opt.rotate != 180 && opt.rotate != 270) ||
        opt.fast_mode < 0 || opt.fast_mode > 5 || opt.quality_mode < 0 || opt.quality_mode > 5 ||
        opt.idle_ms < 0 || opt.max_age_ms < 0 || opt.full_after < 0 || opt.hold_s < 0 || color_mode < 0 ||
        color_mode > 5 || opt.pen_mode < 0 || opt.pen_mode > 5 || opt.pen_hold_ms < 0 || opt.pen_max < 0 ||
        opt.clean_after < 1) {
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
