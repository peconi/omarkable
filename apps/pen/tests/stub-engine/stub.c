/* Stand-in for the reMarkable display engine, for off-screen latency tests of omarkable-panel.
 * SPDX-License-Identifier: MIT
 *
 * Built three times (see build.sh) into libQt6Core.so.6, libQt6Gui.so.6 and libqsgepaper.so in
 * one directory, which is then passed to the bridge as --vendor. It exports only the entry points
 * bridge/src/engine.c resolves, draws nothing, and appends one line per swapBuffers call to the
 * file named by $OMK_STUB_LOG:
 *     swap <CLOCK_MONOTONIC microseconds> <x> <y> <w> <h> <mode> <flags>
 * It contains no code or data from reMarkable or Qt. Never install it where the real engine lives,
 * and run the bridge with it only inside the chroot, where the stock engine path does not exist. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define V __attribute__((visibility("default")))

#if defined(PART_CORE)
V const char *omk_qversion(void) __asm__("qVersion");
V const char *omk_qversion(void) { return "6.10.3"; }
V void omk_app_ctor(void *self, int *argc, char **argv, int flags) __asm__("_ZN16QCoreApplicationC1ERiPPci");
V void omk_app_ctor(void *self, int *argc, char **argv, int flags) { (void)self; (void)argc; (void)argv; (void)flags; }
V void omk_process(int flags, int maxtime) __asm__("_ZN16QCoreApplication13processEventsE6QFlagsIN10QEventLoop17ProcessEventsFlagEEi");
V void omk_process(int flags, int maxtime) { (void)flags; (void)maxtime; }

#elif defined(PART_GUI)
typedef void (*cleanup_fn)(void *);
V void omk_qimage_c1(void *s, unsigned char *d, int w, int h, long long bpl, int f, cleanup_fn c, void *i)
    __asm__("_ZN6QImageC1EPhiixNS_6FormatEPFvPvES2_");
V void omk_qimage_c1(void *s, unsigned char *d, int w, int h, long long bpl, int f, cleanup_fn c, void *i) {
    (void)s; (void)d; (void)w; (void)h; (void)bpl; (void)f; (void)c; (void)i;
}
V void omk_qimage_c2(void *s, unsigned char *d, int w, int h, long long bpl, int f, cleanup_fn c, void *i)
    __asm__("_ZN6QImageC2EPhiixNS_6FormatEPFvPvES2_");
V void omk_qimage_c2(void *s, unsigned char *d, int w, int h, long long bpl, int f, cleanup_fn c, void *i) {
    (void)s; (void)d; (void)w; (void)h; (void)bpl; (void)f; (void)c; (void)i;
}

#elif defined(PART_ENGINE)
typedef void (*cleanup_fn)(void *);
typedef struct { int x1, y1, x2, y2; } qrect_t;
/* Resolved through the global scope, so the call binds to the bridge's exported hook first,
 * exactly as the real engine's call does. */
extern void qimage_c1(void *s, unsigned char *d, int w, int h, long long bpl, int f, cleanup_fn c, void *i)
    __asm__("_ZN6QImageC1EPhiixNS_6FormatEPFvPvES2_");

static unsigned char image_object[64];
static unsigned char instance_object[64];
static FILE *log_file;

static long long now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

V void *omk_instance(void) __asm__("_ZN13EPFramebuffer8instanceEv");
V void *omk_instance(void) {
    static unsigned char *pixels;
    if (!pixels) {
        pixels = calloc(2160, 6528);
        if (!pixels) return NULL;
        qimage_c1(image_object, pixels, 1620, 2160, 6528, 4 /* RGB32 */, NULL, NULL);
        const char *p = getenv("OMK_STUB_LOG");
        if (p && *p) log_file = fopen(p, "ae");
        if (log_file) setvbuf(log_file, NULL, _IOLBF, 0);
    }
    return instance_object;
}

V void omk_swap3(void *self, qrect_t r, int mode, int flags)
    __asm__("_ZN13EPFramebuffer11swapBuffersE5QRect12EPScreenMode6QFlagsINS_10UpdateFlagEE");
V void omk_swap3(void *self, qrect_t r, int mode, int flags) {
    (void)self;
    if (log_file)
        fprintf(log_file, "swap %lld %d %d %d %d %d %d\n", now_us(), r.x1, r.y1, r.x2 - r.x1 + 1,
                r.y2 - r.y1 + 1, mode, flags);
}
#else
#error "build with -DPART_CORE, -DPART_GUI or -DPART_ENGINE"
#endif
