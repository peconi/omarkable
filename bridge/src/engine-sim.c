/* omarkable-panel: a simulated display engine for the session simulator (tools/sim, docs/simulator.md).
 * SPDX-License-Identifier: MIT
 *
 * Built only by `make sim` (bridge/Makefile), never by bridge/build.sh: the tablet's binary in
 * bridge/dist/ keeps engine.c and reMarkable's libqsgepaper. This file implements engine.h on its
 * own, with no code, data or library of reMarkable's: it gives main.c a 1620x2160 RGB32 framebuffer,
 * and every swapBuffers call turns the swapped rectangle into "panel states" the way docs/bridge.md
 * describes the real engine (black and white in the Pen, Mono and Animation modes; in UI and Content,
 * per 16x16 tile, four gray levels, or the panel's color states where a tile holds a color pixel),
 * with a little ghosting after fast updates that a quality pass or a full refresh clears. It writes:
 *
 *   DIR/panel.png       the panel as it would look (paper white, soft black, muted color), turned to
 *                       the output's orientation (the bridge's rotation from its status file), written
 *                       about 0.3 s after the last update (at most 2 s while updates go on)
 *   DIR/panel.json      counters: updates, simulated LCDIF frames, when the image was written
 *   DIR/updates.log     one line per update: time, rectangle, mode, flags, color tiles, simulated
 *                       waveform time and LCDIF frames (from the measurements in docs/bridge.md)
 *   DIR/interrupts      a /proc/interrupts look-alike with one imx-lcdif-crtc.0 line counting the
 *                       simulated frames; the simulator binds it over /proc/interrupts in its root, so
 *                       the session's panel-ready check and frame-counting tests work unchanged
 *
 * DIR is $OMK_SIM_DIR, else /var/lib/omarkable/sim (the session starts the bridge with env -i).
 * DIR/engine.conf may hold "ghost=0" (no ghosting) and "glass=raw" (pure black, white and primaries).
 * All of it is an approximation for development and regression screenshots, not the panel. */
#define _GNU_SOURCE
#include "engine.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#define PW 1620
#define PH 2160
#define STRIDE 6528
#define DEFAULT_DIR "/var/lib/omarkable/sim"

/* Panel states: 0..3 gray (black, dark gray, light gray, white), then the color states. */
enum { ST_BLACK = 0, ST_DARK = 1, ST_LIGHT = 2, ST_WHITE = 3, ST_BLUE = 4, ST_RED = 5, ST_GREEN = 6, ST_YELLOW = 7 };

/* How each state looks: e-ink white is a light warm gray, black a soft black, the colors muted. */
static const uint8_t glass_rgb[8][3] = {{34, 34, 34},  {98, 98, 96},  {164, 164, 159}, {230, 230, 224},
                                        {46, 76, 146}, {170, 56, 50}, {66, 126, 76},   {216, 186, 62}};
static const uint8_t raw_rgb[8][3] = {{0, 0, 0},   {85, 85, 85}, {170, 170, 170}, {255, 255, 255},
                                      {0, 0, 255}, {255, 0, 0},  {0, 160, 0},     {255, 255, 0}};
/* The source colors the color states stand for (the nearest wins, after ordered dithering). */
static const int color_ideal[6][4] = {{0, 0, 0, ST_BLACK},   {255, 255, 255, ST_WHITE}, {0, 0, 255, ST_BLUE},
                                      {255, 0, 0, ST_RED},   {0, 255, 0, ST_GREEN},     {255, 255, 0, ST_YELLOW}};

static const uint8_t bayer4[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};

/* Waveform time and LCDIF frames per update, from docs/bridge.md (2026-12-24/25, OS 3.29.1.0):
 * Animation 0.51 s / 44 frames for a partial, 1.62 s / 138 for a full-screen card; UI 0.62 s / 54;
 * Content 1.07 s / 93 partial, 2.07 s / 177 full screen; the full flag 1.10 s / 252. The Pen mode's
 * own duration was not measured (estimate), Mono is taken as Animation. */
struct waveform { const char *name; int ms, frames, ms_large, frames_large; };
static const struct waveform wf[5] = {{"pen", 120, 10, 120, 10},
                                      {"mono", 510, 44, 1620, 138},
                                      {"animation", 510, 44, 1620, 138},
                                      {"ui", 620, 54, 620, 54},
                                      {"content", 1070, 93, 2070, 177}};
static const struct waveform wf_full = {"full", 1100, 252, 1100, 252};

