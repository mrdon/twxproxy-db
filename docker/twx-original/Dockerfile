# twx-original: the ORIGINAL Windows TWX Proxy under Wine, used as the oracle.
#
# Build (from the repo root; the Makefile target image-twx-original does this):
#   docker build -t twx/twx-original -f docker/twx-original/Dockerfile \
#     --build-context oracle=oracle --build-context msi=msi docker/twx-original
#
# Two builds are installed side by side (file trees are byte-identical to what
# `wine msiexec /qn` produces; verified):
#   C:\TWX27   = oracle/TWXP27-2.7.00a.msi   (primary oracle, TWXP.exe v2.7.00a)
#   C:\TWX2621 = msi/TWXP27-Pre1.msi         (cross-check, TWXP.exe v2.6.21a)
FROM twx/wine-base

# wine-base leaves a stale Xvfb lock (/tmp/.X99-lock) behind from its own
# `wineboot` step, which makes xvfb-run-wine fail in every derived container.
# Remove it here and again at every start (entrypoint).
RUN rm -f /tmp/.X99-lock /tmp/.X11-unix/X99

ENV TWX_BUILD=2.7.00a \
    TWX_DB=test \
    TWX_SERVER_HOST=twgs \
    TWX_SERVER_PORT=23 \
    TWX_LISTEN_PORT=2300 \
    TWX_SECTORS=1000 \
    TWX_ACCEPT_EXTERNAL=1 \
    TWX_EXTERNAL_ADDRESS="172.* 10.* 192.168.*" \
    TWX_AUTOCONNECT=0 \
    TWX_KEEP_DATA=0 \
    WINEDEBUG=-all

# ---- install both builds with msiextract -----------------------------------
# msiextract (msitools) instead of `wine msiexec /qn`: msiexec works too, but it
# ignores the install-dir property (lands in C:\TWXProxy, both builds would
# collide), writes Start-menu/registry/uninstall junk into the prefix and runs
# winemenubuilder. msiextract gives the identical file tree (diff-verified in Phase 0 against msiexec output) with
# no prefix side effects and no dependence on Wine at build time.
COPY --from=oracle TWXP27-2.7.00a.msi /opt/msi/TWXP27-2.7.00a.msi
COPY --from=msi    TWXP27-Pre1.msi    /opt/msi/TWXP27-Pre1.msi

RUN set -eux; \
    install_msi() { \
      msi="$1"; dest="$2"; tmp="$(mktemp -d)"; \
      msiextract -C "$tmp" "$msi" >/dev/null; \
      mkdir -p "$dest"; \
      cp -a "$tmp/Program Files/AppFolder/TWXProxy/." "$dest/"; \
      rm -rf "$tmp"; \
    }; \
    install_msi /opt/msi/TWXP27-2.7.00a.msi /wine/drive_c/TWX27; \
    install_msi /opt/msi/TWXP27-Pre1.msi    /wine/drive_c/TWX2621; \
    # primary oracle must be exactly the binary recorded in oracle/README.md
    echo "7bd9b86e37974398658a0231f117e500  /wine/drive_c/TWX27/twxp.exe" | md5sum -c -; \
    md5sum /wine/drive_c/TWX27/twxp.exe /wine/drive_c/TWX27/twxc.exe \
           /wine/drive_c/TWX2621/twxp.exe /wine/drive_c/TWX2621/twxc.exe \
      | tee /opt/msi/MD5SUMS; \
    # pre-create the dirs TWXP expects: if data\ is missing it pops a modal
    # "Welcome to TWX Proxy!" dialog on first start.
    for d in /wine/drive_c/TWX27 /wine/drive_c/TWX2621; do \
      mkdir -p "$d/data" "$d/logs"; \
    done; \
    rm -f /opt/msi/*.msi

COPY twx-lib.sh twx-bake-snapshot twx-oracle-entrypoint twx-provision twx-healthcheck twx-screenshot \
     twx-copy-data twx-xdb-header twx-login-header twx-bake-logins twxc twx-tray \
     twx-export-twx twx-import-twx twx-setup-logging twx-play-cap twx-reset-cwd twx-dismiss-errors /usr/local/bin/
RUN chmod +x /usr/local/bin/twx-* /usr/local/bin/twxc

# Provisioned program state, produced ONCE by the original itself (Setup form via xdotool, then Setup OK with the
# database open so that it writes TWX2401.dat, then a clean exit) and restored by file copy at start when the
# requested configuration equals the baked defaults. One snapshot per server host (stored in the .xdb header).
# Fails the build if the settings file is missing or a restored copy does not come up. See twx-bake-snapshot.
RUN twx-bake-snapshot

# The same with a stored login (Login Name, Password, Game, Use login script), one variant per prepared TWGS player:
# started with TWX_LOGIN_NAME=... (see twx-oracle-entrypoint). Also produced by the original itself.
RUN twx-bake-logins

# Scratch area for twxc output; mount a volume here to collect results.
RUN mkdir -p /work/out
WORKDIR /work

EXPOSE 2300
HEALTHCHECK --interval=5s --timeout=3s --start-period=60s --retries=6 \
  CMD ["/usr/local/bin/twx-healthcheck"]

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/twx-oracle-entrypoint"]
