/* omarkable-panel: access to reMarkable's display engine (libqsgepaper.so).
 * SPDX-License-Identifier: MIT
 *
 * Provenance: the approach (and the symbol names it relies on) comes from quill,
 * Copyright (c) 2026 Maxime Rivest, MIT License, https://github.com/MaximeRivest/quill
 * (src/vendor_probe.cpp, src/quill_c.cpp; verbatim copies in bridge/third_party/quill/),
 * and from rmpp-display-notes by the same author, MIT (EPFramebufferSwtcon::sync and
 * temperature). This file is a rewrite in C without Qt headers: every Qt and engine entry
 * point is resolved with dlsym at run time, so the bridge builds with a plain aarch64
 * C compiler and no reMarkable SDK, and nothing proprietary is needed at build time.
 *
 * How it works: the engine allocates its application framebuffer as a QImage over an
 * external buffer. We export the two QImage(uchar*, int, int, qsizetype, Format,
 * cleanup, void*) constructor symbols from the executable (linked with -rdynamic), so
 * the engine's call binds to us first; we forward to Qt's real constructor and, only
 * while EPFramebuffer::instance() runs, record the buffers it creates. */
#define _GNU_SOURCE
#include "engine.h"

#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef void (*cleanup_fn)(void *);
typedef void (*qimage_ctor_fn)(void *self, unsigned char *data, int width, int height,
                               long long bytes_per_line, int format, cleanup_fn cleanup,
                               void *info);
typedef void (*qcoreapp_ctor_fn)(void *self, int *argc, char **argv, int flags);
typedef void *(*instance_fn)(void);
typedef struct { int x1, y1, x2, y2; } qrect_t; /* Qt 6 QRect layout */
/* OS 3.27 (Qt 6.8): swapBuffers(QRect, EPContentType, EPScreenMode, QFlags<UpdateFlag>).
 * Codex 6.0 (Qt 6.10, seen on our tablet): swapBuffers(QRect, EPScreenMode, QFlags<UpdateFlag>). */
typedef unsigned long (*swap4_fn)(void *self, qrect_t rect, int content, int mode, int flags);
typedef unsigned long (*swap3_fn)(void *self, qrect_t rect, int mode, int flags);
typedef void (*member_void_fn)(void *self);
typedef int (*member_int_fn)(const void *self);
typedef void (*ghost_fn)(void *self, int mode);
typedef void (*process_events_fn)(int flags, int maxtime);
typedef const char *(*version_fn)(void);

#define SYM_QIMAGE_C1 "_ZN6QImageC1EPhiixNS_6FormatEPFvPvES2_"
#define SYM_QIMAGE_C2 "_ZN6QImageC2EPhiixNS_6FormatEPFvPvES2_"
#define SYM_QCOREAPP_C1 "_ZN16QCoreApplicationC1ERiPPci"
#define SYM_INSTANCE "_ZN13EPFramebuffer8instanceEv"
#define SYM_SWAP4 "_ZN13EPFramebuffer11swapBuffersE5QRect13EPContentType12EPScreenMode6QFlagsINS_10UpdateFlagEE"
#define SYM_SWAP3 "_ZN13EPFramebuffer11swapBuffersE5QRect12EPScreenMode6QFlagsINS_10UpdateFlagEE"
#define SYM_GHOST "_ZN13EPFramebuffer12ghostControlENS_16GhostControlModeE"
#define SYM_SYNC "_ZN19EPFramebufferSwtcon4syncEv"
#define SYM_TEMP "_ZNK19EPFramebufferSwtcon11temperatureEv"
#define SYM_PROCESS_EVENTS "_ZN16QCoreApplication13processEventsE6QFlagsIN10QEventLoop17ProcessEventsFlagEEi"

#define QIMAGE_FORMAT_RGB32 4
#define MAX_CANDIDATES 32

struct candidate {
    void *object;
    unsigned char *pixels;
    int width, height;
    long long stride;
    int format;
    int has_cleanup;
};

static void *qtgui_handle;
static qimage_ctor_fn real_c1, real_c2;
static int capturing;
static pthread_mutex_t cand_lock = PTHREAD_MUTEX_INITIALIZER;
static struct candidate candidates[MAX_CANDIDATES];
static int n_candidates;

static void *vendor_instance;
static swap4_fn fn_swap4;
static swap3_fn fn_swap3;
static member_void_fn fn_sync;
static member_int_fn fn_temp;
static ghost_fn fn_ghost;
static process_events_fn fn_process_events;

