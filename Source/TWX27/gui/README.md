# GUI units (Phase 4)

The LCL forms and the GUI backend of the TWX Proxy GUI program (`apps/twxproxy`). Build with
`build-gui.mk` in the toolchain image. Linux is Qt6 (`docs/decisions.md`); `out/bin/linux-x86_64/twxp`
is the Qt6 build. GTK2 (`twxp-gtk2`) still builds but is not maintained visually.

## What the Linux (Qt6) build needs at run time

`ldd` of `twxp` (Ubuntu 24.04, Qt 6.4.2). The program itself links only three libraries:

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

## Program directory, and the per-user data directory

By default the program directory (settings, `data/`, `logs/`, `scripts/`, `twxp.cfg`) is the
executable's, as the original's, so a folder copied from Windows works as it is.

`twxp --user-data`, or `TWXP_USER_DATA=1` in the environment (any value but empty and `0`), uses the
per-user data directory instead, the same one as `twxpd --user-data` (`plat/TWXPlat.pas`): Linux
`$XDG_DATA_HOME/twxproxy` (default `~/.local/share/twxproxy`), macOS
`~/Library/Application Support/TWX Proxy`. It is made when missing (mode 0700). This is for an
install that cannot be written to (a package under `/usr`, a signed `.app`). Windows has no such
directory: there the option shows an error and the program ends with status 2.

The read-only files that come with the program are then looked for beside the executable when the
data directory has none (`ProgramFiles.pas`): `twxp.dll` (the icons) and the Help menu's
`script.html` and `pack2.html`; on macOS also in the bundle's `Contents/Resources`, where
`make-app.sh` puts `twxp.dll`. Scripts are not looked for there: scripts are read, compiled and
written in `scripts/` of the program directory only. A package that ships stock scripts must copy
them into the data directory's `scripts/` (for example from a start wrapper on first run).

Without `twxp.dll` anywhere the program still shows its own icon (`TWXP.res`, linked on every OS)
in the tray; only the per-database icons and the icon box in Setup are missing.

## Units

| unit | what |
|---|---|
| `FormMain`, `FormSetup`, `FormHistory`, `FormAbout`, `FormLicense`, `FormScript` | the original forms (`.lfm` converted from the `.dfm`, checked by `tests/gui/check_forms.py`) |
| `LclGUI` | the core's GUI backend (`TWXGUIIntf.ITWXGUI`) |
| `ProgramFiles` | finds `twxp.dll` and the help files beside the executable when the program directory has none |
| `LclEventLoop` | the core's event loop on the LCL main loop |
| `UILook` | run-time font choice, Qt check box metrics, bold default menu items |
| `PEIcons` | reads icons from `twxp.dll` on every OS |
| `LayoutCheck` | test builds only (`-dTWXP_LAYOUTCHECK`): caption measurements for `tests/gui/check_clipping.py` |

## macOS (Cocoa)

First build (Phase 4, `ci/gui-macos` workflow; nothing here runs in Docker, rule 8). Widgetset `cocoa`,
Lazarus 4.8 sources (SourceForge `lazarus-4.8-0.tar.gz`, sha256 `6b4c9ec9...a99`, same release as the
other platforms), FPC 3.2.4 RC2 on Apple Silicon and 3.2.2 on Intel (docs/decisions.md).

- Build (on a Mac): LazUtils, FreeType and the LCL are built with the Lazarus makefiles
  (`make -C components/lazutils`, `components/freetype`, `make -C lcl LCL_PLATFORM=cocoa`; no lazbuild,
  no IDE; `ci/gui-mac/build-lcl.sh`), then `make -f build-gui.mk macos LAZ=<lazarus dir>` gives
  `out/bin/darwin-<cpu>/twxp`, `macos-layoutcheck` the layout-check build and `macos-app` the bundle
  `TWX Proxy DB.app` (`gui/macos/make-app.sh`: Info.plist, `LSUIElement`, icon from
  `TWXProxy_Icon.ico` with sips and iconutil, ad-hoc `codesign -s -`). The link needs the
  UserNotifications framework (`-k-framework -kUserNotifications`: the LCL's Cocoa tray code).
- Run time: macOS 11 or newer, nothing else. The bare binary can be started from a folder (the program
  directory is the binary's folder, as on Linux); the bundle uses the folder that CONTAINS the `.app`
  (`twxp.dll` for the icons, `data/`, `scripts/`, `logs/` and `TWX2401.dat` live there).
- No `NSPrincipalClass` in Info.plist: with it AppKit creates a plain NSApplication before the LCL
  creates its own subclass, and the program dies in `AppRunMessages`.
- The status item (the tray) opens its menu on any click; there is no main menu and no Dock icon
  (`LSUIElement`), so About, Setup and Exit are reached through the status item as in the original's tray.
- Fonts: `UILook` chain on macOS `Arial Narrow, Tahoma, Helvetica, Arial, Geneva` (Arial Narrow: 0 clipped
  captions at 11 px, Tahoma 6, Helvetica 8; the table is in the CI artifact `out/clipping/table.md`).
- Event loop: the kqueue descriptor of `NetWaitHandle` is watched with `AddEventHandler`; the replay
  goldens pass through it (no polling). `Application.Terminate` does not wake the Cocoa loop, so
  `TLclEventLoop.Terminate` queues a wake-up and the Exit menu item goes through it.
- The resolver helper (`twxp --resolve NAME`) runs `HandleResolverMode` first in the main block; on
  Cocoa it prints only its answer and shows nothing.
- Not done: script `sound`; Alt mnemonics (Cocoa has none); bold default menu item; a status item before
  a database is open; the icon picker in Setup (as on Linux).

### Where the program directory of a bundled app could live (owner decision, not designed)

1. Next to the `.app` (now). Portable, works like the original's folder, but a signed or notarised bundle
   that is moved to `/Applications` would write to a folder the user cannot write.
2. `~/Library/Application Support/TWX Proxy DB/` for the bundle, the folder of the binary for the bare
   `twxp` (matches the plan's "portable next to the binary by default, Application Support as an option").
3. A `--dir` switch or a `TWXP_HOME` variable that overrides either (the headless `twxpd` has `--dir`).
Existing 2.7 installs would be migrated by copying their folder; the file formats do not change.
