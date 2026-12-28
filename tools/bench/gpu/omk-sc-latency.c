/* omk-sc-latency: damage-to-screencopy latency of a wlroots compositor, as the panel bridge sees it.
 *
 *   omk-sc-latency [--count N] [--settle-ms MS] [--timeout-ms MS] -- CMD [ARGS...] [::: CMD2 ...]
 *
 * Connects like the panel bridge (wl.c, wl_shm screencopy with damage), waits until the output has
 * been quiet for --settle-ms, then N times: notes the time, starts the next trigger command (the
 * commands separated by ':::' are used in turn), and waits for the first screencopy frame that
 * follows. One line per update (latency from the trigger to the frame being ready in our shm
 * buffer, damaged area), then the median, 90th percentile and maximum. The trigger's own start-up
 * (fork and exec of wtype or swaymsg) is part of every number, the same for every renderer.
 * Build (any host with zig): zig cc -target aarch64-linux-gnu.2.36 -O2 -I bridge/src \
 *   tools/bench/gpu/omk-sc-latency.c bridge/src/wl.c -o omk-sc-latency
 * MIT License, part of omarkable (https://github.com/peconi/omarkable). */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "wl.h"

static long long now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

/* Waits up to ms for a frame; 1 frame (filled in), 0 timeout, <0 error. */
static int wait_frame(struct omk_wl *w, struct omk_frame *f, int ms) {
    long long end = now_us() + (long long)ms * 1000;
    for (;;) {
        omk_wl_flush(w);
        long long left = (end - now_us()) / 1000;
        if (left <= 0) return 0;
        struct pollfd p = {omk_wl_fd(w), POLLIN, 0};
        int r = poll(&p, 1, (int)left);
        if (r < 0 && errno != EINTR) return -2;
        if (r <= 0) continue;
        int d = omk_wl_dispatch(w, f);
        if (d == 1) return 1;
        if (d == -1) {
            if (omk_wl_capture(w, 1) < 0) return -2;
            continue;
        }
        if (d == -2) return -2;
    }
}

static int cmp_ll(const void *a, const void *b) {
    long long x = *(const long long *)a, y = *(const long long *)b;
    return x < y ? -1 : x > y;
}

int main(int argc, char **argv) {
    int count = 20, settle = 1500, timeout = 3000, i = 1;
    for (; i < argc; i++) {
        if (!strcmp(argv[i], "--count") && i + 1 < argc) count = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--settle-ms") && i + 1 < argc) settle = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--timeout-ms") && i + 1 < argc) timeout = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--")) { i++; break; }
        else { fprintf(stderr, "usage: omk-sc-latency [--count N] [--settle-ms MS] [--timeout-ms MS] -- CMD... [::: CMD...]\n"); return 2; }
    }
    if (i >= argc || count < 1 || count > 1000) { fprintf(stderr, "omk-sc-latency: no trigger command\n"); return 2; }
    /* split the trigger commands at ':::' */
    char **cmds[16]; int ncmd = 0;
    cmds[ncmd++] = &argv[i];
    for (int j = i; j < argc; j++)
        if (!strcmp(argv[j], ":::")) { argv[j] = NULL; if (ncmd < 16 && j + 1 < argc) cmds[ncmd++] = &argv[j + 1]; }
    signal(SIGCHLD, SIG_DFL);
    int err = 0;
    struct omk_wl *w = omk_wl_connect(NULL, 0, &err);
    if (!w) { fprintf(stderr, "omk-sc-latency: cannot connect (%d)\n", err); return 5; }
    struct omk_frame f;
    if (omk_wl_capture(w, 0) < 0 || wait_frame(w, &f, timeout) != 1) { fprintf(stderr, "omk-sc-latency: no first frame\n"); return 6; }
    printf("output %dx%d stride %d\n", f.width, f.height, f.stride);
    long long *lat = calloc((size_t)count, sizeof *lat);
    int got = 0;
    for (int n = 0; n < count; n++) {
        /* quiet output first: no frame for settle ms */
        if (omk_wl_capture(w, 1) < 0) return 7;
        int r;
        while ((r = wait_frame(w, &f, settle)) == 1)
            if (omk_wl_capture(w, 1) < 0) return 7;
        if (r < 0) return 7;
        /* the capture asked above is still pending: it completes on the trigger's damage */
        char **cmd = cmds[n % ncmd];
        long long t0 = now_us();
        pid_t pid = fork();
        if (pid == 0) {
            int dn = open("/dev/null", 1);
            if (dn >= 0) { dup2(dn, 1); dup2(dn, 2); }
            execvp(cmd[0], cmd);
            _exit(127);
        }
        r = wait_frame(w, &f, timeout);
        long long t1 = now_us();
        int st = 0;
        waitpid(pid, &st, 0);
        long long area = 0;
        if (f.full || f.n_damage == 0) area = (long long)f.width * f.height;
        else for (int k = 0; k < f.n_damage; k++) area += (long long)f.damage[k].w * f.damage[k].h;
        if (r == 1) {
            lat[got++] = t1 - t0;
            printf("update %d trigger %s latency_ms %.1f damage_rects %d damage_px %lld\n", n + 1, cmd[0],
                   (t1 - t0) / 1000.0, f.full ? 0 : f.n_damage, area);
        } else {
            printf("update %d trigger %s no frame within %d ms\n", n + 1, cmd[0], timeout);
        }
        fflush(stdout);
    }
    if (got) {
        qsort(lat, (size_t)got, sizeof *lat, cmp_ll);
        printf("summary updates %d median_ms %.1f p90_ms %.1f max_ms %.1f\n", got, lat[got / 2] / 1000.0,
               lat[(got * 9) / 10 < got ? (got * 9) / 10 : got - 1] / 1000.0, lat[got - 1] / 1000.0);
    }
    return got == count ? 0 : 1;
}
