# twx-original-pinned: twx/twx-original plus a pinnable clock, for the replay goldens (T3/T5/T6).
#
# Build (the Makefile target image-twx-original-pinned does this):
#   docker build -t twx/twx-original-pinned docker/twx-original-pinned
#
# Behaviour: with REPLAY_FAKETIME="2026-03-14 12:00:00" (local time, the container is UTC) the
# original TWXP sees a frozen wall clock; with it unset or empty the image behaves exactly like
# twx/twx-original. The pin 12:00:00 is deliberate: it is an exactly representable TDateTime
# (46095.5), so Delphi's DateTimeToStr (which truncates milliseconds) prints :00 and not :59.
#
# Why libfaketime is built here: Debian bookworm's libfaketime:i386 (0.9.10) silently fakes
# nothing for the i386 Wine loader (symbol-version lookups fail). Upstream 0.9.12 built with
# -m32 works. The tarball is checksum-pinned; a mismatch fails the build.
#
# Why ONLY the i386 Wine loader is preloaded: TWXP.exe is a 32-bit PE, so its GetLocalTime ends up
# in the i386 `wine` host process, which is the only process that needs a faked clock. wineserver
# is x86_64; with the clock frozen for it too, Wine hung at start-up in the probes (cause not
# isolated). The wrapper therefore starts a persistent wineserver (`wineserver -p`) without the
# preload and preloads libfaketime only into the loader. Wine's timers use the real monotonic
# clock (FAKETIME_DONT_FAKE_MONOTONIC=1), so every timer, delay and socket timeout still works.

ARG BASE=twx/twx-original
ARG LIBFAKETIME_VERSION=0.9.12
ARG LIBFAKETIME_URL=https://github.com/wolfcw/libfaketime/archive/refs/tags/v0.9.12.tar.gz
ARG LIBFAKETIME_SHA256=4fc32218697c052adcdc5ee395581f2554ca56d086ac817ced2be0d6f1f8a9fa

# Build stage: 32-bit toolchain stays out of the final image. Same Debian release as wine-base.
FROM debian:bookworm-slim AS faketime-build
ARG LIBFAKETIME_VERSION
ARG LIBFAKETIME_URL
ARG LIBFAKETIME_SHA256
RUN set -eux; \
    apt-get update -qq; \
    apt-get install -y --no-install-recommends gcc gcc-multilib libc6-dev-i386 make wget ca-certificates; \
    cd /tmp; \
    wget -q "$LIBFAKETIME_URL" -O lf.tgz; \
    echo "$LIBFAKETIME_SHA256  lf.tgz" | sha256sum -c -; \
    tar xf lf.tgz; \
    cd "libfaketime-$LIBFAKETIME_VERSION"; \
    make -C src CC="gcc -m32" >/dev/null; \
    mkdir -p /out; cp src/libfaketime.so.1 /out/; \
    file /out/libfaketime.so.1 2>/dev/null || true

FROM ${BASE}
ARG LIBFAKETIME_VERSION
LABEL org.opencontainers.image.description="twx-original with libfaketime ${LIBFAKETIME_VERSION} (i386, loader only)"
COPY --from=faketime-build /out/libfaketime.so.1 /opt/faketime32/libfaketime.so.1
COPY wine-faketime /usr/local/bin/wine
RUN chmod +x /usr/local/bin/wine
ENV REPLAY_FAKETIME=""
