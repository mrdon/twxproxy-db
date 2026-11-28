# THROWAWAY derived image for the determinism study (option A: pinned clock). Not part of the product.
#   docker build -t twxreplay/twx-original-faketime -f tests/replay/faketime/Dockerfile tests/replay/faketime
#
# Why it builds libfaketime itself: Debian bookworm's libfaketime:i386 (0.9.10) does NOT fake time
# (symbol-version lookups fail, see README), and Wine's loader / app host here is an i386 process.
# Upstream 0.9.12 built with -m32 works. Only the i386 wine host is preloaded (wrapper below);
# wineserver (x86_64) is deliberately left on the real clock: with a frozen clock it hangs.
FROM twx/twx-original
RUN set -eux; apt-get update -qq; \
    apt-get install -y --no-install-recommends gcc gcc-multilib make wget ca-certificates libc6-dev-i386; \
    cd /tmp; wget -q https://github.com/wolfcw/libfaketime/archive/refs/tags/v0.9.12.tar.gz -O lf.tgz; \
    tar xf lf.tgz; cd libfaketime-0.9.12; make -C src CC="gcc -m32" >/dev/null; \
    mkdir -p /opt/faketime32; cp src/libfaketime.so.1 /opt/faketime32/; \
    cd /; rm -rf /tmp/lf.tgz /tmp/libfaketime-0.9.12; \
    apt-get purge -y gcc gcc-multilib make wget libc6-dev-i386; apt-get autoremove -y; rm -rf /var/lib/apt/lists/*
COPY wine-faketime /usr/local/bin/wine
RUN chmod +x /usr/local/bin/wine
