/* Host test of the session simulator's display engine (bridge/src/engine-sim.c): the panel states per
 * mode, the color tiles, ghosting, the simulated LCDIF frames in the interrupts file and the PNG.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#define _GNU_SOURCE
#include "engine.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int omk_engine_sim_flush(void);
int omk_engine_sim_state(int x, int y, int *g);

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

static struct omk_engine e;

static void fill(int x, int y, int w, int h, unsigned r, unsigned g, unsigned b) {
    for (int yy = y; yy < y + h; yy++)
        for (int xx = x; xx < x + w; xx++) {
            unsigned char *p = e.pixels + (size_t)yy * e.stride + (size_t)xx * 4;
            p[0] = (unsigned char)b; p[1] = (unsigned char)g; p[2] = (unsigned char)r; p[3] = 0xFF;
        }
}

static long long lcdif(const char *dir) {
    char p[512], line[256];
    snprintf(p, sizeof p, "%s/interrupts", dir);
    FILE *f = fopen(p, "r");
    long long v = -1;
    if (!f) return -1;
    while (fgets(line, sizeof line, f)) {
        char *c = strchr(line, ':');
        if (c && strstr(line, "imx-lcdif-crtc.0")) v = strtoll(c + 1, NULL, 10);
    }
    fclose(f);
    return v;
}

static int count_state(int x, int y, int w, int h, int s) {
    int n = 0;
    for (int yy = y; yy < y + h; yy++)
        for (int xx = x; xx < x + w; xx++) n += omk_engine_sim_state(xx, yy, NULL) == s;
    return n;
}

int main(void) {
    char dir[] = "/tmp/omk-engine-sim.XXXXXX";
    if (!mkdtemp(dir)) { perror("mkdtemp"); return 2; }
    setenv("OMK_SIM_DIR", dir, 1);
    setenv("XDG_RUNTIME_DIR", dir, 1);

    CHECK(omk_engine_open(&e, NULL, 0) == 0, "engine opens");
    CHECK(e.width == 1620 && e.height == 2160 && e.stride == 6528 && e.format == 4, "geometry of the real engine");
    CHECK(lcdif(dir) == 0, "interrupts file starts at 0, got %lld", lcdif(dir));
    CHECK(count_state(0, 0, 64, 64, 3) == 64 * 64, "the panel starts white");

    /* Fast (Animation): black and white only; a mid gray becomes one or the other. */
    fill(0, 0, 64, 64, 0, 0, 0);
    fill(64, 0, 64, 64, 128, 128, 128);
    CHECK(omk_engine_swap(&e, 0, 0, 128, 64, 0, OMK_MODE_ANIMATION, 0) == 1, "fast swap taken");
    CHECK(count_state(0, 0, 64, 64, 0) == 64 * 64, "black in fast mode is panel black");
    CHECK(count_state(64, 0, 64, 64, 1) + count_state(64, 0, 64, 64, 2) == 0, "fast mode has no gray states");
    long long f1 = lcdif(dir);
    CHECK(f1 >= 40 && f1 <= 44, "a fast partial counts about 44 LCDIF frames, got %lld", f1);

    /* Ghosting: black then white in fast mode leaves a trace; a quality pass clears most of it. */
    fill(0, 0, 64, 64, 255, 255, 255);
    omk_engine_swap(&e, 0, 0, 64, 64, 0, OMK_MODE_ANIMATION, 0);
    int g = 0;
    CHECK(omk_engine_sim_state(10, 10, &g) == 3 && g > 0, "fast black-to-white is white with a ghost (%d)", g);
    omk_engine_swap(&e, 0, 0, 64, 64, 0, OMK_MODE_UI, 0);
    int g2 = 0;
    omk_engine_sim_state(10, 10, &g2);
    CHECK(g2 < g, "a quality pass reduces the ghost (%d -> %d)", g, g2);

    /* UI mode, gray tile: four gray levels; a mid gray dithers between dark and light gray. */
    fill(256, 256, 64, 64, 128, 128, 128);
    omk_engine_swap(&e, 256, 256, 64, 64, 0, OMK_MODE_UI, 0);
    int dark = count_state(256, 256, 64, 64, 1), light = count_state(256, 256, 64, 64, 2);
    CHECK(dark > 0 && light > 0 && dark + light == 64 * 64, "mid gray: dark %d + light %d gray states", dark, light);
    CHECK(count_state(256, 256, 64, 64, 4) + count_state(256, 256, 64, 64, 5) == 0, "a gray tile holds no color");

    /* Content mode, color tiles: pure primaries become the panel's color states. */
    fill(512, 512, 32, 32, 255, 0, 0);
    fill(544, 512, 32, 32, 0, 0, 255);
    fill(576, 512, 32, 32, 0, 255, 0);
    fill(608, 512, 32, 32, 255, 255, 0);
    omk_engine_swap(&e, 512, 512, 128, 32, 1, OMK_MODE_CONTENT, 0);
    CHECK(count_state(512, 512, 32, 32, 5) == 32 * 32, "red block is the red state");
    CHECK(count_state(544, 512, 32, 32, 4) == 32 * 32, "blue block is the blue state");
    CHECK(count_state(576, 512, 32, 32, 6) == 32 * 32, "green block is the green state");
    CHECK(count_state(608, 512, 32, 32, 7) == 32 * 32, "yellow block is the yellow state");
    /* The same red block in fast mode never shows color. */
    fill(700, 700, 32, 32, 255, 0, 0);
    omk_engine_swap(&e, 700, 700, 32, 32, 1, OMK_MODE_ANIMATION, 0);
    CHECK(count_state(700, 700, 32, 32, 5) == 0, "fast mode drops color");

    /* A full refresh clears every ghost (built up first by fast black-white flips). */
    for (int k = 0; k < 6; k++) {
        fill(0, 0, 64, 64, 0, 0, 0);
        omk_engine_swap(&e, 0, 0, 64, 64, 0, OMK_MODE_ANIMATION, 0);
        fill(0, 0, 64, 64, 255, 255, 255);
        omk_engine_swap(&e, 0, 0, 64, 64, 0, OMK_MODE_ANIMATION, 0);
    }
    omk_engine_sim_state(10, 10, &g);
    CHECK(g >= 30, "fast flips build up a ghost (%d)", g);
    long long before_full = lcdif(dir);
    omk_engine_swap(&e, 0, 0, 1620, 2160, 0, OMK_MODE_UI, OMK_FLAG_FULL);
    omk_engine_sim_state(10, 10, &g);
    CHECK(g == 0, "full refresh clears the ghost, left %d", g);
    CHECK(lcdif(dir) > before_full, "the full refresh adds frames");
    CHECK(count_state(512, 512, 32, 32, 5) == 32 * 32, "a full refresh keeps the red block red");

    /* sync() waits for the simulated waveform; then nothing is pending. */
    long w = omk_engine_sync(&e);
    CHECK(w >= 0 && w < 3000000, "sync waits at most the longest waveform (%ld us)", w);

    /* The image: a PNG turned to the output (rotate 90 by default: 2160 x 1620). */
    CHECK(omk_engine_sim_flush() == 1, "flush writes the image");
    char p[600];
    snprintf(p, sizeof p, "%s/panel.png", dir);
    FILE *f = fopen(p, "rb");
    unsigned char h[24] = {0};
    if (f) { if (fread(h, 1, 24, f) != 24) memset(h, 0, sizeof h); fclose(f); }
    CHECK(!memcmp(h, "\x89PNG\r\n\x1a\n", 8), "panel.png has the PNG signature");
    unsigned wpx = (unsigned)h[16] << 24 | h[17] << 16 | h[18] << 8 | h[19];
    unsigned hpx = (unsigned)h[20] << 24 | h[21] << 16 | h[22] << 8 | h[23];
    CHECK(wpx == 2160 && hpx == 1620, "landscape image for rotate 90, got %ux%u", wpx, hpx);
    /* The bridge's status file decides the orientation. */
    snprintf(p, sizeof p, "%s/omarkable-panel.status", dir);
    f = fopen(p, "w");
    if (f) { fputs("rotate=0\n", f); fclose(f); }
    omk_engine_sim_flush();
    snprintf(p, sizeof p, "%s/panel.png", dir);
    f = fopen(p, "rb");
    memset(h, 0, sizeof h);
    if (f) { if (fread(h, 1, 24, f) != 24) memset(h, 0, sizeof h); fclose(f); }
    wpx = (unsigned)h[16] << 24 | h[17] << 16 | h[18] << 8 | h[19];
    CHECK(wpx == 1620, "portrait image for rotate 0, got width %u", wpx);
    snprintf(p, sizeof p, "%s/panel.json", dir);
    struct stat st;
    CHECK(stat(p, &st) == 0 && st.st_size > 20, "panel.json written");
    snprintf(p, sizeof p, "%s/updates.log", dir);
    CHECK(stat(p, &st) == 0 && st.st_size > 100, "updates.log written");

    /* A restarted engine continues the frame count (the interrupts file never goes back). */
    long long last = lcdif(dir);
    struct omk_engine e2;
    omk_engine_open(&e2, NULL, 0);
    CHECK(lcdif(dir) == last, "a new engine keeps the count %lld, got %lld", last, lcdif(dir));

    char cmd[600];
    snprintf(cmd, sizeof cmd, "rm -rf '%s'", dir);
    if (system(cmd) != 0) printf("warning: could not remove %s\n", dir);
    printf("%d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
