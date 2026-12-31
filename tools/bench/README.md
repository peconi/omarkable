# tools/bench

`battery/` is the repeatable battery bench (plans, the on-tablet runner, analysis and run-to-run comparison; docs/battery-tests.md).

`perf/` holds the published benchmarks (docs/benchmarks.md and docs/benchmarks.json, which the website reads):

| File | Runs on | What |
|---|---|---|
| `perf/perf-tablet.py` | tablet, root, full mode | the restart poll (panel image until the bar is drawn), app launch to the first panel frame, memory, CPU idle, fio, Wi-Fi link facts, panel waveform times, pen latency (through `apps/pen/tests/pen-panel.py`) |
| `perf/perf-host.py` | computer | pushes the tablet side, drives restarts and the reMarkable-side switch, iperf3 against a peer computer, the CDN download, scp over the cable; holds a wake lock on the tablet throughout |
| `perf/perf-report.py` | computer | medians, methods and conditions into `docs/benchmarks.json`, rendered to `docs/benchmarks.md`; `--check` |
| `results/2026-12-25-perf/` | | `results.jsonl` (every run), `raw/` (systemd-analyze output) |

Launch times depend several fold on the memory bus (docs/hardware.md 8.3): a cable to a computer or a charger holds it High (3000 MT/s), on battery it is Low (100 MT/s) until something asks for it, and `launch` starts the app with `swaymsg exec`, which is no input event, so the kernel's one-second input boost a real tap gives never comes. The published 2026-12-25 launch numbers ran on the cable (`busfreq_time_in_mode` High 100 % in that day's info record). So `launch` prints a `launch-conditions` line first (USB link, charger, CPU limit, power profile, busfreq's switch and its input boosts) and every run carries `bus_to_first` and `bus_low_share_to_first` (the bus from the start to the first frame); `--bus high` holds the bus High for the runs (busfreq `enable` 0) and puts back the value found afterwards. Compare only runs with the same conditions. Host test: `tests/test_perf_tablet.py`.

Disk encryption cost on the reMarkable Paper Pro; the results and the design built on them are in `docs/encryption.md`.

| File | Runs on | What |
|---|---|---|
| `build-modules.sh` | build VM | out-of-tree `loop.ko` (the stock kernel has none) and the Adiantum set, CRCs fixed to the running kernel |
| `crypt-bench.sh` | tablet, root | cryptsetup benchmark, argon2id unlock timing, fio on a file / loop / LUKS2, small-file untar, cleanup |
| `dropcache.py`, `readtree.py` | tablet | per-file cache drop and cold read for the small-file workload |
| `summarize.py` | host | tables (throughput, net CPU-seconds and joules per GB) from a results directory |
| `results/2026-12-24/` | | raw outputs: `cryptsetup-benchmark.txt`, `argon2.txt`, `argon2-attacker-cpu.txt`, `fio/*.json`, `raw/*` (stat and power samples), `summary.md` |

Rules: work only under `/home/root/omarkable/bench/`, insmod from `bench/modules/` (never `/lib/modules`), never touch a partition or stop xochitl, pull `bench/results/run/` after every step, end with `crypt-bench.sh cleanup`. Module binaries are never committed.
