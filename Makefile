# twxproxy-db: everything runs in Docker (see CLAUDE.md, docs/port-plan.md §6).
# Host requirements: docker (with compose v2) and make.

# JOBS = instances run at once by the parallel test targets (default: a quarter of the cores, at most 8; JOBS=1 = serial).
# Every parallel instance is a private stack/container named twxpar-<PAR_ID or random>-*, with no published port, removed
# on exit/interrupt; the shared `twx` project (make up) is never used or touched by them. See tests/replay/README.md.
# TWX_IMG_PREFIX (default twx) names the original's images: twx/twx-original[-pinned]; use e.g. TWX_IMG_PREFIX=twxpar to
# build and test a candidate image without retagging the shared ones.
JOBS ?=
export JOBS
TWX_IMG_PREFIX ?= twx
export TWGS_IMAGE ?= twx/twgs
# Optional offline TWGS registration: the owner's gitignored .env, mounted read-only into the twgs container at run time.
ifneq ($(wildcard $(CURDIR)/.env),)
export TWGS_SECRET_FILE ?= $(CURDIR)/.env
endif
export TWX_PORT_IMAGE ?= twx/twx-port
export TWX_ORIG_IMAGE := $(TWX_IMG_PREFIX)/twx-original
export TWX_ORIG_PINNED_IMAGE := $(TWX_IMG_PREFIX)/twx-original-pinned

COMPOSE  := HOST_UID=$(shell id -u) HOST_GID=$(shell id -g) docker compose -f docker/compose.yaml
UIDGID   := $(shell id -u):$(shell id -g)
# Host-wide limit on heavy containers (Wine, Xvfb+GUI): every launcher goes through tests/lib/with_slots.py or slots.py
# (TWX_MAX_SLOTS, default max(4, cores/3); `make slots` shows who holds them). The Linux build/test step takes one slot.
SLOTS    := python3 $(CURDIR)/tests/lib/with_slots.py
RUN_TC   := $(SLOTS) 1 --label toolchain-make -- docker run --rm --user $(UIDGID) -e HOME=/tmp/home -v "$(CURDIR)":/work -w /work twx/toolchain

PHONY_TIERS := check check-full check-live
.PHONY: $(PHONY_TIERS) slots help images image-toolchain image-wine-base image-twx-original image-twx-original-pinned image-twgs image-twx-port \
        build test up down reset-twgs verify-twgs-scenario test-oracle test-t4-original verify-headless verify-scripts verify-gui verify-gui-scripts golden shell package \
        replay-record replay-goldens replay-scn-record replay-scn-study replay-scn-goldens test-replay-oracle test-replay-port test-t1-wine test-replay-gui

help:
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/'

slots: ## host-wide test slots: limit, who holds them, who waits (TWX_MAX_SLOTS)
	@python3 tests/lib/slots.py status

## --- images -----------------------------------------------------------------
images: image-toolchain image-wine-base image-twx-original image-twx-original-pinned image-twgs image-twx-port ## build all Docker images

image-toolchain:
	docker build -t twx/toolchain docker/toolchain

image-wine-base:
	docker build -t twx/wine-base docker/wine-base

image-twx-original: image-wine-base
	docker build -t $(TWX_ORIG_IMAGE) -f docker/twx-original/Dockerfile \
	  --build-context oracle=oracle --build-context msi=msi docker/twx-original

image-twx-original-pinned: ## oracle with a pinnable clock (libfaketime, replay goldens)
	@docker image inspect $(TWX_ORIG_IMAGE) >/dev/null 2>&1 || $(MAKE) image-twx-original
	docker build -t $(TWX_ORIG_PINNED_IMAGE) --build-arg BASE=$(TWX_ORIG_IMAGE) docker/twx-original-pinned

image-twgs: image-wine-base
	@test -d vendor/twgs/installed || { echo "vendor/twgs/installed missing: see vendor/README.md (ask the owner)"; exit 1; }
	docker build -t twx/twgs -f docker/twgs/Dockerfile \
	  --build-context vendor=vendor/twgs docker/twgs

image-twx-port: ## runtime image for the port's headless twxpd (the binary is mounted from out/bin)
	docker build -t twx/twx-port docker/twx-port

## --- port -------------------------------------------------------------------
build: image-toolchain ## build all port binaries in Docker
	$(RUN_TC) make -f build.mk all

