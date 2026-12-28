/* omarkable-panel: the bridge's own kernel wake lock and the exits that must drop it.
 *
 * The bridge holds the wake lock "omarkable-panel" while it runs (docs/bridge.md, "Interface for the
 * launcher"). A lock left behind keeps the tablet from ever sleeping: in light mode the reMarkable OS
 * can no longer suspend, in full mode omarkable's own auto-sleep never fires. atexit() covers a normal
 * exit only, so every path that ends the process another way (the shutdown watchdog's _exit, a crash
 * in the engine) releases the lock itself, with nothing but open, write and close (async-signal-safe).
 * A SIGKILL cannot be seen here: whoever sends it releases the lock after it (the full session's
 * teardown, the light launcher's give_ui_back). Host test: bridge/tests/test-wakelock.c. */
#ifndef OMK_WAKELOCK_H
#define OMK_WAKELOCK_H

/* dir: the sysfs power directory holding wake_lock and wake_unlock (/sys/power; tests pass a scratch
 * directory). name: the lock's name. Call once, before anything else here. */
void omk_wakelock_init(const char *dir, const char *name);

/* Takes the lock (best effort: no sysfs, no lock, no error). */
void omk_wakelock_take(void);

/* Drops the lock if this process took it; a second call does nothing. Async-signal-safe. */
void omk_wakelock_release(void);

/* A fatal signal (SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT) drops the lock, then ends the process
 * with that signal's default action as before (the crash is still reported as the crash). */
void omk_wakelock_guard_crashes(void);

/* Shutdown watchdog: after secs seconds, msg (one line) to stderr, the lock dropped, _exit(code). */
void omk_wakelock_watchdog(unsigned secs, const char *msg, int code);

#endif
