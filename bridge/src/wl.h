/* omarkable-panel: minimal Wayland client for wlr-screencopy (wire protocol by hand).
 * SPDX-License-Identifier: MIT */
#ifndef OMK_WL_H
#define OMK_WL_H

#include <stdint.h>

struct omk_rect { int x, y, w, h; };

#define OMK_MAX_DAMAGE 64

struct omk_wl;

/* Connects to $WAYLAND_DISPLAY (name under $XDG_RUNTIME_DIR, or an absolute path),
 * binds wl_shm, the output (first one, or the one named output_name) and
 * zwlr_screencopy_manager_v1. Returns NULL and sets *err (5 connect, 6 missing globals). */
struct omk_wl *omk_wl_connect(const char *output_name, int verbose, int *err);

int omk_wl_fd(struct omk_wl *w);

/* A captured frame: pixels stay valid until the next omk_wl_capture call. */
struct omk_frame {
    const uint8_t *pixels; /* XRGB8888 or ARGB8888 little-endian: B, G, R, X (an XBGR8888 or ABGR8888
                            * frame arrives converted in every damaged row; other rows are not read) */
    int width, height, stride;
    int y_invert;
    int n_damage;          /* 0 with full = 1 means the whole frame */
    int full;
    struct omk_rect damage[OMK_MAX_DAMAGE];
};

/* Starts a capture. with_damage = 1 asks the compositor to wait for damage and report it
 * (screencopy v2+); 0 copies the next frame and reports it as fully damaged. overlay_cursor = 1
 * asks for the compositor's cursor in the frame (sway draws it only into frames that ask). */
int omk_wl_capture(struct omk_wl *w, int with_damage, int overlay_cursor);
/* Drops the pending capture, if any (its events are ignored from now on); start a new one next. */
void omk_wl_cancel(struct omk_wl *w);

/* Reads and dispatches pending events (call when the fd is readable).
 * Returns 1 when the frame is ready (filled in *f), 0 when nothing complete yet,
 * -1 when the capture failed (start a new one), -2 when the connection is gone. */
int omk_wl_dispatch(struct omk_wl *w, struct omk_frame *f);

/* Sends buffered requests. Returns 0 or -1. */
int omk_wl_flush(struct omk_wl *w);

#endif
