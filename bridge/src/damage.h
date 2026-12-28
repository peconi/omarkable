/* omarkable-panel: what a compositor frame really changed (host-testable, no engine or Wayland).
 * SPDX-License-Identifier: MIT
 *
 * Screencopy damage is often wider than the change: Omarchy Shell's bar reports most of its strip
 * when only the clock's digits change. A fast update of the whole reported rectangle redraws the
 * bar's colored items in black and white, so at the color level "bar" every clock tick then needed
 * a color pass, and the engine starts no other update while a color waveform runs (about 1 s; an app
 * update arriving meanwhile waited for it, docs/bridge.md). omk_damage_tighten shrinks a damage
 * rectangle to the pixels that differ from the bridge's shadow image, so an unchanged colored item
 * is never redrawn and never needs color again. */
#ifndef OMK_DAMAGE_H
#define OMK_DAMAGE_H

#include <stdint.h>

#include "wl.h" /* struct omk_rect */

/* r (in frame coordinates, clipped to the frame) shrunk to the bounding box of the pixels whose
 * color differs between the shadow image (w x h pixels, XRGB, row v at shadow + v * w) and the new
 * frame (rows of stride bytes, bottom-up when y_invert; the alpha byte is ignored). Returns 1 with
 * *out set, or 0 when nothing in r changed. */
int omk_damage_tighten(const uint32_t *shadow, int w, int h, const uint8_t *pixels, int stride, int y_invert,
                       struct omk_rect r, struct omk_rect *out);

#endif
