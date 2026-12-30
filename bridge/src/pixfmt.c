/* omarkable-panel: the screencopy frame formats the bridge takes (see pixfmt.h).
 * SPDX-License-Identifier: MIT */
#include "pixfmt.h"

#include <stddef.h>

#define SHM_ARGB8888 0u
#define SHM_XRGB8888 1u
#define FOURCC(a, b, c, d) ((uint32_t)(a) | ((uint32_t)(b) << 8) | ((uint32_t)(c) << 16) | ((uint32_t)(d) << 24))

int omk_pixfmt_kind(uint32_t fmt) {
    if (fmt == SHM_ARGB8888 || fmt == SHM_XRGB8888) return OMK_PIXFMT_NATIVE;
    if (fmt == FOURCC('X', 'B', '2', '4') || fmt == FOURCC('A', 'B', '2', '4')) return OMK_PIXFMT_SWAP_RB;
    return OMK_PIXFMT_NONE;
}

static void swap_row(uint8_t *p, int width) {
    for (int x = 0; x < width; x++, p += 4) {
        uint8_t t = p[0];
        p[0] = p[2];
        p[2] = t;
    }
}

int omk_pixfmt_to_xrgb(uint8_t *pixels, int stride, int width, int height, const struct omk_rect *damage,
                       int n_damage, int full) {
    int rows = 0;
    if (!pixels || width <= 0 || height <= 0) return 0;
    for (int y = 0; y < height; y++) {
        int hit = full;
        for (int i = 0; !hit && i < n_damage; i++) {
            const struct omk_rect *r = &damage[i];
            if (r->w > 0 && r->h > 0 && y >= r->y && y < r->y + r->h) hit = 1;
        }
        if (!hit) continue;
        swap_row(pixels + (size_t)y * (size_t)stride, width);
        rows++;
    }
    return rows;
}
