# tools/bench

`perf/` holds the published benchmarks (docs/benchmarks.md and docs/benchmarks.json, which the website reads):

| File | Runs on | What |
|---|---|---|
| `perf/perf-tablet.py` | tablet, root, full mode | the restart poll (panel image until the bar is drawn), app launch to the first panel frame, memory, CPU idle, fio, Wi-Fi link facts, panel waveform times, pen latency (through `apps/pen/tests/pen-panel.py`) |
| `perf/perf-host.py` | computer | pushes the tablet side, drives restarts and the reMarkable-side switch, iperf3 against a peer computer, the CDN download, scp over the cable; holds a wake lock on the tablet throughout |
| `perf/perf-report.py` | computer | medians, methods and conditions into `docs/benchmarks.json`, rendered to `docs/benchmarks.md`; `--check` |
| `results/2026-12-25-perf/` | | `results.jsonl` (every run), `raw/` (systemd-analyze output) |

Disk encryption cost on the reMarkable Paper Pro; the results and the design built on them are in `docs/encryption.md`.

| File | Runs on | What |
|---|---|---|
| `build-modules.sh` | build VM | out-of-tree `loop.ko` (the stock kernel has none) and the Adiantum set, CRCs fixed to the running kernel |
| `crypt-bench.sh` | tablet, root | cryptsetup benchmark, argon2id unlock timing, fio on a file / loop / LUKS2, small-file untar, cleanup |
| `dropcache.py`, `readtree.py` | tablet | per-file cache drop and cold read for the small-file workload |
| `summarize.py` | host | tables (throughput, net CPU-seconds and joules per GB) from a results directory |
| `results/2026-12-24/` | | raw outputs: `cryptsetup-benchmark.txt`, `argon2.txt`, `argon2-attacker-cpu.txt`, `fio/*.json`, `raw/*` (stat and power samples), `summary.md` |

Rules: work only under `/home/root/omarkable/bench/`, insmod from `bench/modules/` (never `/lib/modules`), never touch a partition or stop xochitl, pull `bench/results/run/` after every step, end with `crypt-bench.sh cleanup`. Module binaries are never committed.
