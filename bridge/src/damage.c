/* omarkable-panel: what a compositor frame really changed (see damage.h).
 * SPDX-License-Identifier: MIT */
#include "damage.h"

#include <string.h>

/* Same color: the alpha (X) byte of the frame is not part of the image. */
static inline int same(uint32_t a, uint32_t b) { return ((a ^ b) & 0x00FFFFFFu) == 0; }

int omk_damage_tighten(const uint32_t *shadow, int w, int h, const uint8_t *pixels, int stride, int y_invert,
                       struct omk_rect r, struct omk_rect *out) {
    int x0 = r.x < 0 ? 0 : r.x, y0 = r.y < 0 ? 0 : r.y;
    int x1 = r.x + r.w > w ? w : r.x + r.w, y1 = r.y + r.h > h ? h : r.y + r.h;
    if (x1 <= x0 || y1 <= y0) return 0;
    int minx = x1, maxx = x0 - 1, miny = -1, maxy = -1;
    for (int v = y0; v < y1; v++) {
        const uint32_t *old = shadow + (size_t)v * (size_t)w;
        int sv = y_invert ? h - 1 - v : v;
        const uint8_t *row = pixels + (size_t)sv * (size_t)stride;
        int a = x0, b = x1 - 1;
        uint32_t px;
        /* from the left to the first difference, then from the right to the last one */
        for (; a <= b; a++) {
            memcpy(&px, row + (size_t)a * 4, 4);
            if (!same(px, old[a])) break;
        }
        if (a > b) continue; /* this row did not change */
        for (; b > a; b--) {
            memcpy(&px, row + (size_t)b * 4, 4);
            if (!same(px, old[b])) break;
        }
        if (a < minx) minx = a;
        if (b > maxx) maxx = b;
        if (miny < 0) miny = v;
        maxy = v;
    }
    if (miny < 0) return 0;
    *out = (struct omk_rect){minx, miny, maxx - minx + 1, maxy - miny + 1};
    return 1;
}
