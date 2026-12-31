# omarkable-panel: plain C, glibc only (the display engine and Qt are dlopen()ed at run time).
# Native:  make -C bridge            (on an aarch64 Linux host, e.g. inside the chroot)
# Docker:  bridge/build.sh           (linux/arm64 Debian bookworm, glibc 2.36)
# Sim:     make -C bridge sim        the session simulator's bridge (tools/sim, docs/simulator.md):
#                                    the same main.c with src/engine-sim.c instead of reMarkable's
#                                    engine, plus zlib; never shipped, never in dist/
CC ?= cc
STRIP ?= strip
CFLAGS ?= -O2 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -fno-strict-aliasing
# -rdynamic exports the QImage constructor hooks from the executable (see src/engine.c).
LDFLAGS ?= -rdynamic
LDLIBS ?= -ldl -lpthread

SRC = src/main.c src/engine.c src/wl.c src/refresh.c src/damage.c src/wakelock.c src/colorzone.c src/cursor.c src/pixfmt.c src/goodbye.c src/settle.c src/panelpower.c src/directink.c src/feat.c
HDR = src/engine.h src/wl.h src/refresh.h src/damage.h src/wakelock.h src/colorzone.h src/cursor.h src/pixfmt.h src/goodbye.h src/settle.h src/panelpower.h src/directink.h src/feat.h
OUT = dist/aarch64/omarkable-panel

SIM_SRC = src/main.c src/engine-sim.c src/wl.c src/refresh.c src/damage.c src/wakelock.c src/colorzone.c src/cursor.c src/pixfmt.c src/goodbye.c src/settle.c src/panelpower.c src/directink.c src/feat.c
SIM_OUT ?= build-sim/omarkable-panel-sim

all: $(OUT)

$(OUT): $(SRC) $(HDR)
	mkdir -p $(dir $(OUT))
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LDFLAGS) $(LDLIBS)
	$(STRIP) $@

sim: $(SIM_OUT)

$(SIM_OUT): $(SIM_SRC) $(HDR)
	mkdir -p $(dir $(SIM_OUT))
	$(CC) $(CFLAGS) -o $@ $(SIM_SRC) $(LDLIBS) -lz

clean:
	rm -f $(OUT)

clean-sim:
	rm -f $(SIM_OUT)

.PHONY: all sim clean clean-sim
