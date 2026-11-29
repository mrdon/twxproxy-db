# GUI units (Phase 4)

The LCL forms and the GUI backend of the TWX Proxy GUI program (`apps/twxproxy`). Build with
`build-gui.mk` in the toolchain image. Linux is Qt6 (`docs/decisions.md`); `out/bin/linux-x86_64/twxproxy`
is the Qt6 build. GTK2 (`twxproxy-gtk2`) still builds but is not maintained visually.

## What the Linux (Qt6) build needs at run time

`ldd` of `twxproxy` (Ubuntu 24.04, Qt 6.4.2). The program itself links only three libraries:

| soname | Ubuntu 24.04 package | note |
|---|---|---|
| `libQt6Pas.so.6` | none on 24.04 (Debian 13 and newer Ubuntu: `libqt6pas6`) | the Lazarus C binding for Qt6, built from the Lazarus 4.8 sources (`lcl/interfaces/qt6/cbindings`); the toolchain image builds it (`docker/toolchain/Dockerfile`). Ship it next to the program, or install the distribution package. Version 6.2.10 here. |
| `libX11.so.6` | `libx11-6` | |
| `libc.so.6` | `libc6` | |

Through `libQt6Pas.so.6` (Qt 6.2 or newer):

| soname | Ubuntu 24.04 package |
|---|---|
| `libQt6Widgets.so.6` | `libqt6widgets6t64` |
| `libQt6Gui.so.6` | `libqt6gui6t64` (also has the `xcb` platform plugin, `qt6/plugins/platforms/libqxcb.so`, which needs `libQt6XcbQpa.so.6` and the `libxcb-*` libraries) |
| `libQt6Core.so.6` | `libqt6core6t64` |
| `libQt6PrintSupport.so.6` | `libqt6printsupport6t64` |
| `libQt6DBus.so.6` | `libqt6dbus6t64` |

A system tray (StatusNotifier or XEmbed) is needed to see the program at all: the tray icon is
its only entry point, as in the original.

Fonts are optional (`UILook.pas`): with Wine's fonts installed (`fonts-wine`; the program loads
`ms_sans_serif.ttf` and `tahomabd.ttf` from `/usr/share/wine/fonts` itself) the forms use a
clone of the original's MS Sans Serif; otherwise FreeSans, Liberation Sans, Arimo, Nimbus Sans or
DejaVu Sans Condensed, in that order. `tests/gui/check_clipping.py` measures every caption.

## Units

| unit | what |
|---|---|
| `FormMain`, `FormSetup`, `FormHistory`, `FormAbout`, `FormLicense`, `FormScript` | the original forms (`.lfm` converted from the `.dfm`, checked by `tests/gui/check_forms.py`) |
| `LclGUI` | the core's GUI backend (`TWXGUIIntf.ITWXGUI`) |
| `LclEventLoop` | the core's event loop on the LCL main loop |
| `UILook` | run-time font choice, Qt check box metrics, bold default menu items |
| `PEIcons` | reads icons from `twxp.dll` on every OS |
| `LayoutCheck` | test builds only (`-dTWXP_LAYOUTCHECK`): caption measurements for `tests/gui/check_clipping.py` |