static qimage_ctor_fn resolve_ctor(const char *name, qimage_ctor_fn *slot) {
    qimage_ctor_fn f = __atomic_load_n(slot, __ATOMIC_ACQUIRE);
    if (f) return f;
    void *p = NULL;
    if (qtgui_handle) p = dlsym(qtgui_handle, name);
    if (!p) p = dlsym(RTLD_NEXT, name);
    if (!p) {
        fprintf(stderr, "omarkable-panel: cannot resolve Qt's %s\n", name);
        abort();
    }
    f = (qimage_ctor_fn)p;
    __atomic_store_n(slot, f, __ATOMIC_RELEASE);
    return f;
}

static void observe(void *self, unsigned char *data, int width, int height,
                    long long bpl, int format, cleanup_fn cleanup) {
    if (!__atomic_load_n(&capturing, __ATOMIC_ACQUIRE)) return;
    pthread_mutex_lock(&cand_lock);
    if (n_candidates < MAX_CANDIDATES) {
        struct candidate c = {self, data, width, height, bpl, format, cleanup != NULL};
        candidates[n_candidates++] = c;
    }
    pthread_mutex_unlock(&cand_lock);
}

/* Exported constructor entry points (complete-object C1 and base-object C2). */
__attribute__((visibility("default"))) void omk_qimage_c1(void *self, unsigned char *data,
    int width, int height, long long bpl, int format, cleanup_fn cleanup, void *info)
    __asm__(SYM_QIMAGE_C1);
__attribute__((visibility("default"))) void omk_qimage_c1(void *self, unsigned char *data,
    int width, int height, long long bpl, int format, cleanup_fn cleanup, void *info) {
    resolve_ctor(SYM_QIMAGE_C1, &real_c1)(self, data, width, height, bpl, format, cleanup, info);
    observe(self, data, width, height, bpl, format, cleanup);
}

__attribute__((visibility("default"))) void omk_qimage_c2(void *self, unsigned char *data,
    int width, int height, long long bpl, int format, cleanup_fn cleanup, void *info)
    __asm__(SYM_QIMAGE_C2);
__attribute__((visibility("default"))) void omk_qimage_c2(void *self, unsigned char *data,
    int width, int height, long long bpl, int format, cleanup_fn cleanup, void *info) {
    resolve_ctor(SYM_QIMAGE_C2, &real_c2)(self, data, width, height, bpl, format, cleanup, info);
    observe(self, data, width, height, bpl, format, cleanup);
}

static int file_exists(const char *p) {
    struct stat st;
    return stat(p, &st) == 0 && S_ISREG(st.st_mode);
}

/* dlopen a Qt library: from the vendor dir by absolute path when present there, else by
 * soname through the normal loader rules. */
static void *open_qt(const char *vendor_dir, const char *soname, int verbose) {
    char path[PATH_MAX];
    void *h = NULL;
    if (vendor_dir && *vendor_dir) {
        snprintf(path, sizeof path, "%s/%s", vendor_dir, soname);
        if (file_exists(path)) h = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
        if (h && verbose) fprintf(stderr, "omarkable-panel: loaded %s\n", path);
    }
    if (!h) {
        h = dlopen(soname, RTLD_NOW | RTLD_GLOBAL);
        if (h && verbose) fprintf(stderr, "omarkable-panel: loaded %s (loader path)\n", soname);
    }
    if (!h) fprintf(stderr, "omarkable-panel: cannot load %s: %s\n", soname, dlerror());
    return h;
}

static void *resolve(void *handle, const char *name) {
    dlerror();
    void *p = dlsym(handle, name);
    if (!p) p = dlsym(RTLD_DEFAULT, name);
    return p;
}

static int qt_version_hex(const char *v) {
    int a = 0, b = 0, c = 0;
    if (!v || sscanf(v, "%d.%d.%d", &a, &b, &c) < 2) return 0x060800;
    return (a << 16) | (b << 8) | c;
}

