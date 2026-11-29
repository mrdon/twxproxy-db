# build-gui.mk: FPC/LCL build of the TWX27 GUI program (apps/twxproxy, Phase 4). Runs INSIDE the
# twx/toolchain container with the repo at /work, like build.mk (which it does not touch):
#
#   docker run --rm --user $(id -u):$(id -g) -e HOME=/tmp/home -v "$PWD":/work -w /work \
#     twx/toolchain make -f build-gui.mk all
#   (or, on the host: make -f build-gui.mk docker-all)
#
#   make -f build-gui.mk all     twxproxy for linux-x86_64 (gtk2 and qt6) and win64 (win32 ws)
#   make -f build-gui.mk gtk2 | qt6 | win64
#   make -f build-gui.mk clean
#
# Outputs: out/bin/linux-x86_64/twxproxy-gtk2, twxproxy-qt6, twxproxy (= the LINUX_WS build, qt6),
# out/bin/win64/twxproxy.exe. Units in out/lib/<target>-<ws>/twxproxy/.
#
# The LCL is used precompiled from the image (Lazarus 4.8; the Dockerfile builds LCL for linux
# gtk2/qt6 and win64/win32 as root), so nothing is ever written under /usr/share/lazarus: plain
# fpc with the LCL unit directories, no lazbuild (lazbuild would re-check and try to rebuild the
# packages for a different option set).

FPC     ?= fpc
SRC     := Source/TWX27
OUT     := out
FPCCFG  := @$(SRC)/twx.cfg
LAZ     ?= /usr/share/lazarus/4.8.0
# Linux product widgetset (docs/decisions.md: Qt6); gtk2 stays buildable as a secondary target
LINUX_WS ?= qt6
# extra fpc options, e.g. FPCOPT=-gl for line info in backtraces
FPCOPT ?=

# core, then the GUI units, then the LCL
CORE_PATHS := -Fu$(SRC)/core -Fu$(SRC)/plat -Fi$(SRC)/core -Fu$(SRC)/third_party/lnet
GUI_PATHS  := -Fu$(SRC)/gui -Fi$(SRC)/gui

# lcl_paths(fpc-target-dir, widgetset)
lcl_paths = -Fu$(LAZ)/lcl/units/$(1) -Fu$(LAZ)/lcl/units/$(1)/$(2) \
            -Fu$(LAZ)/components/lazutils/lib/$(1) -dLCL -dLCL$(2)

.PHONY: all gtk2 qt6 win64 layoutcheck clean docker-all FORCE
all: gtk2 qt6 win64

gtk2: $(OUT)/bin/linux-x86_64/twxproxy-gtk2
qt6:  $(OUT)/bin/linux-x86_64/twxproxy-qt6
win64: $(OUT)/bin/win64/twxproxy.exe
ifeq ($(LINUX_WS),gtk2)
gtk2: $(OUT)/bin/linux-x86_64/twxproxy
else
qt6: $(OUT)/bin/linux-x86_64/twxproxy
endif

# gui_rule(output, os, cpu, fpc-target-dir, widgetset, extra flags[, unit dir tag (default: widgetset)])
define gui_rule
$(1): FORCE
	@mkdir -p $$(@D) $(OUT)/lib/$(4)-$(or $(7),$(5))/twxproxy
	$(FPC) $(FPCCFG) -T$(2) -P$(3) $(6) $(FPCOPT) \
	  -FU$(OUT)/lib/$(4)-$(or $(7),$(5))/twxproxy $(CORE_PATHS) $(GUI_PATHS) \
	  $(call lcl_paths,$(4),$(5)) \
	  -o$$@ $(SRC)/apps/twxproxy/twxproxy.lpr
endef

$(eval $(call gui_rule,$(OUT)/bin/linux-x86_64/twxproxy-gtk2,linux,x86_64,x86_64-linux,gtk2,))
$(eval $(call gui_rule,$(OUT)/bin/linux-x86_64/twxproxy-qt6,linux,x86_64,x86_64-linux,qt6,))
$(eval $(call gui_rule,$(OUT)/bin/win64/twxproxy.exe,win64,x86_64,x86_64-win64,win32,-WG))

# test build only: measures every caption and exits (gui/LayoutCheck.pas, tests/gui/check_clipping.py)
layoutcheck: $(OUT)/bin/linux-x86_64/twxproxy-qt6-layoutcheck
$(eval $(call gui_rule,$(OUT)/bin/linux-x86_64/twxproxy-qt6-layoutcheck,linux,x86_64,x86_64-linux,qt6,-dTWXP_LAYOUTCHECK,qt6-layoutcheck))

$(OUT)/bin/linux-x86_64/twxproxy: $(OUT)/bin/linux-x86_64/twxproxy-$(LINUX_WS)
	cp -f $< $@

clean:
	rm -rf $(OUT)/lib/*-gtk2/twxproxy $(OUT)/lib/*-qt6/twxproxy $(OUT)/lib/*-win32/twxproxy \
	  $(OUT)/lib/*-qt6-layoutcheck/twxproxy $(OUT)/bin/linux-x86_64/twxproxy-qt6-layoutcheck \
	  $(OUT)/bin/linux-x86_64/twxproxy $(OUT)/bin/linux-x86_64/twxproxy-gtk2 \
	  $(OUT)/bin/linux-x86_64/twxproxy-qt6 $(OUT)/bin/win64/twxproxy.exe

# host convenience: the same build in the toolchain image (with the layout-check test build)
docker-all:
	docker run --rm --name twxg-build-$$$$ --user $$(id -u):$$(id -g) -e HOME=/tmp/home \
	  -v "$(CURDIR)":/work -w /work twx/toolchain make -f build-gui.mk all layoutcheck

# host-side GUI tests (docker on the host; build first with docker-all):
#   test-replay-gui        T3/T5/T6 replay goldens through the GUI program, Qt6 under Xvfb
#   test-replay-gui-win64  the same with twxproxy.exe under Wine
#   check-clipping         every caption fits its control (Qt6, tests/gui/check_clipping.py)
#   test-t4-gui            T4 settings goldens loaded and saved by the GUI program (Qt6)
.PHONY: test-replay-gui test-replay-gui-win64 check-clipping test-t4-gui
test-replay-gui:
	python3 tests/gui/replay_gui.py run --target linux --out out/replay-gui/linux-run
test-replay-gui-win64:
	python3 tests/gui/replay_gui.py run --target win64 --out out/replay-gui/win64-run
check-clipping:
	python3 tests/gui/check_clipping.py
test-t4-gui:
	python3 tests/gui/t4_gui.py

FORCE:
