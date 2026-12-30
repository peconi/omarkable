/* omarkable-panel: the last frame when the system goes down (see goodbye.h).
 * SPDX-License-Identifier: MIT */
#define _GNU_SOURCE
#include "goodbye.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int is_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }

int omk_bye_stopping(const char *state) {
    if (!state) return 0;
    while (is_space(*state)) state++;
    static const char word[] = "stopping";
    if (strncmp(state, word, sizeof word - 1)) return 0;
    char after = state[sizeof word - 1];
    return after == 0 || is_space(after);
}

static long long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

int omk_bye_query(const char *systemctl, char *out, size_t n, int timeout_ms) {
    if (!out || n < 2 || !systemctl) return -1;
    out[0] = 0;
    int fd[2];
    if (pipe(fd) < 0) return -1;
    fcntl(fd[0], F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t fa;
    posix_spawnattr_t at;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, fd[1], 1);
    posix_spawn_file_actions_addclose(&fa, fd[1]);
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    posix_spawnattr_init(&at);
    /* The bridge blocks its signals (they are read from a signalfd) and ignores SIGPIPE; systemctl gets
     * neither. */
    sigset_t none, dfl;
    sigemptyset(&none);
    sigemptyset(&dfl);
    int sigs[] = {SIGTERM, SIGINT, SIGHUP, SIGUSR1, SIGUSR2, SIGPIPE, SIGALRM, SIGCHLD};
    for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; i++) sigaddset(&dfl, sigs[i]);
    posix_spawnattr_setsigmask(&at, &none);
    posix_spawnattr_setsigdefault(&at, &dfl);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    char *argv[] = {(char *)"systemctl", (char *)"is-system-running", NULL};
    char *envp[] = {NULL};
    pid_t pid = -1;
    int rc = posix_spawn(&pid, systemctl, &fa, &at, argv, envp);
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&at);
    close(fd[1]);
    if (rc != 0) {
        close(fd[0]);
        return -1;
    }
    size_t len = 0;
    int eof = 0;
    long long deadline = now_ms() + (timeout_ms > 0 ? timeout_ms : 0);
    while (len < n - 1) {
        long long left = deadline - now_ms();
        if (left <= 0) break;
        struct pollfd p = {fd[0], POLLIN, 0};
        int pr = poll(&p, 1, (int)left);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;
        ssize_t r = read(fd[0], out + len, n - 1 - len);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) {
            eof = 1;
            break;
        }
        len += (size_t)r;
    }
    close(fd[0]);
    out[len] = 0;
    int st;
    if (waitpid(pid, &st, WNOHANG) == 0) {
        /* Still running: a hung systemctl must not hold the bridge (the system is going down or the
         * session restarts; either way nothing waits for it). Grace of 100 ms after an end of output. */
        if (eof) {
            for (int i = 0; i < 10 && waitpid(pid, &st, WNOHANG) == 0; i++) usleep(10000);
        }
        if (kill(pid, 0) == 0) kill(pid, SIGKILL);
        waitpid(pid, &st, 0);
    }
    if (!eof && len < n - 1) {
        out[0] = 0; /* took too long: an unfinished answer counts as none */
        return -1;
    }
    /* The first word. */
    char *s = out;
    while (is_space(*s)) s++;
    size_t w = 0;
    while (s[w] && !is_space(s[w])) w++;
    memmove(out, s, w);
    out[w] = 0;
    return w ? 0 : -1;
}

int omk_bye_rect_white(const uint32_t *px, int stride_px, int x, int y, int w, int h) {
    if (w <= 0 || h <= 0) return 1;
    if (!px) return 0;
    for (int v = y; v < y + h; v++) {
        const uint32_t *row = px + (size_t)v * (size_t)stride_px + x;
        for (int u = 0; u < w; u++)
            if ((row[u] & 0x00FFFFFFu) != 0x00FFFFFFu) return 0;
    }
    return 1;
}

int omk_bye_decide(int enabled, int stopping, int panel_white) {
    return enabled && stopping && !panel_white;
}