test: image-toolchain ## unit + golden tests
	$(RUN_TC) make -f build.mk test

## --- test tiers (see CLAUDE.md "Test tiers") ----------------------------------
# Tier 1, the default while working: no game server, no live randomness, exact comparisons only.
check: image-toolchain ## TIER 1 (about 3 min): unit + golden tests, then the replay goldens through twxpd
	$(MAKE) -o image-toolchain test
	$(MAKE) -o image-toolchain test-replay-port

# Tier 2, before pushing core or GUI changes: tier 1 plus Windows unit tests under Wine and the GUI build and replays.
check-full: check ## TIER 2 (about 10 min): tier 1 + Windows unit tests under Wine + GUI build, GUI replay, settings goldens, tray tests
	$(MAKE) -f build.mk test-win64-wine
	$(RUN_TC) make -f build-gui.mk all
	$(MAKE) -f build-gui.mk test-replay-gui
	$(MAKE) -f build-gui.mk test-t4-gui
	$(MAKE) -f build-gui.mk test-tray-gui

# Tier 3, the failsafe before closing a phase: live sessions against the dockerized game server (random, slow).
check-live: ## TIER 3 (about 30 min): live comparison and scenario script tests, oracle vs twxpd
	$(MAKE) -o image-toolchain verify-headless
	$(MAKE) -o image-toolchain verify-scripts

## --- compose stack ----------------------------------------------------------
up: images ## start the compose stack (TWGS, oracle, port, runner)
	@test -x out/bin/linux-x86_64/twxpd || $(MAKE) build
	@mkdir -p out/live
	$(COMPOSE) up -d --wait

down: ## stop the compose stack (keeps the TWGS snapshot)
	$(COMPOSE) down

# SCENARIO: a prepared TWGS game state baked into the image (docker/twgs/SCENARIOS.md); empty = the base game.
# The parallel live tests take TWGS_SCENARIO=<name> (env) and restore it in each of their private TWGS instances;
# TWGS_IMAGE=<tag> (default twx/twgs) picks the TWGS image of those instances (e.g. twxtedit/twgs).
SCENARIO ?=
reset-twgs: ## restore the TWGS test game (SCENARIO=trader|evil-sst|planet-builder|explorer|bot-base for a prepared game)
	$(COMPOSE) exec -T twgs /opt/twgs/reset-twgs.sh $(SCENARIO)

verify-twgs-scenario: ## re-check a scenario in the running twgs (needs SCENARIO=...)
	$(COMPOSE) exec -T twgs python3 /opt/twgs/tedit.py verify /opt/twgs/scenarios/$(SCENARIO).json


# Fresh state every run (the runner has no docker CLI, so it is done here): reset TWGS, restart
# the oracle (re-creates its database), run the session, copy the oracle's data out, check the .xdb.
# (private stacks twxpar-<id>-*, parts in parallel up to JOBS; see tests/harness/oracle_flow.sh)
test-oracle: ## oracle end-to-end: Pack1 scripts, .TWX export/import, .cap record/playback, file-format checks (parallel parts, JOBS=n)
	tests/harness/oracle_flow.sh

test-t4-original: image-toolchain image-twx-original ## T4: the ORIGINAL reads the port's TWX2401.dat (Docker + Wine; not in `make test`)
	tests/t4/original_reads_port.sh

# T7 (live, structural): the same scripted session through the oracle and then through twxpd, each
# from a freshly reset TWGS, then a structural comparison (tests/harness/verify_headless.sh).
# Oracle and port sessions run CONCURRENTLY, each on its own private TWGS stack (JOBS=1: one after the other).
# It no longer depends on `images`: that would rebuild every image (and retag the shared ones); it only needs them to exist.
verify-headless: build ## T7: scripted live session through oracle and twxpd (concurrently, own TWGS each), then structural comparison (Phase 3)
	@for i in $(TWGS_IMAGE) twx/twx-port $(TWX_ORIG_IMAGE); do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	tests/harness/verify_headless.sh

