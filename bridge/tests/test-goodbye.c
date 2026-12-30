/* Host test of src/goodbye.c: the white frame at shutdown. The bridge clears the panel to white when the
 * system goes down (a long press of the power key, `systemctl poweroff` or `reboot`, the low-battery
 * shutdown), never on a session restart, and gives a page that is already white and full-refreshed (Settings
 * > Power off) no second flash. The systemctl it asks is a fake script here.
 * SPDX-License-Identifier: MIT */
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "goodbye.h"

static int pass, fail;
#define CHECK(c, msg) do { if (c) pass++; else { fail++; printf("FAIL %s\n", msg); } } while (0)

static char dir[256];

static const char *fake(const char *name, const char *body) {
    static char path[512];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "w");
    if (!f) return NULL;
    fprintf(f, "#!/bin/sh\n%s\n", body);
    fclose(f);
    chmod(path, 0755);
    return path;
}

static long long ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

int main(void) {
    const char *tmp = getenv("TMPDIR");
    snprintf(dir, sizeof dir, "%s/omk-goodbye.XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(dir)) { printf("FAIL mkdtemp\n0 passed, 1 failed\n"); return 1; }

    /* What systemd says while a power off, reboot, halt or kexec runs: "stopping". */
    CHECK(omk_bye_stopping("stopping"), "stopping is the system going down");
    CHECK(omk_bye_stopping("stopping\n"), "stopping with systemctl's newline");
    CHECK(omk_bye_stopping("  stopping "), "stopping with spaces around it");
    CHECK(!omk_bye_stopping("running"), "running (a session restart) is not stopping");
    CHECK(!omk_bye_stopping("degraded\n"), "degraded (a failed unit, a session restart) is not stopping");
    CHECK(!omk_bye_stopping("starting"), "starting is not stopping");
    CHECK(!omk_bye_stopping("maintenance"), "maintenance (rescue, emergency) is not stopping");
    CHECK(!omk_bye_stopping("stoppingx"), "a longer word is not stopping");
    CHECK(!omk_bye_stopping(""), "nothing is not stopping");
    CHECK(!omk_bye_stopping(NULL), "no answer is not stopping");

    /* The decision: only a system going down clears, only when enabled, never a white page twice. */
    CHECK(omk_bye_decide(1, 1, 0) == 1, "enabled, system stopping, panel not white: the white frame");
    CHECK(omk_bye_decide(1, 0, 0) == 0, "a session restart (system running): the panel is left as it is");
    CHECK(omk_bye_decide(0, 1, 0) == 0, "without --clear-at-shutdown (light mode): nothing drawn");
    CHECK(omk_bye_decide(1, 1, 1) == 0, "already a full-refreshed white page (Settings > Power off): no second flash");

    /* White means R, G and B at 255; the X byte does not count. */
    uint32_t img[6 * 4];
    for (int i = 0; i < 24; i++) img[i] = 0x00FFFFFFu;
    img[5] = 0xFFFFFFFFu;
    CHECK(omk_bye_rect_white(img, 6, 0, 0, 6, 4), "an all-white image (any X byte) is white");
    img[6 * 3 + 4] = 0x00FFFEFFu;
    CHECK(!omk_bye_rect_white(img, 6, 0, 0, 6, 4), "one pixel off white: not white");
    CHECK(omk_bye_rect_white(img, 6, 0, 0, 6, 3), "a rectangle without that pixel is white");
    CHECK(omk_bye_rect_white(img, 6, 0, 3, 4, 1), "the row's part before that pixel is white");
    CHECK(!omk_bye_rect_white(img, 6, 4, 3, 1, 1), "that pixel alone is not white");
    CHECK(omk_bye_rect_white(img, 6, 2, 2, 0, 5), "an empty rectangle is white");

    /* Asking systemd: the first word of the answer, whatever the exit status (stopping exits 1). */
    char out[32];
    const char *sc = fake("systemctl", "[ \"$1\" = is-system-running ] || exit 9\necho stopping\nexit 1");
    CHECK(omk_bye_query(sc, out, sizeof out, 2000) == 0 && !strcmp(out, "stopping"), "the query reads stopping");
    CHECK(omk_bye_stopping(out), "... which is stopping");
    sc = fake("systemctl-run", "echo running");
    CHECK(omk_bye_query(sc, out, sizeof out, 2000) == 0 && !strcmp(out, "running"), "the query reads running");
    CHECK(!omk_bye_stopping(out), "... which is not stopping");
    sc = fake("systemctl-env", "[ -z \"$HOME$PATH_OMK_TEST\" ] && echo clean || echo dirty");
    setenv("PATH_OMK_TEST", "x", 1);
    CHECK(omk_bye_query(sc, out, sizeof out, 2000) == 0 && !strcmp(out, "clean"), "systemctl runs with an empty environment");
    sc = fake("systemctl-none", "exit 1");
    CHECK(omk_bye_query(sc, out, sizeof out, 2000) == -1 && out[0] == 0, "no answer: -1, never stopping");
    long long t0 = ms();
    sc = fake("systemctl-hang", "exec sleep 5");
    int r = omk_bye_query(sc, out, sizeof out, 300);
    long long took = ms() - t0;
    CHECK(r == -1 && out[0] == 0, "a hung systemctl: -1 (the panel is left as it is)");
    CHECK(took < 1500, "a hung systemctl is given up after the timeout");
    snprintf(out, sizeof out, "x");
    CHECK(omk_bye_query("/nonexistent/systemctl", out, sizeof out, 500) == -1 && out[0] == 0,
          "no systemctl at all: -1");

    char cmd[512];
    snprintf(cmd, sizeof cmd, "rm -rf '%s'", dir);
    if (system(cmd) != 0) { /* scratch left behind: harmless */ }
    printf("%d passed, %d failed\n", pass, fail);
    return fail ? 1 : 0;
}
