# twxproxy-db: everything runs in Docker (see CLAUDE.md, docs/port-plan.md §6).
# Host requirements: docker (with compose v2) and make.

COMPOSE  := HOST_UID=$(shell id -u) HOST_GID=$(shell id -g) docker compose -f docker/compose.yaml
UIDGID   := $(shell id -u):$(shell id -g)
RUN_TC   := docker run --rm --user $(UIDGID) -e HOME=/tmp/home -v "$(CURDIR)":/work -w /work twx/toolchain

.PHONY: help images image-toolchain image-wine-base image-twx-original image-twx-original-pinned image-twgs image-twx-port \
        build test up down reset-twgs test-oracle test-t4-original verify-headless verify-gui golden shell \
        replay-record replay-goldens test-replay-oracle test-replay-port

help:
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/'

## --- images -----------------------------------------------------------------
images: image-toolchain image-wine-base image-twx-original image-twx-original-pinned image-twgs image-twx-port ## build all Docker images

image-toolchain:
	docker build -t twx/toolchain docker/toolchain

image-wine-base:
	docker build -t twx/wine-base docker/wine-base

image-twx-original: image-wine-base
	docker build -t twx/twx-original -f docker/twx-original/Dockerfile \
	  --build-context oracle=oracle --build-context msi=msi docker/twx-original

image-twx-original-pinned: ## oracle with a pinnable clock (libfaketime, replay goldens)
	@docker image inspect twx/twx-original >/dev/null 2>&1 || $(MAKE) image-twx-original
	docker build -t twx/twx-original-pinned docker/twx-original-pinned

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

## --- compose stack ----------------------------------------------------------
up: images ## start the compose stack (TWGS, oracle, port, runner)
	@test -x out/bin/linux-x86_64/twxpd || $(MAKE) build
	@mkdir -p out/live
	$(COMPOSE) up -d --wait

down: ## stop the compose stack (keeps the TWGS snapshot)
	$(COMPOSE) down

reset-twgs: ## restore the TWGS test game to its snapshot
	$(COMPOSE) exec -T twgs /opt/twgs/reset-twgs.sh


# Fresh state every run (the runner has no docker CLI, so it is done here): reset TWGS, restart
# the oracle (re-creates its database), run the session, copy the oracle's data out, check the .xdb.
test-oracle: ## oracle end-to-end: Pack1 scripts, .TWX export/import, .cap record/playback, file-format checks
	COMPOSE="$(COMPOSE)" tests/harness/oracle_flow.sh

test-t4-original: image-toolchain image-twx-original ## T4: the ORIGINAL reads the port's TWX2401.dat (Docker + Wine; not in `make test`)
	tests/t4/original_reads_port.sh

# T7 (live, structural): the same scripted session through the oracle and then through twxpd, each
# from a freshly reset TWGS, then a structural comparison (tests/harness/verify_headless.sh).
verify-headless: build image-twx-port images ## T7: scripted live session through oracle and twxpd, then structural comparison (Phase 3)
	COMPOSE="$(COMPOSE)" tests/harness/verify_headless.sh

verify-gui: ## scripted live session through the Lazarus GUI (Phase 4)
	@echo "verify-gui: not implemented until Phase 4"; exit 1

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

test-replay-oracle: image-twx-original-pinned ## T3/T5/T6: replay every committed session through the pinned oracle REPLAY_N times (default 2), byte-compare with fixtures/golden/replay
	$(REPLAY_TC)
	$(REPLAY_PY) oracle --n $(REPLAY_N)

test-replay-port: build ## same replays through the port's twxpd (linux, and win64 under Wine)
	python3 tests/replay/port_lab.py run --target linux --target win64
