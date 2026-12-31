/* omarkable-panel: the panel's power chip up before the frame comes (host-testable).
 * SPDX-License-Identifier: MIT
 *
 * The e-paper PMIC (G2194, driver g2194-regulator) powers the panel's rails only when the
 * display engine swaps an update: the engine writes the driver's `enable_nowait` at swap time, and a
 * normal enable then polls power-good for up to 200 ms. After an update the engine keeps the rails up
 * for its power-down delay (vpdd_length, 30 s), so this costs only the first update after a pause:
 * the first ink of a stroke, the first key after reading. Pen input reaches our swap about 55 ms
 * after the event (libinput, sway, the app, screencopy), time in which the chip could be coming up.
 *
 * So the bridge writes `1` to enable_nowait itself when an update is likely: the pen comes into
 * proximity or touches down, a finger touches down, a key is pressed. The driver keeps the rails up
 * for 250 ms waiting for an update and turns them off again by itself when none comes (its own short
 * off timer); it refuses on a low battery (g2194_check_battery). The bridge adds:
 *   - no write while the rails are still up from the last update (rails_ms after it, below the
 *     engine's 30 s),
 *   - at most one write per rate_ms (a hovering pen, a burst of keys),
 *   - none while the panel is held (sleep, rotation),
 * and finds the attribute at start (no G2194, no writes: the simulator, a future board).
 * Host test: bridge/tests/test-panelpower.c. */
#ifndef OMK_PANELPOWER_H
#define OMK_PANELPOWER_H

struct omk_pp {
    char path[512]; /* .../enable_nowait, "" when there is none */
    int enabled;    /* control FIFO: power-early on|off */
    int rate_ms;    /* at most one write per this (default 200) */
    int rails_ms;   /* the rails count as up this long after an update (default 20000) */
    long long t_kick, t_update; /* us; 0 = never */
    unsigned long kicks, skipped, errors;
};

/* Defaults, then the first <drvdir>/<device>/enable_nowait (drvdir: the driver's sysfs directory,
 * /sys/bus/i2c/drivers/g2194-regulator; tests pass a scratch directory). Returns 1 found, 0 not. */
int omk_pp_init(struct omk_pp *pp, const char *drvdir);
/* A panel update was swapped at now (us). */
void omk_pp_updated(struct omk_pp *pp, long long now);
/* An input that is likely to draw (pen near or down, finger down, key press) at now. held: the panel
 * is held. Returns 1 when it wrote enable_nowait, 0 when it had no reason to, -1 on a write error. */
int omk_pp_kick(struct omk_pp *pp, long long now, int held);

#endif
