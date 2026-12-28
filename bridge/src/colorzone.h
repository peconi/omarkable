/* omarkable-panel: where a quality pass uses the color waveform (host-testable, no engine or Wayland).
 * SPDX-License-Identifier: MIT
 *
 * A color pass is slower than a gray one (177 LCDIF frames in 2.07 s against 138 in 1.62 s) and the
 * engine starts no other update while it runs, so color goes only where the user asked for it. The
 * session sends four sets of rectangles in compositor buffer pixels (docs/bridge.md):
 *
 *   zones    always in color: the bar's strip when ticked, the windows of the color apps
 *   wall     the wallpaper: in color where no window covers it
 *   covers   the windows that are not color apps (a damage inside one stays black and white, even
 *            with a color wallpaper behind it)
 *   overlay  the shell's open menu or panel, above every window
 *
 * The bridge asks per damage rectangle, so the visible wallpaper never has to fit a fixed number of
 * zones (the session used to send the whole workspace instead once its pieces passed 16, and then a
 * terminal's every key drew in color). */
#ifndef OMK_COLORZONE_H
#define OMK_COLORZONE_H

#include "wl.h" /* struct omk_rect */

#define OMK_CZ_MAX_ZONES 16
#define OMK_CZ_MAX_WALL 4
#define OMK_CZ_MAX_COVERS 32
#define OMK_CZ_MAX_OVERLAY 4
/* Pieces one rectangle may break into; beyond that the rest stays gray (never a color pass by
 * accident). */
#define OMK_CZ_MAX_PIECES 64

struct omk_cz {
    struct omk_rect zones[OMK_CZ_MAX_ZONES];
    int n_zones;
    struct omk_rect wall[OMK_CZ_MAX_WALL];
    int n_wall;
    struct omk_rect covers[OMK_CZ_MAX_COVERS];
    int n_covers;
    struct omk_rect overlay[OMK_CZ_MAX_OVERLAY];
    int n_overlay;
};

struct omk_rect omk_cz_isect(struct omk_rect a, struct omk_rect b);
/* r minus z as up to four disjoint rectangles; returns how many. */
int omk_cz_subtract(struct omk_rect r, struct omk_rect z, struct omk_rect out[4]);
/* Appends to out[n..max) the parts of r outside every rectangle of cut[0..ncut); returns the new n.
 * Sets *overflow when they did not fit. */
int omk_cz_minus(struct omk_rect r, const struct omk_rect *cut, int ncut, struct omk_rect *out, int n, int max,
                 int *overflow);

/* Is any color source set at all? */
int omk_cz_any(const struct omk_cz *cz);

/* The parts of r that may be drawn in color, as disjoint rectangles in out (at most max): the
 * overlay, then the zones and the visible wallpaper (wall minus covers). Returns how many. */
int omk_cz_pieces(const struct omk_cz *cz, struct omk_rect r, struct omk_rect *out, int max);

/* What a change of the covers from old[0..nold) uncovered: the parts of the old covers no new cover
 * hides that may be drawn in color now (omk_cz_pieces with the new covers in cz). They need one color
 * pass, or a photo that a closed window uncovered stays gray. Returns how many (at most max). */
int omk_cz_uncovered(const struct omk_cz *cz, const struct omk_rect *old, int nold, struct omk_rect *out, int max);

#endif
