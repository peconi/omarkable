/* Host test of the bridge's wake lock (bridge/src/wakelock.c): the lock "omarkable-panel" is dropped on
 * every exit the bridge can see, not only at a normal exit. On the tablet (2026-12-26, bridge 0.4.1) the
 * shutdown watchdog's _exit ("engine shutdown took too long") skipped the atexit unlock, and the lock
 * kept the tablet from ever sleeping again. Each case runs in a child process against a scratch
 * directory standing in for /sys/power (regular files wake_lock and wake_unlock).
 *   bridge/tests/run.sh          -> "N passed, 0 failed"
 * SPDX-License-Identifier: MIT */
#include "wakelock.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int passed, failed;
#define CHECK(cond, ...)                                                                           \
    do {                                                                                           \
        if (cond) passed++;                                                                        \
        else { failed++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

#define NAME "omarkable-panel"
#define WD_MSG "omarkable-panel: engine shutdown took too long; exiting without it\n"

static char dir[256];

static void path(char *out, size_t n, const char *file) { snprintf(out, n, "%s/%s", dir, file); }

static void reset(void) {
    const char *files[] = {"wake_lock", "wake_unlock", "stderr"};
    for (int i = 0; i < 3; i++) {
        char p[300];
        path(p, sizeof p, files[i]);
        int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd >= 0) close(fd);
    }
}

static const char *slurp(const char *file) {
    static char buf[512];
    char p[300];
    path(p, sizeof p, file);
    buf[0] = 0;
    int fd = open(p, O_RDONLY);
    if (fd < 0) return buf;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    buf[n > 0 ? n : 0] = 0;
    return buf;
}

/* Runs body in a child (stderr into the scratch file, no core files); returns its wait status, or -1
 * when it is still running after limit_ms (then it is killed). */
static int run_child(void (*body)(void), int limit_ms) {
    fflush(stdout);
    pid_t pid = fork();
    if (pid == 0) {
        struct rlimit no_core = {0, 0};
        setrlimit(RLIMIT_CORE, &no_core);
        char p[300];
        path(p, sizeof p, "stderr");
        int fd = open(p, O_WRONLY | O_TRUNC);
        if (fd >= 0) dup2(fd, 2);
        body();
        _exit(99); /* body never returns */
    }
    int st = 0;
    for (int waited = 0; waited <= limit_ms; waited += 10) {
        pid_t r = waitpid(pid, &st, WNOHANG);
        if (r == pid) return st;
        struct timespec t = {0, 10 * 1000000L};
        nanosleep(&t, NULL);
    }
    kill(pid, SIGKILL);
    waitpid(pid, &st, 0);
    return -1;
}

static void start(void) {
    omk_wakelock_init(dir, NAME);
    omk_wakelock_take();
}

/* main.c's order: take, atexit release, guard crashes; then the case's own end */
static void start_like_main(void) {
    start();
    atexit(omk_wakelock_release);
    omk_wakelock_guard_crashes();
}

static void body_normal_exit(void) {
    start_like_main();
    exit(0);
}

/* The engine's shutdown at exit hangs: the watchdog ends the process. */
static void body_watchdog(void) {
    start_like_main();
    omk_wakelock_watchdog(1, WD_MSG, 0);
    for (;;) pause();
}

static void body_segv(void) {
    start_like_main();
    volatile int *p = NULL;
    *p = 1;
    for (;;) pause();
}

static void body_abort(void) {
    start_like_main();
    abort();
}

static void body_bus(void) {
    start_like_main();
    raise(SIGBUS);
    for (;;) pause();
}

static void body_kill(void) {
    start_like_main();
    raise(SIGKILL);
    for (;;) pause();
}

/* never took the lock: nothing written to wake_unlock (no stray unlock of a lock the launcher holds) */
static void body_not_taken(void) {
    omk_wakelock_init(dir, NAME);
    atexit(omk_wakelock_release);
    omk_wakelock_guard_crashes();
    omk_wakelock_watchdog(1, WD_MSG, 0);
    for (;;) pause();
}

/* released by hand before the watchdog fires: one unlock, not two (the file is emptied after the
 * first, so a second unlock would show) */
static void body_twice(void) {
    start_like_main();
    omk_wakelock_release();
    char p[300];
    path(p, sizeof p, "wake_unlock");
    int fd = open(p, O_WRONLY | O_TRUNC);
    if (fd >= 0) close(fd);
    omk_wakelock_watchdog(1, WD_MSG, 0);
    for (;;) pause();
}

int main(void) {
    snprintf(dir, sizeof dir, "%s/omk-wakelock.XXXXXX", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
    if (!mkdtemp(dir)) {
        printf("mkdtemp: %s\n", strerror(errno));
        return 1;
    }

    /* take */
    reset();
    omk_wakelock_init(dir, NAME);
    omk_wakelock_take();
    CHECK(!strcmp(slurp("wake_lock"), NAME), "take: wake_lock holds [%s], want " NAME, slurp("wake_lock"));
    CHECK(!strcmp(slurp("wake_unlock"), ""), "take: wake_unlock holds [%s], want nothing", slurp("wake_unlock"));
    omk_wakelock_release(); /* the children below start from a process that holds nothing */
    CHECK(!strcmp(slurp("wake_unlock"), NAME), "release: wake_unlock holds [%s], want " NAME, slurp("wake_unlock"));

    int st;
    reset();
    st = run_child(body_normal_exit, 3000);
    CHECK(st != -1 && WIFEXITED(st) && WEXITSTATUS(st) == 0, "normal exit: status %d", st);
    CHECK(!strcmp(slurp("wake_unlock"), NAME), "normal exit: wake_unlock holds [%s], want " NAME, slurp("wake_unlock"));

    reset();
    st = run_child(body_watchdog, 4000);
    CHECK(st != -1, "shutdown watchdog: the process still ran after 4 s");
    CHECK(st != -1 && WIFEXITED(st) && WEXITSTATUS(st) == 0, "shutdown watchdog: status %d, want exit 0", st);
    CHECK(!strcmp(slurp("wake_unlock"), NAME), "shutdown watchdog: wake_unlock holds [%s], want " NAME
          " (the lock outlived the bridge)", slurp("wake_unlock"));
    CHECK(!strcmp(slurp("stderr"), WD_MSG), "shutdown watchdog: stderr [%s], want its one line", slurp("stderr"));

    struct { void (*body)(void); int sig; const char *what; } crashes[] = {
        {body_segv, SIGSEGV, "SIGSEGV"}, {body_abort, SIGABRT, "abort"}, {body_bus, SIGBUS, "SIGBUS"},
    };
    for (int i = 0; i < 3; i++) {
        reset();
        st = run_child(crashes[i].body, 3000);
        CHECK(st != -1 && WIFSIGNALED(st) && WTERMSIG(st) == crashes[i].sig,
              "%s: status %d, want death by signal %d (still reported as the crash)", crashes[i].what, st,
              crashes[i].sig);
        CHECK(!strcmp(slurp("wake_unlock"), NAME), "%s: wake_unlock holds [%s], want " NAME, crashes[i].what,
              slurp("wake_unlock"));
    }

    /* SIGKILL cannot be caught: the lock stays, which is why the session releases it after a KILL */
    reset();
    st = run_child(body_kill, 3000);
    CHECK(st != -1 && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL, "SIGKILL: status %d", st);
    CHECK(!strcmp(slurp("wake_unlock"), ""), "SIGKILL: wake_unlock holds [%s] (cannot happen)", slurp("wake_unlock"));

    reset();
    st = run_child(body_not_taken, 4000);
    CHECK(st != -1 && WIFEXITED(st) && WEXITSTATUS(st) == 0, "never taken: status %d", st);
    CHECK(!strcmp(slurp("wake_unlock"), ""), "never taken: wake_unlock holds [%s], want nothing", slurp("wake_unlock"));

    reset();
    st = run_child(body_twice, 4000);
    CHECK(st != -1 && WIFEXITED(st) && WEXITSTATUS(st) == 0, "released, then watchdog: status %d", st);
    CHECK(!strcmp(slurp("wake_unlock"), ""), "released, then watchdog: wake_unlock holds [%s] after the first "
          "unlock, want nothing (a second unlock)", slurp("wake_unlock"));

    /* no sysfs at all (a host, a container): nothing fails */
    char gone[300];
    snprintf(gone, sizeof gone, "%s/absent", dir);
    omk_wakelock_init(gone, NAME);
    omk_wakelock_take();
    omk_wakelock_release();
    CHECK(1, "no sysfs");

    const char *files[] = {"wake_lock", "wake_unlock", "stderr"};
    for (int i = 0; i < 3; i++) {
        char p[300];
        path(p, sizeof p, files[i]);
        unlink(p);
    }
    rmdir(dir);
    printf("%d passed, %d failed\n", passed, failed);
    return failed != 0;
}
