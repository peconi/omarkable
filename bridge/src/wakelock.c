/* The bridge's wake lock and the exits that must drop it (wakelock.h). */
#include "wakelock.h"

#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static char lock_path[256], unlock_path[256], lock_name[64];
static size_t name_len;
static volatile sig_atomic_t held;

static const char *wd_msg;
static size_t wd_len;
static int wd_code;

/* open, write, close: nothing else, so it may run in a signal handler */
static void put(const char *path) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t r = write(fd, lock_name, name_len);
    (void)r;
    close(fd);
}

void omk_wakelock_init(const char *dir, const char *name) {
    snprintf(lock_path, sizeof lock_path, "%s/wake_lock", dir);
    snprintf(unlock_path, sizeof unlock_path, "%s/wake_unlock", dir);
    snprintf(lock_name, sizeof lock_name, "%s", name);
    name_len = strlen(lock_name);
}

void omk_wakelock_take(void) {
    if (!name_len) return;
    put(lock_path);
    held = 1;
}

void omk_wakelock_release(void) {
    if (!held) return;
    held = 0;
    put(unlock_path);
}

/* SA_RESETHAND: the signal's default action is back on entry, so raise() ends the process as the crash
 * would have; SA_NODEFER lets that raise() through at once. */
static void on_fatal(int s) {
    omk_wakelock_release();
    raise(s);
}

void omk_wakelock_guard_crashes(void) {
    static const int sigs[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT};
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = on_fatal;
    sa.sa_flags = SA_RESETHAND | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; i++) sigaction(sigs[i], &sa, NULL);
}

/* _exit skips atexit, so the lock goes here (2026-12-26: it outlived a slow engine shutdown). */
static void on_alarm(int s) {
    (void)s;
    if (wd_len) {
        ssize_t r = write(2, wd_msg, wd_len);
        (void)r;
    }
    omk_wakelock_release();
    _exit(wd_code);
}

void omk_wakelock_watchdog(unsigned secs, const char *msg, int code) {
    wd_msg = msg;
    wd_len = msg ? strlen(msg) : 0;
    wd_code = code;
    signal(SIGALRM, on_alarm);
    alarm(secs);
}
