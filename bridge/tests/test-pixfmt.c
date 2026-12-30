/* Host test of src/pixfmt.c: the frame formats the bridge takes and the red/blue swap that turns
 * the XBGR8888 frames of sway's GLES2 renderer into the bridge's XRGB8888 (B, G, R, X).
 * SPDX-License-Identifier: MIT */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "pixfmt.h"

static int pass, fail;
#define CHECK(c, msg) do { if (c) pass++; else { fail++; printf("FAIL %s\n", msg); } } while (0)

#define W 8
#define H 6
static uint8_t img[H * W * 4 + 64];
static const int STRIDE = W * 4 + 8; /* padded rows: the swap must keep to the width */

static void fill(void) {
    memset(img, 0xee, sizeof img);
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            uint8_t *p = img + y * STRIDE + x * 4;
            p[0] = 0x11; p[1] = 0x22; p[2] = 0x33; p[3] = 0x44; /* R, G, B, X in XBGR8888 */
        }
}
static int row_swapped(int y) {
    for (int x = 0; x < W; x++) {
        uint8_t *p = img + y * STRIDE + x * 4;
        if (!(p[0] == 0x33 && p[1] == 0x22 && p[2] == 0x11 && p[3] == 0x44)) return 0;
    }
    return 1;
}
static int row_plain(int y) {
    for (int x = 0; x < W; x++) {
        uint8_t *p = img + y * STRIDE + x * 4;
        if (!(p[0] == 0x11 && p[1] == 0x22 && p[2] == 0x33 && p[3] == 0x44)) return 0;
    }
    return 1;
}
static int padding_untouched(void) {
    for (int y = 0; y < H; y++)
        for (int b = W * 4; b < STRIDE && y * STRIDE + b < (int)sizeof img; b++)
            if (img[y * STRIDE + b] != 0xee) return 0;
    return 1;
}

int main(void) {
    /* formats: wl_shm 0 ARGB8888 and 1 XRGB8888 as they are; DRM fourcc XBGR8888 'XB24' and
     * ABGR8888 'AB24' with red and blue swapped; anything else refused */
    CHECK(omk_pixfmt_kind(0) == OMK_PIXFMT_NATIVE, "ARGB8888 taken as is");
    CHECK(omk_pixfmt_kind(1) == OMK_PIXFMT_NATIVE, "XRGB8888 taken as is");
    CHECK(omk_pixfmt_kind(0x34324258) == OMK_PIXFMT_SWAP_RB, "XBGR8888 (sway on GLES2) taken, red/blue swapped");
    CHECK(omk_pixfmt_kind(0x34324241) == OMK_PIXFMT_SWAP_RB, "ABGR8888 taken, red/blue swapped");
    CHECK(omk_pixfmt_kind(0x36314752) == OMK_PIXFMT_NONE, "RGB565 refused");
    CHECK(omk_pixfmt_kind(0x30335241) == OMK_PIXFMT_NONE, "ARGB2101010 refused");

    /* the whole frame */
    fill();
    int n = omk_pixfmt_to_xrgb(img, STRIDE, W, H, NULL, 0, 1);
    int all = 1; for (int y = 0; y < H; y++) all &= row_swapped(y);
    CHECK(n == H && all, "full frame: every row swapped");
    CHECK(padding_untouched(), "full frame: the row padding stays as it was");

    /* damage: whole rows of every damaged row, each row once even where rectangles overlap */
    fill();
    struct omk_rect d[3] = {{1, 1, 2, 2}, {2, 2, 3, 1}, {0, 2, 1, 1}};
    n = omk_pixfmt_to_xrgb(img, STRIDE, W, H, d, 3, 0);
    CHECK(n == 2, "overlapping damage on rows 1-2: two rows swapped");
    CHECK(row_plain(0) && row_swapped(1) && row_swapped(2) && row_plain(3) && row_plain(4) && row_plain(5),
          "only the damaged rows are swapped, each exactly once");
    CHECK(padding_untouched(), "damage: the row padding stays as it was");

    /* damage outside the buffer is clipped; an empty or negative rectangle swaps nothing */
    fill();
    struct omk_rect e[3] = {{0, 4, W, 10}, {0, -3, W, 2}, {0, 0, 0, 0}};
    n = omk_pixfmt_to_xrgb(img, STRIDE, W, H, e, 3, 0);
    CHECK(n == 2 && row_swapped(4) && row_swapped(5) && row_plain(0) && row_plain(3), "damage clipped to the frame");

    /* no damage and not full: nothing */
    fill();
    n = omk_pixfmt_to_xrgb(img, STRIDE, W, H, d, 0, 0);
    CHECK(n == 0 && row_plain(1), "no damage, not full: nothing swapped");

    printf("%d passed, %d failed\n", pass, fail);
    return fail ? 1 : 0;
}
