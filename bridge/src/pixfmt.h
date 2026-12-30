/* omarkable-panel: the screencopy frame formats the bridge takes.
 * SPDX-License-Identifier: MIT */
#ifndef OMK_PIXFMT_H
#define OMK_PIXFMT_H

#include <stdint.h>
#include "wl.h"

#define OMK_PIXFMT_NONE 0    /* refused */
#define OMK_PIXFMT_NATIVE 1  /* XRGB8888 / ARGB8888: B, G, R, X in memory, used as it is */
#define OMK_PIXFMT_SWAP_RB 2 /* XBGR8888 / ABGR8888: R, G, B, X in memory, red and blue swapped */

/* What a wl_shm format code is to the bridge (0 and 1 are wl_shm's ARGB8888 and XRGB8888, other
 * codes DRM fourcc). sway on the GLES2 renderer (Graphics acceleration on) offers XBGR8888. */
int omk_pixfmt_kind(uint32_t fmt);

/* Turns an XBGR8888/ABGR8888 frame into XRGB8888 in place: swaps red and blue in every buffer row a
 * damage rectangle touches (the whole row, so overlapping rectangles swap each row once), or in every
 * row with full = 1. Damage is in buffer coordinates, clipped to the frame. Returns the rows swapped. */
int omk_pixfmt_to_xrgb(uint8_t *pixels, int stride, int width, int height, const struct omk_rect *damage,
                       int n_damage, int full);

#endif