# Scenario script tests: per TWGS scenario (trader, evil-sst, planet-builder, explorer, bot-base), in parallel, a private
# oracle stack and a private port stack, the prepared player logged in through each proxy, the scenario's scripts run and
# compared (tests/harness/verify_scripts.py). SCRIPTS_ARGS e.g. "--scenario explorer" or "--case explorer/pro_ZTM4".
# Results: test-results/phase3/scripts/ (report.md, summary.json, per-script artifacts).
verify-scripts: build ## scenario script tests, oracle vs port, one private stack pair per scenario (JOBS=n scenarios at once)
	@for i in $(TWGS_IMAGE) $(TWX_PORT_IMAGE) $(TWX_ORIG_IMAGE); do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	tests/harness/verify_scripts.sh $(SCRIPTS_ARGS)

# The same live comparison with the port side = the Lazarus GUI (Qt6) under Xvfb in the twxg/gui-test image, provisioned through
# its real Setup form (tests/gui/live_gui_proxy.py, docker/compose.gui.yaml). Results: test-results/phase4/gui-live (LIVE_RESULTS=...).
GUI_IMAGE ?= twxg/gui-test
GUI_BUILD = $(RUN_TC) make -f build-gui.mk qt6
GUI_PREP = @docker image inspect $(GUI_IMAGE) >/dev/null 2>&1 || docker build -t $(GUI_IMAGE) tests/gui/docker
verify-gui: build ## T7 with the Lazarus GUI (Qt6, Xvfb) as the port: the verify-headless session and 230 checks
	$(GUI_BUILD)
	$(GUI_PREP)
	@for i in $(TWGS_IMAGE) $(GUI_IMAGE) $(TWX_ORIG_IMAGE); do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	PORT_KIND=gui LIVE_RESULTS=$${LIVE_RESULTS:-test-results/phase4/gui-live} tests/harness/verify_headless.sh

# make verify-scripts with the GUI as the port (SCRIPTS_ARGS as there; results in test-results/phase4/gui-scripts unless VS_OUT is set)
verify-gui-scripts: build ## scenario script tests, oracle vs the Lazarus GUI (Qt6, Xvfb)
	$(GUI_BUILD)
	$(GUI_PREP)
	@for i in $(TWGS_IMAGE) $(GUI_IMAGE) $(TWX_ORIG_IMAGE); do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	PORT_KIND=gui VS_OUT=$${VS_OUT:-test-results/phase4/gui-scripts} tests/harness/verify_scripts.sh $(SCRIPTS_ARGS)

golden: image-twx-original ## regenerate goldens from the oracle (OWNER APPROVAL ONLY)
	@test "$(OWNER_APPROVED)" = "yes" || { echo "Goldens are sacred: run only with the owner's explicit approval (OWNER_APPROVED=yes)"; exit 1; }
	@test ! -e fixtures/golden/t1 || { echo "fixtures/golden/t1 exists: the owner must remove it before regenerating"; exit 1; }
	OWNER_APPROVED=yes python3 tests/golden/make_t1_goldens.py fixtures/golden

## --- replay tests (T3/T5/T6): private compose project `twxreplay`, never `twx` -----
# Recorded server conversations are replayed through the oracle with its clock pinned
# (fixtures/golden/replay/README.md). Host needs only docker, make and python3.
REPLAY_N ?= 2
REPLAY_PY := python3 tests/replay/replay_tests.py
REPLAY_TC := @docker image inspect twx/toolchain >/dev/null 2>&1 || $(MAKE) image-toolchain

replay-record: image-twx-original-pinned ## record the sessions against real TWGS into out/replay/rec (OWNER APPROVAL ONLY)
	@test "$(OWNER_APPROVED)" = "yes" || { echo "Recordings become golden inputs: run only with the owner's explicit approval (OWNER_APPROVED=yes)"; exit 1; }
	@docker image inspect twx/twgs >/dev/null 2>&1 || { echo "image twx/twgs missing: make image-twgs"; exit 1; }
	$(REPLAY_TC)
	python3 tests/replay/record_all.py
	python3 -c "import sys; sys.path.insert(0,'tests/replay'); import lab; lab.down()"

replay-goldens: image-twx-original-pinned ## write fixtures/golden/replay from out/replay/rec (OWNER APPROVAL ONLY)
	@test "$(OWNER_APPROVED)" = "yes" || { echo "Goldens are sacred: run only with the owner's explicit approval (OWNER_APPROVED=yes)"; exit 1; }
	$(REPLAY_TC)
	$(REPLAY_PY) goldens

