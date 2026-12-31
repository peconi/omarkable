/* omarkable-panel: access to reMarkable's display engine (libqsgepaper.so).
 * SPDX-License-Identifier: MIT
 * The engine is proprietary and is loaded from the user's own tablet at run time;
 * nothing of it is linked or shipped. See engine.c for provenance. */
#ifndef OMK_ENGINE_H
#define OMK_ENGINE_H

#include <stdint.h>

/* EPScreenMode values (rmpp-display-notes, DISPLAY-STACK.md section 2). */
#define OMK_MODE_PEN 0
#define OMK_MODE_MONO 1
#define OMK_MODE_ANIMATION 2
#define OMK_MODE_UI 3
#define OMK_MODE_CONTENT 4

/* EPContentType values for the OS 3.27 swapBuffers. quill observed: 0 renders mono or
 * gray in every mode; 1 with modes 3, 4, 5 renders color. Codex 6.0 has no content-type
 * argument; the engine then decides from the pixels and the mode. */
#define OMK_CONTENT_MONO 0
#define OMK_CONTENT_COLOR 1

#define OMK_FLAG_FULL 0x01

/* EPFramebuffer::GhostControlMode (the 3.29.1.0 plugin's enum strings in order; its ghostControl
 * takes 1 as deferred and 0 and 3 at once, EPFramebufferAcep2's 2 and 3 its own bleach and factory
 * reset blink). */
#define OMK_GHOST_BLINK_NOW 0
#define OMK_GHOST_BLINK_LATER 1

struct omk_engine {
    uint8_t *pixels;   /* RGB32: bytes B, G, R, 0xFF */
    int width;         /* 1620 on the Paper Pro */
    int height;        /* 2160 */
    long stride;       /* bytes per line, 6528 */
    int format;        /* QImage::Format, 4 = RGB32 */
    int has_sync;      /* EPFramebufferSwtcon::sync() resolved */
    int has_temperature;
    int has_ghost;     /* EPFramebuffer::ghostControl(GhostControlMode) resolved */
    int swap_abi;      /* 3: swapBuffers(QRect, mode, flags) (Codex 6.0); 4: with content type (OS 3.27) */
    char qt_version[32];
    char library[512]; /* path of the engine that was loaded */
};

/* Loads the engine from vendor_dir (may be NULL) or the stock location and creates the
 * vendor framebuffer. Returns 0 on success; 3 = engine or Qt not found / ABI mismatch,
 * 4 = engine init failed. Prints one line per problem on stderr. */
int omk_engine_open(struct omk_engine *e, const char *vendor_dir, int verbose);

/* Queues an update of the panel rectangle. Returns 0 when the call was refused before
 * reaching the engine (empty rectangle, no engine). OS 3.27 engines return a token (quill and
 * rmpp-display-notes saw 2); the Codex 6.0 overload returns nothing, reported as 1. */
unsigned long omk_engine_swap(struct omk_engine *e, int x, int y, int w, int h,
                              int content, int mode, int flags);

/* Waits until the engine has drained its update queue. Returns microseconds waited,
 * or -1 when sync() is not available. */
long omk_engine_sync(struct omk_engine *e);

/* Panel temperature in degrees C as the engine reads it, or -1000 when unavailable. */
int omk_engine_temperature(struct omk_engine *e);

/* The engine's own ghost removal: EPFramebuffer::ghostControl(mode), a flash of what its framebuffer
 * holds. Returns 0, or -1 when the engine has none (has_ghost 0). */
int omk_engine_ghost(struct omk_engine *e, int mode);

/* Runs pending Qt events on the calling (main) thread. */
void omk_engine_pump(struct omk_engine *e);

#endif