static uint8_t *app;   /* RGB32 (B, G, R, 0xFF), what main.c renders into */
static uint8_t *state; /* PW x PH panel states */
static uint8_t *ghost; /* PW x PH darkness left behind by fast updates, 0..50 */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static char dir[PATH_MAX];
static FILE *ulog;
static int opt_ghost = 1, opt_raw = 0;
static long long t_start, last_swap, first_dirty, busy_until;
static double frames;          /* simulated LCDIF frames since this engine opened */
static long long frames_base;  /* the count the interrupts file held before (it never goes back) */
static unsigned long updates, written_updates;
static int dirty, writer_started;

static long long now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

static void path_in(char *out, size_t n, const char *name) { snprintf(out, n, "%.3800s/%.200s", dir, name); }

/* The interrupts file is bind-mounted over /proc/interrupts: rewrite it in place (same inode). */
static void write_interrupts(void) {
    char p[PATH_MAX];
    path_in(p, sizeof p, "interrupts");
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return;
    dprintf(fd, "           CPU0       CPU1       CPU2       CPU3       \n"
                " 58: %10lld          0          0          0     GICv3  37 Level     imx-lcdif-crtc.0\n",
            frames_base + (long long)frames);
    close(fd);
}

static long long read_interrupts(void) {
    char p[PATH_MAX], line[256];
    path_in(p, sizeof p, "interrupts");
    FILE *f = fopen(p, "re");
    long long v = 0;
    if (!f) return 0;
    while (fgets(line, sizeof line, f)) {
        char *c = strchr(line, ':');
        if (c && strstr(line, "lcdif")) v = strtoll(c + 1, NULL, 10);
    }
    fclose(f);
    return v < 0 ? 0 : v;
}

static void read_conf(void) {
    char p[PATH_MAX], line[128];
    path_in(p, sizeof p, "engine.conf");
    FILE *f = fopen(p, "re");
    if (!f) return;
    while (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "ghost=0", 7)) opt_ghost = 0;
        if (!strncmp(line, "glass=raw", 9)) opt_raw = 1;
    }
    fclose(f);
}

/* The bridge's rotation, from its status file (XDG_RUNTIME_DIR/omarkable-panel.status). */
static int bridge_rotation(void) {
    const char *rt = getenv("XDG_RUNTIME_DIR");
    char p[PATH_MAX], line[128];
    int r = 90;
    if (!rt || !*rt) return r;
    snprintf(p, sizeof p, "%s/omarkable-panel.status", rt);
    FILE *f = fopen(p, "re");
    if (!f) return r;
    while (fgets(line, sizeof line, f))
        if (!strncmp(line, "rotate=", 7)) r = atoi(line + 7);
    fclose(f);
    return (r == 0 || r == 90 || r == 180 || r == 270) ? r : 90;
}

