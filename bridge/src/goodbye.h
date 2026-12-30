/* omarkable-panel: the last frame when the system goes down (docs/bridge.md, "The last frame at shutdown").
 * SPDX-License-Identifier: MIT
 *
 * E-ink keeps its last image with no power, so a tablet switched off by a long press of the power key
 * (logind's HandlePowerKeyLongPress), `systemctl poweroff` or `reboot`, or the low-battery shutdown kept
 * the desktop on the glass. With --clear-at-shutdown (the full session passes it) the bridge asks systemd
 * on its way out whether the system is going down and, if so, draws the whole panel white with one full
 * refresh and waits until the panel has finished it. A session restart (the system keeps running) leaves
 * the panel as it is, and a panel that already shows a white page cleaned by a full refresh (Settings >
 * Power off draws one) gets no second flash. The pure parts live here; host test:
 * bridge/tests/test-goodbye.c. */
#ifndef OMK_GOODBYE_H
#define OMK_GOODBYE_H

#include <stddef.h>
#include <stdint.h>

/* The systemctl the bridge asks (absolute: the session starts the bridge with env -i). */
#define OMK_BYE_SYSTEMCTL "/usr/bin/systemctl"

/* 1 when state (the output of `systemctl is-system-running`) is "stopping": a power off, reboot, halt or
 * kexec is queued or running. Any other state (running, degraded, starting, maintenance, nothing) is 0. */
int omk_bye_stopping(const char *state);

/* Runs `SYSTEMCTL is-system-running` with an empty environment and no signal blocked or ignored, for at
 * most timeout_ms, and puts the first word it printed into out (n bytes). Returns 0 when it printed a
 * word, -1 when it could not start, printed nothing or took too long (it is then killed). */
int omk_bye_query(const char *systemctl, char *out, size_t n, int timeout_ms);

/* 1 when every pixel of the w x h rectangle at x,y of an XRGB8888 image stride_px pixels wide is white
 * (the X byte is ignored). An empty rectangle is white. */
int omk_bye_rect_white(const uint32_t *px, int stride_px, int x, int y, int w, int h);

/* The decision at exit, 1 = draw the white frame: enabled (--clear-at-shutdown), the system is stopping,
 * and the panel does not already show a white page cleaned by a full refresh. */
int omk_bye_decide(int enabled, int stopping, int panel_white);

#endif
