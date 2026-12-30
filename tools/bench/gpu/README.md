# GPU against CPU rendering (full mode)

The measurements behind docs/hardware.md section 2.3 (Graphics acceleration). Everything runs on the tablet, as root, in full mode, against the live session; the results of 2026-12-25 are in that section.

| File | What it does |
| --- | --- |
| `omk-sc-latency.c` | a second screencopy client built from the bridge's own `bridge/src/wl.c`: starts a trigger command (wtype, swaymsg) and times how long until the damaged frame is in its shm buffer; median, p90, max |
| `gpu-bench.sh` | latency for one typed key and for whole-output redraws, sway's and the bridge's CPU per key, the bridge's per-update time (needs `OMK_PANEL_ARGS="--verbose"`), the GPU's runtime PM state |
| `gpu-power.sh` | `tools/hw-probe/power-sample.sh` idle and while typing, 120 s each (battery full on the charger, docs/hardware.md section 8) |
| `gpu-apps.sh` | Omarchy Shell with software Qt Quick or its OpenGL backend (menu latency, CPU, memory), and Brave with and without the GPU (CPU, memory, whether its GPU process loads Mesa) |

Build the probe on any host with zig (no tablet library is needed):

```sh
zig cc -target aarch64-linux-gnu.2.36 -O2 -I bridge/src tools/bench/gpu/omk-sc-latency.c bridge/src/wl.c bridge/src/pixfmt.c -o omk-sc-latency
```

Copy the probe and the scripts (plus `tools/hw-probe/power-sample.sh`) into one folder on the tablet, then per renderer: set `OMK_RENDERER=pixman` or `gles2` in `/var/lib/omarkable/state/session.conf` (the GPU needs the `omarkable-gpu` kernel), `systemctl restart omarkable-session`, and run `bash gpu-bench.sh`, `bash gpu-power.sh`, `bash gpu-apps.sh shell software|gpu`, `bash gpu-apps.sh brave software|gpu`. Remove the `OMK_RENDERER` and `OMK_PANEL_ARGS` lines afterwards.

With `gles2`, sway offers screencopy frames as `XBGR8888`; bridge 0.2.0 and the probe as built from `bridge/src/wl.c` then accepted only `XRGB8888`/`ARGB8888`, so the session did not start. The 2026-12-25 runs used a local build of both with `XBGR8888`/`ABGR8888` accepted and red and blue swapped in the damaged part of each frame. Since bridge 0.5.2 (2026-12-29) that is in `bridge/src/pixfmt.c`, so the bridge and the probe take those frames as built, and Graphics acceleration On runs sway on `gles2` by itself (`OMK_RENDERER=auto`).