/* ---- PNG (8-bit RGB, zlib) ---- */
static void put32(uint8_t *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static int chunk(FILE *f, const char *type, const uint8_t *data, uint32_t len) {
    uint8_t h[8];
    put32(h, len);
    memcpy(h + 4, type, 4);
    uLong crc = crc32(0L, (const Bytef *)type, 4);
    if (len) crc = crc32(crc, data, len);
    uint8_t c[4];
    put32(c, (uint32_t)crc);
    return fwrite(h, 1, 8, f) == 8 && (len == 0 || fwrite(data, 1, len, f) == len) && fwrite(c, 1, 4, f) == 4;
}
static int write_png(const char *path, const uint8_t *rgb, int w, int h) {
    size_t raw_len = (size_t)h * (size_t)(w * 3 + 1);
    uint8_t *raw = malloc(raw_len);
    uLongf zlen = compressBound(raw_len);
    uint8_t *z = malloc(zlen);
    int ok = 0;
    if (raw && z) {
        for (int y = 0; y < h; y++) {
            raw[(size_t)y * (w * 3 + 1)] = 0;
            memcpy(raw + (size_t)y * (w * 3 + 1) + 1, rgb + (size_t)y * w * 3, (size_t)w * 3);
        }
        if (compress2(z, &zlen, raw, raw_len, 3) == Z_OK) {
            char tmp[PATH_MAX + 8];
            snprintf(tmp, sizeof tmp, "%s.tmp", path);
            FILE *f = fopen(tmp, "wbe");
            if (f) {
                uint8_t ihdr[13];
                put32(ihdr, (uint32_t)w);
                put32(ihdr + 4, (uint32_t)h);
                ihdr[8] = 8; ihdr[9] = 2; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
                ok = fwrite("\x89PNG\r\n\x1a\n", 1, 8, f) == 8 && chunk(f, "IHDR", ihdr, 13) &&
                     chunk(f, "IDAT", z, (uint32_t)zlen) && chunk(f, "IEND", NULL, 0);
                ok = (fclose(f) == 0) && ok;
                if (ok) ok = rename(tmp, path) == 0;
                else unlink(tmp);
            }
        }
    }
    free(raw);
    free(z);
    return ok;
}

/* The panel image turned to the output orientation (the inverse of main.c's to_panel), as RGB. */
static uint8_t *render_glass(const uint8_t *st, const uint8_t *gh, int rot, int *ow, int *oh) {
    int w = (rot == 90 || rot == 270) ? PH : PW, h = (rot == 90 || rot == 270) ? PW : PH;
    uint8_t *out = malloc((size_t)w * h * 3);
    if (!out) return NULL;
    const uint8_t(*pal)[3] = opt_raw ? raw_rgb : glass_rgb;
    for (int v = 0; v < h; v++)
        for (int u = 0; u < w; u++) {
            int x, y;
            switch (rot) {
            case 90: x = PW - 1 - v; y = u; break;
            case 180: x = PW - 1 - u; y = PH - 1 - v; break;
            case 270: x = v; y = PH - 1 - u; break;
            default: x = u; y = v; break;
            }
            size_t i = (size_t)y * PW + x;
            const uint8_t *c = pal[st[i] & 7];
            int g = opt_raw ? 0 : gh[i];
            uint8_t *o = out + ((size_t)v * w + u) * 3;
            for (int k = 0; k < 3; k++) o[k] = (uint8_t)(c[k] > g ? c[k] - g : 0);
        }
    *ow = w;
    *oh = h;
    return out;
}

/* Writes panel.png and panel.json from a snapshot. Returns 1 on success. */
static pthread_mutex_t flush_lock = PTHREAD_MUTEX_INITIALIZER;
static int flush_locked(void);
static int flush_now(void) {
    pthread_mutex_lock(&flush_lock); /* the writer thread and the test hook share the .tmp names */
    int ok = flush_locked();
    pthread_mutex_unlock(&flush_lock);
    return ok;
}
static int flush_locked(void) {
    pthread_mutex_lock(&lock);
    size_t n = (size_t)PW * PH;
    uint8_t *st = malloc(n), *gh = malloc(n);
    if (!st || !gh) { pthread_mutex_unlock(&lock); free(st); free(gh); return 0; }
    memcpy(st, state, n);
    memcpy(gh, ghost, n);
    unsigned long seq = updates;
    long long fr = frames_base + (long long)frames, last = last_swap;
    dirty = 0;
    pthread_mutex_unlock(&lock);
    int rot = bridge_rotation(), w, h, ok = 0;
    uint8_t *rgb = render_glass(st, gh, rot, &w, &h);
    free(st);
    free(gh);
    if (rgb) {
        char p[PATH_MAX];
        path_in(p, sizeof p, "panel.png");
        ok = write_png(p, rgb, w, h);
        free(rgb);
    }
    if (ok) {
        char p[PATH_MAX], tmp[PATH_MAX + 8];
        path_in(p, sizeof p, "panel.json");
        snprintf(tmp, sizeof tmp, "%s.tmp", p);
        FILE *f = fopen(tmp, "we");
        if (f) {
            fprintf(f, "{\"updates\": %lu, \"lcdif_frames\": %lld, \"rotate\": %d, \"width\": %d, \"height\": %d, "
                       "\"last_update_ms\": %lld, \"written_ms\": %lld}\n",
                    seq, fr, rot, w, h, (last - t_start) / 1000, (now_us() - t_start) / 1000);
            if (fclose(f) == 0) rename(tmp, p);
        }
        pthread_mutex_lock(&lock);
        written_updates = seq;
        pthread_mutex_unlock(&lock);
    }
    return ok;
}

static void *writer(void *arg) {
    (void)arg;
    for (;;) {
        pthread_mutex_lock(&lock);
        while (!dirty) pthread_cond_wait(&wake, &lock);
        long long due;
        for (;;) {
            long long now = now_us();
            due = last_swap + 300000;
            if (due > first_dirty + 2000000) due = first_dirty + 2000000;
            if (now >= due) break;
            struct timespec ts;
            clock_gettime(CLOCK_REALTIME, &ts);
            long long wait_ns = (due - now) * 1000LL + ts.tv_nsec;
            ts.tv_sec += (time_t)(wait_ns / 1000000000LL);
            ts.tv_nsec = (long)(wait_ns % 1000000000LL);
            pthread_cond_timedwait(&wake, &lock, &ts);
        }
        pthread_mutex_unlock(&lock);
        flush_now();
    }
    return NULL;
}

/* Test hook (bridge/tests/test-engine-sim.c): write the image now. */
int omk_engine_sim_flush(void) { return flush_now(); }
/* Test hook: the panel state and ghost of one panel pixel. */
int omk_engine_sim_state(int x, int y, int *g) {
    if (x < 0 || y < 0 || x >= PW || y >= PH) return -1;
    if (g) *g = ghost[(size_t)y * PW + x];
    return state[(size_t)y * PW + x];
}

int omk_engine_open(struct omk_engine *e, const char *vendor_dir, int verbose) {
    (void)vendor_dir;
    memset(e, 0, sizeof *e);
    const char *d = getenv("OMK_SIM_DIR");
    snprintf(dir, sizeof dir, "%s", d && *d ? d : DEFAULT_DIR);
    if (mkdir(dir, 0755) != 0 && errno != EEXIST) {
        fprintf(stderr, "omarkable-panel: simulated engine: cannot create %s: %s\n", dir, strerror(errno));
        return 4;
    }
    app = calloc(PH, STRIDE);
    state = malloc((size_t)PW * PH);
    ghost = calloc((size_t)PW * PH, 1);
    if (!app || !state || !ghost) return 4;
    memset(state, ST_WHITE, (size_t)PW * PH);
    for (size_t i = 0; i < (size_t)PH * STRIDE; i += 4) app[i] = app[i + 1] = app[i + 2] = app[i + 3] = 0xFF;
    read_conf();
    t_start = last_swap = first_dirty = now_us();
    busy_until = 0;
    frames = 0;
    frames_base = read_interrupts();
    write_interrupts();
    char p[PATH_MAX];
    path_in(p, sizeof p, "updates.log");
    ulog = fopen(p, "ae");
    if (ulog) {
        setvbuf(ulog, NULL, _IOLBF, 0);
        fprintf(ulog, "# omarkable-panel simulated engine started; t s, rect x y w h (panel), mode, flags, "
                      "color tiles, waveform, est ms, est lcdif frames\n");
    }
    e->pixels = app;
    e->width = PW;
    e->height = PH;
    e->stride = STRIDE;
    e->format = 4;
    e->has_sync = 1;
    e->has_temperature = 1;
    e->swap_abi = 3;
    snprintf(e->qt_version, sizeof e->qt_version, "none (simulated)");
    snprintf(e->library, sizeof e->library, "simulated engine (tools/sim), output in %.400s", dir);
    if (verbose) fprintf(stderr, "omarkable-panel: %s\n", e->library);
    pthread_t th;
    if (pthread_create(&th, NULL, writer, NULL) == 0) {
        pthread_detach(th);
        writer_started = 1;
    }
    return 0;
}

static inline void src_rgb(int x, int y, int *r, int *g, int *b) {
    const uint8_t *p = app + (size_t)y * STRIDE + (size_t)x * 4;
    *b = p[0]; *g = p[1]; *r = p[2];
}

static inline int luma(int r, int g, int b) { return (r * 77 + g * 150 + b * 29) >> 8; }

static inline void set_state(size_t i, int s, int fast) {
    int old = state[i];
    if (opt_ghost) {
        if (fast) {
            /* A fast waveform leaves a trace of what was dark before. */
            if ((old == ST_BLACK || old == ST_DARK || old >= ST_BLUE) && s == ST_WHITE)
                ghost[i] = (uint8_t)(ghost[i] + 10 > 50 ? 50 : ghost[i] + 10);
        } else {
            ghost[i] = (uint8_t)(ghost[i] / 6);
        }
    }
    state[i] = (uint8_t)s;
}

/* Converts the panel rectangle (already clipped) into panel states. Returns the color tiles. */
static int convert(int x0, int y0, int w, int h, int mode, int full) {
    int color_tiles = 0;
    if (mode <= OMK_MODE_ANIMATION && !full) {
        for (int y = y0; y < y0 + h; y++)
            for (int x = x0; x < x0 + w; x++) {
                int r, g, b;
                src_rgb(x, y, &r, &g, &b);
                set_state((size_t)y * PW + x, luma(r, g, b) >= 128 ? ST_WHITE : ST_BLACK, 1);
            }
        return 0;
    }
    /* UI, Content and the full flag: the engine's own content detection per 16x16 tile. */
    for (int ty = y0 & ~15; ty < y0 + h; ty += 16)
        for (int tx = x0 & ~15; tx < x0 + w; tx += 16) {
            int ax = tx < x0 ? x0 : tx, ay = ty < y0 ? y0 : ty;
            int bx = tx + 16 > x0 + w ? x0 + w : tx + 16, by = ty + 16 > y0 + h ? y0 + h : ty + 16;
            int has_color = 0;
            for (int y = ay; y < by && !has_color; y++)
                for (int x = ax; x < bx; x++) {
                    int r, g, b;
                    src_rgb(x, y, &r, &g, &b);
                    if (r != g || g != b) { has_color = 1; break; }
                }
            color_tiles += has_color;
            for (int y = ay; y < by; y++)
                for (int x = ax; x < bx; x++) {
                    int r, g, b;
                    src_rgb(x, y, &r, &g, &b);
                    size_t i = (size_t)y * PW + x;
                    int t = bayer4[y & 3][x & 3];
                    if (has_color) {
                        int d = (t * 2 + 1) * 4 - 64; /* -60..60 */
                        int rr = r + d, gg = g + d, bb = b + d, best = 0;
                        long bestd = -1;
                        for (int k = 0; k < 6; k++) {
                            long dr = rr - color_ideal[k][0], dg = gg - color_ideal[k][1], db = bb - color_ideal[k][2];
                            long dd = dr * dr + dg * dg + db * db;
                            if (bestd < 0 || dd < bestd) { bestd = dd; best = k; }
                        }
                        set_state(i, color_ideal[best][3], 0);
                    } else {
                        /* four gray levels with ordered dithering */
                        int l = luma(r, g, b) * 3;
                        int base = l / 255, frac = l % 255;
                        int s = base + (frac * 16 > (t * 2 + 1) * 255 / 2 ? 1 : 0);
                        set_state(i, s > 3 ? 3 : s, 0);
                    }
                    if (full) ghost[i] = 0;
                }
        }
    return color_tiles;
}

unsigned long omk_engine_swap(struct omk_engine *e, int x, int y, int w, int h, int content, int mode, int flags) {
    (void)content;
    if (!app || w <= 0 || h <= 0) return 0;
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > e->width) w = e->width - x;
    if (y + h > e->height) h = e->height - y;
    if (w <= 0 || h <= 0) return 0;
    if (mode < 0 || mode > 4) mode = OMK_MODE_UI;
    int full = (flags & OMK_FLAG_FULL) != 0;
    pthread_mutex_lock(&lock);
    long long now = now_us();
    int tiles = convert(x, y, w, h, mode, full);
    const struct waveform *v = full ? &wf_full : &wf[mode];
    int large = (long)w * h * 2 >= (long)PW * PH;
    int ms = large ? v->ms_large : v->ms;
    int fr = large ? v->frames_large : v->frames;
    /* Updates that overlap in time share the controller's frames. */
    long long end = now + (long long)ms * 1000, from = now > busy_until ? now : busy_until;
    if (end > from) frames += (double)fr * (double)(end - from) / ((double)ms * 1000.0);
    if (end > busy_until) busy_until = end;
    updates++;
    if (!dirty) first_dirty = now;
    dirty = 1;
    last_swap = now;
    write_interrupts();
    if (ulog)
        fprintf(ulog, "%.3f %d %d %d %d mode=%d flags=%d color_tiles=%d waveform=%s est_ms=%d est_frames=%d\n",
                (double)(now - t_start) / 1e6, x, y, w, h, mode, flags, tiles, v->name, ms, fr);
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&lock);
    return 1;
}

long omk_engine_sync(struct omk_engine *e) {
    (void)e;
    long long t0 = now_us();
    pthread_mutex_lock(&lock);
    long long until = busy_until;
    pthread_mutex_unlock(&lock);
    if (until > t0) usleep((useconds_t)(until - t0));
    return (long)(now_us() - t0);
}

int omk_engine_temperature(struct omk_engine *e) {
    (void)e;
    return 24;
}

/* The simulated engine has no ghost removal of its own (has_ghost 0): flash-on-view then uses the
 * bridge's own full refresh, which the update log shows. */
int omk_engine_ghost(struct omk_engine *e, int mode) {
    (void)e;
    (void)mode;
    return -1;
}

void omk_engine_pump(struct omk_engine *e) { (void)e; }
