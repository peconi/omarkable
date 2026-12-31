# Battery tests (full mode, on battery)

The repeatable battery bench: the same phases, the same way, after every kernel, power, sleep or settings change, and a phase-by-phase comparison with the last baseline. The method, the controls and the pitfalls are in docs/battery-tests.md.

| File | Runs on | What it does |
| --- | --- | --- |
| `plans/quick.plan`, `plans/full.plan`, `plans/sleep.plan`, `plans/wifips.plan` | | one line per phase: name, profile, light step, workload, settle and measure seconds (about 45 min, 1 h 40 min, 8 h and 1 h 25 min; `wifips` is the Wi-Fi power save A/B through two Wake-on-LAN sleeps, docs/battery-tests.md) |
| `plan.py` | both | reads and checks a plan; its time and its setting changes |
| `runner.py` | tablet, root, full mode | the run: the gauge's coulomb counter (QH:QL through i2c-dev) at each phase's start and end and with the gauge log every 2 s, settings through omarkable's commands, the workloads (omawrite typing, KOReader EPUB and PDF page turns with the panel's frame times), sleeps, A/B runs (a developer switch or any two settings, A B A B with 30 s settles; the slumber arm without the runner's wake lock, its end and the page turns on `CLOCK_BOOTTIME_ALARM` timers), metadata; puts back what it found (an A/B run's switch too) at the end, on a failure or a signal; refuses a plugged-in tablet; stops at the PIN lock during a workload |
| `run.sh` | computer | `--plan NAME` or `--ab SWITCH --workload W --minutes N --cycles K [--period S]`: copies the runner, starts it detached, polls rarely, fetches the raw data to `~/.local/state/omarkable/bench/battery/` and the summary to `results/` |
| `battbench.py` | computer | `plan`, `analyze` (mW, 95 % interval, hours from 100 %, energy per keystroke or page turn, latency, sleep draw, flags), `compare` (better, worse or same within the noise), `ab-plan` and `size` (an A/B run's schedule, and the cycles a precision needs), `import-legacy`; an A/B run's verdict (B - A with its 95 % interval from the paired differences) |
| `results/` | | one summary per run (aggregates only: no network names, no file names), the first the battery2 lane's run of 2026-12-30 |
| `tests/test_battbench.py` | computer | the host tests (in `tools/test-all.sh`) |

```sh
tools/bench/battery/run.sh --plan quick --pdf BOOK.pdf --no-wait [--wifi]
tools/bench/battery/run.sh --fetch ID
python3 tools/bench/battery/battbench.py compare tools/bench/battery/results/BASELINE.json tools/bench/battery/results/NEW.json
python3 tools/bench/battery/battbench.py size --target-mw 50
tools/bench/battery/run.sh --ab draw-once --workload typing --minutes 5 --cycles 5 --no-wait
```
