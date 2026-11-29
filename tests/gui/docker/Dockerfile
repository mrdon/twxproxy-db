# twxg/gui-test: the toolchain image plus what running the GUI under Xvfb needs for the Phase 4
# checks: a system tray (stalonetray; without one the LCL tray icon, the program's only entry
# point, is invisible), a small window manager (openbox, so forms get frames like under Windows),
# screenshots (imagemagick `import`) and xwininfo/xprop (x11-utils).
# Fonts: the candidates tests/gui/check_clipping.py measures for the forms' design face
# (MS Sans Serif; gui/UIFonts.pas): Wine's clone (fonts-wine, NOT registered with fontconfig, as
# on a normal system; the GUI loads the file itself), Liberation Sans, Arimo (croscore), DejaVu
# Sans Condensed (dejavu-extra), Noto Sans (noto-core), FreeSans. The check runs every candidate
# by name, and the run-time chain with ONLY fonts-dejavu-core visible (TWXP_FONTSET=minimal).
# Build: docker build -t twxg/gui-test tests/gui/docker
# Wanted upstream: the same packages in docker/toolchain/Dockerfile (or a twx-port-gui image).
FROM twx/toolchain
RUN apt-get update && apt-get install -y --no-install-recommends \
      stalonetray openbox imagemagick x11-utils fonts-dejavu-core fonts-liberation gdb \
      fonts-wine fonts-croscore fonts-dejavu-extra fonts-noto-core fonts-freefont-ttf \
    && rm -rf /var/lib/apt/lists/*