# Scenario script sessions (fixtures/golden/replay/scenario, a nested set with its own MANIFEST.tsv): the live scenario
# cases of tests/harness/script_cases.py recorded through the original against an UNREGISTERED TWGS (no secret file),
# clock pinned; tests/replay/README.md "Scenario script sessions". SCN = sessions or case keys (default: all).
SCN ?=
SCN_N ?= 5
replay-scn-record: ## record scenario cases live through the oracle into out/replay-scn/rec (OWNER APPROVAL ONLY; SCN=..., JOBS=n)
	@test "$(OWNER_APPROVED)" = "yes" || { echo "Recordings become golden inputs: run only with the owner's explicit approval (OWNER_APPROVED=yes)"; exit 1; }
	@for i in $(TWGS_IMAGE) $(TWX_ORIG_PINNED_IMAGE); do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	python3 tests/replay/scn_replay.py record $(SCN)

replay-scn-study: ## SCN_N (default 5) pinned-oracle replays of each scenario recording, run-to-run byte comparison (SCN=..., JOBS=n)
	python3 tests/replay/scn_replay.py study --n $(SCN_N) $(if $(SCN_TAG),--tag $(SCN_TAG)) $(SCN)

replay-scn-goldens: ## write fixtures/golden/replay/scenario/<SCN> from study SCN_TAG (OWNER APPROVAL ONLY; only 5/5-identical sessions; never overwrites)
	@test "$(OWNER_APPROVED)" = "yes" || { echo "Goldens are sacred: run only with the owner's explicit approval (OWNER_APPROVED=yes)"; exit 1; }
	@test -n "$(SCN_TAG)" && test -n "$(SCN)" || { echo "give SCN_TAG=<study tag> SCN='<session> ...'"; exit 1; }
	OWNER_APPROVED=yes python3 tests/replay/scn_replay.py goldens --tag $(SCN_TAG) $(SCN)

# Each replay (session x run) is its own throwaway container, JOBS at once (tests/replay/oracle_par.py); no image build here.
test-replay-oracle: ## T3/T5/T6: replay every committed session through the pinned oracle REPLAY_N times (default 2), byte-compare with fixtures/golden/replay (JOBS=n)
	@docker image inspect $(TWX_ORIG_PINNED_IMAGE) >/dev/null 2>&1 || $(MAKE) image-twx-original-pinned
	$(REPLAY_TC)
	$(REPLAY_PY) oracle --n $(REPLAY_N)

# One port_lab.py process (= container) per (target, session), JOBS at once (tests/replay/par_run.py).
test-replay-port: build ## same replays through the port's twxpd (linux, and win64 under Wine), JOBS=n
	python3 tests/replay/par_run.py port --target linux --target win64

test-t1-wine: build ## T1 compiled by the ORIGINAL-compatible win64 twxc under Wine: one container per pack, JOBS at once
	python3 tests/replay/par_run.py t1-wine

test-replay-gui: ## GUI replays (needs make -f build-gui.mk first): one container per (target, session), JOBS at once
	python3 tests/replay/par_run.py gui --target linux --target win64

## --- differential script fuzzer (tests/fuzz/README.md; not part of `make test`) -----
# Containers twxfuzz-<run>-*; results in test-results/fuzz/<run>/ (FUZZ_ARGS e.g. "--plant" for the self-check).
FUZZ_SEED ?= 1
FUZZ_COUNT ?= 3000
.PHONY: fuzz
fuzz: ## script-engine fuzzer, oracle vs port offline (FUZZ_SEED, FUZZ_COUNT, JOBS at most 6; needs make build)
	@test -x out/bin/linux-x86_64/twxpd || { echo "out/bin/linux-x86_64/twxpd missing: make build"; exit 1; }
	@for i in $(TWX_ORIG_IMAGE) twx/toolchain; do docker image inspect $$i >/dev/null 2>&1 || { echo "image $$i missing: make images"; exit 1; }; done
	python3 tests/fuzz/fuzz.py --seed $(FUZZ_SEED) --count $(FUZZ_COUNT) $(if $(JOBS),--jobs $(JOBS)) $(FUZZ_ARGS)

package: build ## preview release packages in out/release (.deb, .run, headless tarball, win64 zip)
	$(RUN_TC) make -f build-gui.mk all
	packaging/package.sh