int omk_engine_open(struct omk_engine *e, const char *vendor_dir, int verbose) {
    memset(e, 0, sizeof *e);

    void *core = open_qt(vendor_dir, "libQt6Core.so.6", verbose);
    if (!core) return 3;
    qtgui_handle = open_qt(vendor_dir, "libQt6Gui.so.6", verbose);
    if (!qtgui_handle) return 3;

    version_fn qv = (version_fn)resolve(core, "qVersion");
    if (!qv) qv = (version_fn)resolve(core, "_Z8qVersionv");
    snprintf(e->qt_version, sizeof e->qt_version, "%s", qv ? qv() : "unknown");

    /* Resolve the real constructors before the engine can call them. */
    resolve_ctor(SYM_QIMAGE_C1, &real_c1);
    if (dlsym(qtgui_handle, SYM_QIMAGE_C2)) resolve_ctor(SYM_QIMAGE_C2, &real_c2);

    const char *cands[3];
    char p1[PATH_MAX], p2[PATH_MAX];
    int nc = 0;
    if (vendor_dir && *vendor_dir) {
        snprintf(p1, sizeof p1, "%s/libqsgepaper.so", vendor_dir);
        snprintf(p2, sizeof p2, "%s/plugins/scenegraph/libqsgepaper.so", vendor_dir);
        cands[nc++] = p1;
        cands[nc++] = p2;
    }
    cands[nc++] = "/usr/lib/plugins/scenegraph/libqsgepaper.so";
    void *eng = NULL;
    for (int i = 0; i < nc && !eng; i++) {
        if (!file_exists(cands[i])) continue;
        eng = dlopen(cands[i], RTLD_NOW | RTLD_GLOBAL);
        if (!eng) {
            fprintf(stderr, "omarkable-panel: dlopen %s (now): %s\n", cands[i], dlerror());
            eng = dlopen(cands[i], RTLD_LAZY | RTLD_GLOBAL);
            if (!eng) fprintf(stderr, "omarkable-panel: dlopen %s (lazy): %s\n", cands[i], dlerror());
        }
        if (eng) snprintf(e->library, sizeof e->library, "%s", cands[i]);
    }
    if (!eng) {
        fprintf(stderr, "omarkable-panel: libqsgepaper.so not found or not loadable "
                        "(vendor dir %s, then /usr/lib/plugins/scenegraph)\n",
                vendor_dir ? vendor_dir : "(none)");
        return 3;
    }
    if (verbose) fprintf(stderr, "omarkable-panel: engine %s, Qt %s\n", e->library, e->qt_version);
    if (resolve(eng, SYM_SWAP3)) e->swap_abi = 3;
    else if (resolve(eng, SYM_SWAP4)) e->swap_abi = 4;

    instance_fn instance = (instance_fn)resolve(eng, SYM_INSTANCE);
    fn_swap3 = (swap3_fn)resolve(eng, SYM_SWAP3);
    if (!fn_swap3) fn_swap4 = (swap4_fn)resolve(eng, SYM_SWAP4);
    qcoreapp_ctor_fn app_ctor = (qcoreapp_ctor_fn)resolve(core, SYM_QCOREAPP_C1);
    int have_swap = fn_swap3 || fn_swap4;
    if (!instance || !have_swap || !app_ctor) {
        fprintf(stderr, "omarkable-panel: engine ABI mismatch:%s%s%s\n",
                instance ? "" : " no EPFramebuffer::instance", have_swap ? "" : " no swapBuffers",
                app_ctor ? "" : " no QCoreApplication ctor");
        return 3;
    }
    fn_sync = (member_void_fn)resolve(eng, SYM_SYNC);
    fn_temp = (member_int_fn)resolve(eng, SYM_TEMP);
    /* Optional: the ghost removal behind reMarkable's GhostBuster (flash-on-view, src/feat.h). The base
     * class's ghostControl handles BlinkNow and BlinkLater itself; EPFramebufferAcep2's override only adds
     * modes 2 and 3 and passes the others on to it. */
    fn_ghost = (ghost_fn)resolve(eng, SYM_GHOST);
    fn_process_events = (process_events_fn)resolve(core, SYM_PROCESS_EVENTS);

    /* The engine expects a Qt application object. Like quill, keep it alive for the
     * whole process: the engine has no shutdown call and its threads reference Qt. */
    static int app_argc = 1;
    static char app_name[] = "omarkable-panel";
    static char *app_argv[] = {app_name, NULL};
    void *app = calloc(1, 4096); /* sizeof(QCoreApplication) is 16 on Qt 6; generous */
    if (!app) return 4;
    app_ctor(app, &app_argc, app_argv, qt_version_hex(e->qt_version));

    pthread_mutex_lock(&cand_lock);
    n_candidates = 0;
    pthread_mutex_unlock(&cand_lock);
    __atomic_store_n(&capturing, 1, __ATOMIC_RELEASE);
    vendor_instance = instance();
    __atomic_store_n(&capturing, 0, __ATOMIC_RELEASE);
    if (!vendor_instance) {
        fprintf(stderr, "omarkable-panel: EPFramebuffer::instance() returned null\n");
        return 4;
    }

    /* Keep plausible, distinct RGB32 images. */
    struct candidate valid[MAX_CANDIDATES];
    int nv = 0;
    pthread_mutex_lock(&cand_lock);
    for (int i = 0; i < n_candidates; i++) {
        struct candidate *c = &candidates[i];
        if (verbose)
            fprintf(stderr, "omarkable-panel: engine image %d: %dx%d stride=%lld format=%d cleanup=%d\n",
                    i, c->width, c->height, c->stride, c->format, c->has_cleanup);
        if (!c->object || !c->pixels || c->width <= 0 || c->height <= 0) continue;
        if (c->format != QIMAGE_FORMAT_RGB32) continue;
        if (c->stride < (long long)c->width * 4 || c->stride > INT_MAX) continue;
        int dup = 0;
        for (int j = 0; j < nv; j++)
            if (valid[j].object == c->object && valid[j].pixels == c->pixels) dup = 1;
        if (!dup) valid[nv++] = *c;
    }
    pthread_mutex_unlock(&cand_lock);
    if (nv == 0) {
        fprintf(stderr, "omarkable-panel: the engine created no RGB32 framebuffer image\n");
        return 4;
    }
    int choice = 0;
    const char *idx = getenv("OMK_AUX_BUFFER_INDEX");
    if (idx && *idx) {
        choice = atoi(idx);
        if (choice < 0 || choice >= nv) {
            fprintf(stderr, "omarkable-panel: OMK_AUX_BUFFER_INDEX out of range (0..%d)\n", nv - 1);
            return 4;
        }
    } else if (nv != 1) {
        fprintf(stderr, "omarkable-panel: %d framebuffer candidates, selection is ambiguous; "
                        "validate on the device and set OMK_AUX_BUFFER_INDEX\n", nv);
        return 4;
    }
    e->pixels = valid[choice].pixels;
    e->width = valid[choice].width;
    e->height = valid[choice].height;
    e->stride = (long)valid[choice].stride;
    e->format = valid[choice].format;
    e->has_sync = fn_sync != NULL;
    e->has_temperature = fn_temp != NULL;
    e->has_ghost = fn_ghost != NULL;
    return 0;
}

