# TWX Proxy DB

**TWX Proxy DB** is a fork of [TWX Proxy](https://github.com/TW2002/twxp), the [TradeWars 2002](http://www.eisonline.com) helper proxy and script engine. Its purpose is narrow: make TWX Proxy 2.7 run on modern systems (Linux, macOS and current Windows) while changing as little as possible.

It is meant as a drop-in replacement. Your scripts, bots, databases and settings files from TWX Proxy 2.7.00a should work unchanged, and a folder copied from a Windows install should open as it is.

TWX Proxy was originally written by Remco Mulder and Elder Prophit, and later maintained by MicroBlaster and others. This fork adds no game features.

![TWX Proxy DB on Linux: the tray menu and the proxy's terminal menu](docs/images/terminal-menu.png)

## Status

Preview. The current release is [2.7.00a-db.0.1.1](https://github.com/mrdon/twxproxy-db/releases): the original's version it is compatible with, followed by this fork's own number.

| Platform | State |
|---|---|
| Linux, headless (`twxpd`) | compared against the original on recorded and live game sessions |
| Linux, GUI (Qt6) | same sessions pass through the GUI; known issues in the release notes |
| Windows 64-bit | builds and passes its tests; the GUI has not yet been used on a real Windows machine |
| macOS | builds and passes unit tests in CI; no package yet |

Details and evidence are in [`docs/status.md`](docs/status.md).

## Download and run

Packages are on the [releases page](https://github.com/mrdon/twxproxy-db/releases).

- **Linux GUI:** install the `.deb` and run `twxproxy-db`, or make the single `.run` file executable and run it. Needs the system Qt6 libraries. Data lives in `~/.local/share/twxproxy`.
- **Linux headless:** unpack the `.tar.gz` and run `twxpd` (static, no dependencies). `twxpd --help` lists its options.
- **Windows:** unzip and run `twxp.exe`, or copy the programs into an existing TWX Proxy folder.

Then point your terminal program at the proxy's listening port, as with the original, and press `$` for the proxy menu.

![The Setup window next to a terminal connected through the proxy](docs/images/setup.png)

## What changed from TWX Proxy 2.7

The source in `Source/TWX27` was ported in place from Delphi to [Free Pascal](https://www.freepascal.org) and [Lazarus](https://www.lazarus-ide.org). The script engine, the database code and the menus are the original code with the smallest edits that make them compile and behave the same.

- **Runs on Linux, macOS and Windows** from one source tree. The GUI uses native Windows controls on Windows, Qt6 on Linux and Cocoa on macOS, with the original's forms.
- **New headless daemon, `twxpd`,** for servers and containers: the same proxy without the tray and windows.
- **Same file formats.** Databases (`.xdb`), compiled scripts (`.cts`), settings and `twxp.cfg` are read and written byte for byte as the original does.
- **Windows behaviour kept on other systems** where scripts can see it: backslash paths, case-insensitive file names, Windows text collation, Delphi's number formatting and file error behaviour.
- **Original bugs are kept when a script could depend on them.** Accidents such as crashes and leaked file handles are not copied.
- **Shows its own name.** The program calls itself TWX Proxy DB in its About box and version output. The welcome banner that terminals and scripts read is unchanged.
- **Small additions for running and debugging:** a per-user data folder option (`--user-data`), a log file option for `twxpd`, and a trace mode that records a session for bug reports ([`docs/trace.md`](docs/trace.md)).

Not ported, or different on purpose:

- Sounds, the update check and a few Windows-only extras: [`docs/not-ported.md`](docs/not-ported.md).
- Decisions where the port deliberately differs from the original: [`docs/decisions.md`](docs/decisions.md).

## How it is tested

The original TWX Proxy 2.7.00a runs under Wine next to the port, and the two are compared: compiled scripts, databases, settings files, recorded game sessions replayed byte for byte, and live sessions against a TradeWars game server running trading, mapping, colonising, combat and bot scripts. A differential fuzzer runs generated scripts through both.

## Reporting problems

Start with a trace and mark the spot where something looks wrong:

- GUI: `TWXP_TRACE=trace.jsonl twxproxy-db`, then "Add trace note..." in the tray menu.
- Headless: `twxpd --trace trace.jsonl ...`, then Ctrl-T in your terminal.

The trace records everything shown and typed, including passwords typed by hand. Check it before sharing.

## Building

Everything builds in Docker; nothing is installed on the host.

- `make build`: all programs
- `make check`: unit tests and recorded-session comparisons (a few minutes)
- `make package`: release packages in `out/release`

See [`PORTING.md`](PORTING.md) and [`docs/port-plan.md`](docs/port-plan.md) for how the port is organised.

## Upstream and other versions

- [TWX Proxy 2.7 / 2.6](https://github.com/TW2002/twxp): the upstream this fork is based on, with Windows installers and script packs.
- [TWX Proxy 2.05](https://github.com/TW2002/twxp/tree/master/Source/TWX25): the last version released by Elder Prophit.
- [TWX Proxy 2.04 / 2.03](https://github.com/erikh/twxproxy): older versions by Elder Prophit and Remco Mulder.
- [TWX Proxy PRO](https://sourceforge.net/projects/twxproxy/): the fork maintained by the TWX Proxy Group.

## License

GNU General Public License, version 2 or (at your option) any later version. See [`LICENSE`](LICENSE).

Remco Mulder released the TWX Proxy source under the GPL in 2005 (version 2.03), and every later version, this port included, carries that license. An earlier `LICENSE` file in this repository (MIT, inherited from the upstream fork) did not apply to this code and has been replaced.
