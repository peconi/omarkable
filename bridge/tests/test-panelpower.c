/* Host test of the panel power-up on input (bridge/src/panelpower.c): a scratch directory stands in
 * for the G2194 driver's sysfs directory, a fake clock for CLOCK_MONOTONIC.
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "panelpower.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

static char dir[256], attr[512];

/* Writes made to the fake enable_nowait since the last call (the file is emptied). */
static int writes(void) {
    FILE *f = fopen(attr, "r");
    if (!f) return -1;
    int n = 0, c, prev = '\n';
    while ((c = fgetc(f)) != EOF) {
        if (c == '1' && prev == '\n') n++;
        prev = c;
    }
    fclose(f);
    f = fopen(attr, "w");
    if (f) fclose(f);
    return n;
}

static void setup(void) {
    snprintf(dir, sizeof dir, "%s/omk-pp-test.XXXXXX", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    if (!mkdtemp(dir)) { perror("mkdtemp"); exit(2); }
    char dev[400];
    snprintf(dev, sizeof dev, "%s/1-0048", dir);
    mkdir(dev, 0755);
    snprintf(dev, sizeof dev, "%s/driver", dir); /* a non-device entry, as sysfs has (bind, unbind, ...) */
    mkdir(dev, 0755);
    snprintf(attr, sizeof attr, "%s/1-0048/enable_nowait", dir);
    FILE *f = fopen(attr, "w");
    if (f) fclose(f);
}

static void cleanup(void) {
    unlink(attr);
    char p[400];
    snprintf(p, sizeof p, "%s/1-0048", dir);
    rmdir(p);
    snprintf(p, sizeof p, "%s/driver", dir);
    rmdir(p);
    rmdir(dir);
}

#define MS 1000LL

static void test_finds_the_attribute(void) {
    struct omk_pp pp;
    CHECK(omk_pp_init(&pp, dir) == 1, "enable_nowait found under the driver directory");
    CHECK(strstr(pp.path, "/1-0048/enable_nowait") != NULL, "path %s", pp.path);
    struct omk_pp none;
    CHECK(omk_pp_init(&none, "/nonexistent/g2194-regulator") == 0, "no driver: nothing found");
    CHECK(omk_pp_kick(&none, 100 * MS, 0) == 0, "no driver: a kick writes nothing and fails nothing");
}

static void test_kick_rate_limit(void) {
    struct omk_pp pp;
    omk_pp_init(&pp, dir);
    writes();
    long long t = 60000 * MS;
    CHECK(omk_pp_kick(&pp, t, 0) == 1, "pen comes near after a pause: enable_nowait written");
    CHECK(writes() == 1, "one write");
    CHECK(omk_pp_kick(&pp, t + 50 * MS, 0) == 0, "the pen touches 50 ms later: rate limit, no write");
    CHECK(omk_pp_kick(&pp, t + 199 * MS, 0) == 0, "199 ms: still within the rate limit");
    CHECK(writes() == 0, "no write inside 200 ms");
    CHECK(omk_pp_kick(&pp, t + 200 * MS, 0) == 1, "200 ms later (no update came): written again");
    CHECK(writes() == 1, "one more write");
    CHECK(pp.kicks == 2 && pp.skipped == 2, "counters kicks=%lu skipped=%lu", pp.kicks, pp.skipped);
}

static void test_no_kick_while_rails_are_up(void) {
    struct omk_pp pp;
    omk_pp_init(&pp, dir);
    writes();
    long long t = 100000 * MS;
    omk_pp_updated(&pp, t);
    CHECK(omk_pp_kick(&pp, t + 1000 * MS, 0) == 0, "1 s after an update the rails are up: no write");
    CHECK(omk_pp_kick(&pp, t + 19999 * MS, 0) == 0, "19.999 s after: still up");
    CHECK(writes() == 0, "no writes while the engine keeps the rails up");
    CHECK(omk_pp_kick(&pp, t + 20000 * MS, 0) == 1, "20 s after the last update: written");
    CHECK(writes() == 1, "one write");
}

static void test_no_kick_while_held_or_off(void) {
    struct omk_pp pp;
    omk_pp_init(&pp, dir);
    writes();
    CHECK(omk_pp_kick(&pp, 5000 * MS, 1) == 0, "panel held (sleep, rotation): no write");
    pp.enabled = 0;
    CHECK(omk_pp_kick(&pp, 6000 * MS, 0) == 0, "power-early off: no write");
    CHECK(writes() == 0, "nothing written");
    pp.enabled = 1;
    CHECK(omk_pp_kick(&pp, 7000 * MS, 0) == 1, "on again: written");
    CHECK(writes() == 1, "one write");
}

static void test_write_error_is_counted_not_retried(void) {
    struct omk_pp pp;
    omk_pp_init(&pp, dir);
    snprintf(pp.path, sizeof pp.path, "%s/missing/enable_nowait", dir);
    CHECK(omk_pp_kick(&pp, 9000 * MS, 0) == -1, "a failed write says so");
    CHECK(omk_pp_kick(&pp, 9050 * MS, 0) == 0, "and is not retried before the rate limit");
    CHECK(pp.errors == 1, "errors=%lu", pp.errors);
}

int main(void) {
    setup();
    test_finds_the_attribute();
    test_kick_rate_limit();
    test_no_kick_while_rails_are_up();
    test_no_kick_while_held_or_off();
    test_write_error_is_counted_not_retried();
    cleanup();
    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