unsigned long omk_engine_swap(struct omk_engine *e, int x, int y, int w, int h,
                              int content, int mode, int flags) {
    if ((!fn_swap3 && !fn_swap4) || !vendor_instance || w <= 0 || h <= 0) return 0;
    /* Clip to the panel. */
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > e->width) w = e->width - x;
    if (y + h > e->height) h = e->height - y;
    if (w <= 0 || h <= 0) return 0;
    qrect_t r = {x, y, x + w - 1, y + h - 1};
    if (fn_swap3) {
        /* The Codex 6.0 overload returns no token (x0 holds a leftover pointer): report 1
         * for "the engine took the call". */
        fn_swap3(vendor_instance, r, mode, flags);
        return 1;
    }
    return fn_swap4(vendor_instance, r, content, mode, flags);
}

long omk_engine_sync(struct omk_engine *e) {
    (void)e;
    if (!fn_sync || !vendor_instance) return -1;
    struct timespec a, b;
    clock_gettime(CLOCK_MONOTONIC, &a);
    fn_sync(vendor_instance);
    clock_gettime(CLOCK_MONOTONIC, &b);
    return (long)((b.tv_sec - a.tv_sec) * 1000000L + (b.tv_nsec - a.tv_nsec) / 1000L);
}

int omk_engine_ghost(struct omk_engine *e, int mode) {
    (void)e;
    if (!fn_ghost || !vendor_instance) return -1;
    fn_ghost(vendor_instance, mode);
    return 0;
}

int omk_engine_temperature(struct omk_engine *e) {
    (void)e;
    if (!fn_temp || !vendor_instance) return -1000;
    return fn_temp(vendor_instance);
}

void omk_engine_pump(struct omk_engine *e) {
    (void)e;
    if (fn_process_events) fn_process_events(0 /* QEventLoop::AllEvents */, 0);
}
