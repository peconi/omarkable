/* omarkable-panel: where a quality pass uses the color waveform (see colorzone.h).
 * SPDX-License-Identifier: MIT */
#include "colorzone.h"

struct omk_rect omk_cz_isect(struct omk_rect a, struct omk_rect b) {
    int x0 = a.x > b.x ? a.x : b.x, y0 = a.y > b.y ? a.y : b.y;
    int x1 = a.x + a.w < b.x + b.w ? a.x + a.w : b.x + b.w;
    int y1 = a.y + a.h < b.y + b.h ? a.y + a.h : b.y + b.h;
    struct omk_rect r = {x0, y0, x1 - x0, y1 - y0};
    if (r.w < 0) r.w = 0;
    if (r.h < 0) r.h = 0;
    return r;
}

int omk_cz_subtract(struct omk_rect r, struct omk_rect z, struct omk_rect out[4]) {
    struct omk_rect i = omk_cz_isect(r, z);
    int n = 0;
    if (i.w <= 0 || i.h <= 0) {
        out[0] = r;
        return 1;
    }
    if (i.y > r.y) out[n++] = (struct omk_rect){r.x, r.y, r.w, i.y - r.y};
    if (i.y + i.h < r.y + r.h) out[n++] = (struct omk_rect){r.x, i.y + i.h, r.w, r.y + r.h - (i.y + i.h)};
    if (i.x > r.x) out[n++] = (struct omk_rect){r.x, i.y, i.x - r.x, i.h};
    if (i.x + i.w < r.x + r.w) out[n++] = (struct omk_rect){i.x + i.w, i.y, r.x + r.w - (i.x + i.w), i.h};
    return n;
}

int omk_cz_minus(struct omk_rect r, const struct omk_rect *cut, int ncut, struct omk_rect *out, int n, int max,
                 int *overflow) {
    struct omk_rect parts[OMK_CZ_MAX_PIECES], next[OMK_CZ_MAX_PIECES];
    int np = 0;
    if (r.w <= 0 || r.h <= 0) return n;
    parts[np++] = r;
    for (int c = 0; c < ncut && np > 0; c++) {
        int nn = 0;
        for (int k = 0; k < np; k++) {
            struct omk_rect s[4];
            int m = omk_cz_subtract(parts[k], cut[c], s);
            for (int j = 0; j < m; j++) {
                if (nn == OMK_CZ_MAX_PIECES) {
                    *overflow = 1; /* the rest stays gray: never a color pass by accident */
                    break;
                }
                next[nn++] = s[j];
            }
        }
        for (int k = 0; k < nn; k++) parts[k] = next[k];
        np = nn;
    }
    for (int k = 0; k < np; k++) {
        if (parts[k].w <= 0 || parts[k].h <= 0) continue;
        if (n == max) {
            *overflow = 1;
            break;
        }
        out[n++] = parts[k];
    }
    return n;
}

int omk_cz_any(const struct omk_cz *cz) { return cz->n_zones > 0 || cz->n_wall > 0 || cz->n_overlay > 0; }

/* Adds the parts of src (already clipped to the damage) outside the covers (when cut) and outside
 * what out[0..n) already holds, so no area is drawn twice. */
static int add_source(struct omk_rect src, const struct omk_cz *cz, int cut, struct omk_rect *out, int n, int max,
                      int *overflow) {
    struct omk_rect vis[OMK_CZ_MAX_PIECES];
    int nv = cut ? omk_cz_minus(src, cz->covers, cz->n_covers, vis, 0, OMK_CZ_MAX_PIECES, overflow)
                 : omk_cz_minus(src, cz->covers, 0, vis, 0, OMK_CZ_MAX_PIECES, overflow);
    struct omk_rect have[OMK_CZ_MAX_PIECES];
    int nh = n;
    for (int k = 0; k < n; k++) have[k] = out[k];
    for (int v = 0; v < nv; v++) n = omk_cz_minus(vis[v], have, nh, out, n, max, overflow);
    return n;
}

int omk_cz_pieces(const struct omk_cz *cz, struct omk_rect r, struct omk_rect *out, int max) {
    int n = 0, overflow = 0;
    if (max > OMK_CZ_MAX_PIECES) max = OMK_CZ_MAX_PIECES;
    if (r.w <= 0 || r.h <= 0) return 0;
    for (int o = 0; o < cz->n_overlay; o++) {
        struct omk_rect i = omk_cz_isect(r, cz->overlay[o]);
        if (i.w > 0 && i.h > 0) n = add_source(i, cz, 0, out, n, max, &overflow);
    }
    for (int z = 0; z < cz->n_zones; z++) {
        struct omk_rect i = omk_cz_isect(r, cz->zones[z]);
        if (i.w > 0 && i.h > 0) n = add_source(i, cz, 1, out, n, max, &overflow);
    }
    for (int w = 0; w < cz->n_wall; w++) {
        struct omk_rect i = omk_cz_isect(r, cz->wall[w]);
        if (i.w > 0 && i.h > 0) n = add_source(i, cz, 1, out, n, max, &overflow);
    }
    return n;
}

int omk_cz_uncovered(const struct omk_cz *cz, const struct omk_rect *old, int nold, struct omk_rect *out, int max) {
    int n = 0, overflow = 0;
    if (max > OMK_CZ_MAX_PIECES) max = OMK_CZ_MAX_PIECES;
    for (int o = 0; o < nold && n < max; o++) {
        struct omk_rect freed[OMK_CZ_MAX_PIECES];
        int nf = omk_cz_minus(old[o], cz->covers, cz->n_covers, freed, 0, OMK_CZ_MAX_PIECES, &overflow);
        for (int f = 0; f < nf && n < max; f++) {
            struct omk_rect p[OMK_CZ_MAX_PIECES], have[OMK_CZ_MAX_PIECES];
            int np = omk_cz_pieces(cz, freed[f], p, OMK_CZ_MAX_PIECES), nh = n;
            for (int k = 0; k < n; k++) have[k] = out[k];
            for (int k = 0; k < np; k++) n = omk_cz_minus(p[k], have, nh, out, n, max, &overflow);
        }
    }
    return n;
}
