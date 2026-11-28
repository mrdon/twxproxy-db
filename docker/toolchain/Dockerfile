# syntax=docker/dockerfile:1
# twx/toolchain: FPC 3.2.2 + Lazarus 4.8.0 + win64 cross, plus test tooling.
# Build: docker build -t twx/toolchain docker/toolchain
# Use:   docker run --rm --user $(id -u):$(id -g) -v "$PWD":/work -w /work twx/toolchain <cmd>
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

# Official Lazarus 4.8 Linux amd64 .deb release (SourceForge, lazarus project).
# The MD5 values published by SourceForge for these files were also checked
# by hand and match; the sha256 values below were computed from the same files.
ARG LAZ_BASE=https://downloads.sourceforge.net/project/lazarus/Lazarus%20Linux%20amd64%20DEB/Lazarus%204.8
ARG LAZ_DEB=lazarus-project_4.8.0-0_amd64.deb
ARG LAZ_SHA256=401742cefb01ad99a628188034bf728fb5360d641ed2be5f91fb0ee183a301cd
ARG FPC_DEB=fpc-laz_3.2.2-210709_amd64.deb
ARG FPC_SHA256=92000f2b831184e153aab0c910f8ae9240450e5c6d76dc189cf53116ee501d83
ARG FPCSRC_DEB=fpc-src_3.2.2-210709_amd64.deb
ARG FPCSRC_SHA256=8c9e145d8056754a9ca39ce3e52e982b8e4816124984c5f542f2a874e721ad53

# Base tooling, GUI dev libs (gtk2 and qt6 for Linux GUI builds), test tooling.
# python3-pytest / python3-pexpect come from the Ubuntu 24.04 archive
# (pytest 7.4.x, pexpect 4.9.x), so versions are pinned by the base image.
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl binutils make git file xz-utils unzip \
        xvfb xauth xdotool msitools telnet netcat-openbsd \
        python3 python3-pytest python3-pexpect \
        libgtk2.0-dev libgl1-mesa-dev libx11-dev \
    && rm -rf /var/lib/apt/lists/*

# Install the official FPC 3.2.2 + Lazarus 4.8.0 debs, verifying checksums.
RUN mkdir /tmp/debs && cd /tmp/debs \
    && for f in "$FPC_DEB:$FPC_SHA256" "$FPCSRC_DEB:$FPCSRC_SHA256" "$LAZ_DEB:$LAZ_SHA256"; do \
         n="${f%%:*}"; s="${f##*:}"; \
         curl -fsSL --retry 3 -o "$n" "$LAZ_BASE/$n"; \
         echo "$s  $n" | sha256sum -c -; \
       done \
    && apt-get update \
    && apt-get install -y --no-install-recommends ./$FPC_DEB ./$FPCSRC_DEB ./$LAZ_DEB \
    && rm -rf /tmp/debs /var/lib/apt/lists/*

# win64 cross RTL + packages, built from the official FPC 3.2.2 source in fpc-src.
RUN set -eux; \
    fpc -iV | grep -qx 3.2.2; \
    cd /usr/share/fpcsrc/3.2.2; \
    make rtl packages OS_TARGET=win64 CPU_TARGET=x86_64 FPC=/usr/bin/fpc PP=/usr/bin/fpc -j"$(nproc)"; \
    make rtl_install packages_install OS_TARGET=win64 CPU_TARGET=x86_64 FPC=/usr/bin/fpc PP=/usr/bin/fpc \
         INSTALL_PREFIX=/usr; \
    make clean OS_TARGET=win64 CPU_TARGET=x86_64 FPC=/usr/bin/fpc PP=/usr/bin/fpc || true

# Qt6 widgetset support: Ubuntu 24.04 has no libqt6pas package, so build
# libQt6Pas from the official binding sources shipped inside the Lazarus 4.8.0
# deb (lcl/interfaces/qt6/cbindings). Build tools are purged afterwards but
# the Qt6 dev libs stay.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends qt6-base-dev g++ libgl-dev; \
    cp -r /usr/share/lazarus/4.8.0/lcl/interfaces/qt6/cbindings /tmp/qt6pas; \
    cd /tmp/qt6pas && qmake6 Qt6Pas.pro && make -j"$(nproc)" && make install; \
    ldconfig; rm -rf /tmp/qt6pas /var/lib/apt/lists/*

# Pre-build LCL (and a few packages Phase 4 will need) for every GUI target,
# as root, so non-root lazbuild never has to write under /usr/share/lazarus.
#   x86_64-linux gtk2 / qt6, and x86_64-win64 with the win32 widgetset.
# Add more packages here when the GUI needs them.
RUN set -eux; \
    cd /usr/share/lazarus/4.8.0; \
    export HOME=/root; \
    PKGS="lcl/interfaces/lcl.lpk components/lazcontrols/lazcontrols.lpk components/synedit/synedit.lpk"; \
    for t in "linux x86_64 gtk2" "linux x86_64 qt6" "win64 x86_64 win32"; do \
      set -- $t; \
      /usr/share/lazarus/4.8.0/lazbuild --pcp=/tmp/laz-build-config --os=$1 --cpu=$2 --widgetset=$3 $PKGS \
        | grep -E "^(Error|Fatal)|Fatal:|Error:" && exit 1 || true; \
    done; \
    rm -rf /tmp/laz-build-config

COPY lazbuild-wrapper.sh /usr/local/bin/lazbuild
RUN chmod 0755 /usr/local/bin/lazbuild

# Writable-by-anyone HOME and Lazarus primary config path, so builds work for
# arbitrary --user UIDs. Override with -e HOME=... if you prefer.
ENV HOME=/tmp/home \
    LAZ_PCP=/tmp/lazarus-config
RUN mkdir -p /tmp/home /tmp/lazarus-config && chmod 1777 /tmp/home /tmp/lazarus-config

WORKDIR /work
CMD ["bash"]
