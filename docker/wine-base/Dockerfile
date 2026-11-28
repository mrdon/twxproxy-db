# wine-base: pinned Wine + Xvfb + xdotool, with a pre-initialised 64-bit
# (WoW64) prefix. Base for the twx-original (oracle) and twgs images.
# Both TWX Proxy 2.7 and TWGS are 32-bit PE binaries, so i386 Wine is required.
FROM debian:bookworm-slim

ARG WINE_VERSION=10.0.0.0~bookworm-1

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    WINEPREFIX=/wine \
    WINEARCH=win64 \
    WINEDEBUG=-all \
    WINEDLLOVERRIDES="mscoree,mshtml=" \
    DISPLAY=:99

RUN dpkg --add-architecture i386 \
 && apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates wget gnupg \
 && mkdir -p /etc/apt/keyrings \
 && wget -qO /etc/apt/keyrings/winehq-archive.key https://dl.winehq.org/wine-builds/winehq.key \
 && wget -qNP /etc/apt/sources.list.d/ https://dl.winehq.org/wine-builds/debian/dists/bookworm/winehq-bookworm.sources \
 && apt-get update \
 && apt-get install -y --install-recommends \
      winehq-stable=${WINE_VERSION} \
      wine-stable=${WINE_VERSION} \
      wine-stable-amd64=${WINE_VERSION} \
      wine-stable-i386=${WINE_VERSION} \
 && apt-get install -y --no-install-recommends \
      xvfb xauth xdotool x11-utils x11vnc imagemagick \
      fonts-liberation fonts-dejavu-core \
      msitools cabextract unzip procps netcat-openbsd tini python3 \
 && rm -rf /var/lib/apt/lists/*

COPY xvfb-run-wine /usr/local/bin/xvfb-run-wine
RUN chmod +x /usr/local/bin/xvfb-run-wine

# Initialise the prefix once so derived images and containers start fast.
RUN xvfb-run-wine wineboot --init && wineserver -w \
 && (pkill -x Xvfb || true) && rm -rf /tmp/.X*-lock /tmp/.X11-unix /tmp/xvfb.log

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
