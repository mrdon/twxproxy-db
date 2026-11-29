# Trace file

A debug trace for a play session that went wrong. It records every byte the game server sent, every byte
the proxy and the terminals exchanged, what the scripts did and what the menus saw, in one file that a person
or an AI agent can read afterwards without the live server.

**The trace file is private.** It holds everything the game showed the player and everything typed,
including passwords unless you use `--trace-redact` (and then only the stored one is hidden). Do not
post it or commit it. Treat it like a session log with a password in it.

## Turning it on

Off by default: nothing is written, no file is made, and the program behaves exactly as without it.

| | |
|---|---|
| `twxpd --trace FILE` | headless; also `--trace-redact` |
| `twxp --trace FILE` | the GUI; same switches (`/p`, `/script` etc. are unchanged) |
| `TWXP_TRACE=FILE` | both programs; `TWXP_TRACE_REDACT=1` for redaction |

A relative `FILE` is relative to the program directory (the one that holds `data\`, `scripts\`, `twxp.cfg`;
`--dir` for `twxpd`). The file is appended to; each start writes a `start` record first. If the file
cannot be opened, the program says so on stderr and runs on without a trace. If the disk fills up later, the trace
stops (one line on stderr) and the program is unaffected.

The trace is not `twxpd`'s own log. `twxpd --log-file FILE` (or `TWXP_LOG_FILE=FILE`) appends the lines
`twxpd` writes to stderr (start-up, warnings, script window text, errors) to `FILE`, each with the local time
(`YYYY-MM-DD HH:MM:SS`) in front; stderr gets them as before. A relative `FILE` is relative to the program
directory. If it cannot be opened `twxpd` says so and exits with code 2 before it creates or opens anything
else. Lines written before the program directory is entered (messages about the options, the `--user-data` directory line)
are on stderr only.

## Format

JSON Lines, UTF-8, one record per line, flushed as it is written (a crash loses nothing). Every record starts:

```
{"seq":28,"ts":"2026-11-29T19:09:48.595Z","mono":50,"ev":"net.send", ...
```

* `seq`: 1, 2, 3 ... within one run. A new run (`start` record, `seq` 1) begins whenever the program starts.
* `ts`: UTC wall clock with milliseconds. `mono`: milliseconds since the trace was opened (monotonic: use it
  for durations, `ts` for "when").
* `ev`: the record kind (below).

**Bytes** are never altered or lost. A record that carries bytes has
`len` (number of bytes), `hex` (every byte, lower case, two digits each) and `text` (the same bytes for
reading: printable ASCII as it is, CR LF TAB as `\r \n \t`, a backslash as `\\`, every other byte as `\xHH`;
the JSON string is then escaped as usual, so a backslash in `text` shows as `\\` in the line). Rebuild exact
bytes from `hex`; read `text` to see what happened. Other strings are the program's strings: valid UTF-8 as
it is, any other byte as `\u00HH`.

Paths come as the program names them (`data\trace.xdb`, a logical Windows-style name) and, where a record has
`resolved`, as the real path on this machine.

## Records

`conn` is a connection id (counted from 1 in a run) with `role`: `server` (the connection to the game
server), `client` (a terminal connected to the proxy) or `listener` (the proxy's listening socket).
`remote` is `address:port` of the peer. `sid` is a script id (counted from 1 in a run) with `script`, the
script's file name.

| `ev` | fields (besides the common ones) | example (shortened) |
|---|---|---|
| `start` | `format`, `program`, `version`, `os`, `pid`, `cmdline` (`--password`/`--login-name` values removed), `dir`, `trace_file`, `redact_mode` | `{"ev":"start","format":1,"program":"twxpd","version":"TWX Proxy DB 2.7.00a (port build ...)","os":"linux-x86_64","pid":10,"cmdline":"--dir /d --db trace ...","dir":"/d","redact_mode":false}` |
| `options` | twxpd only: the headless options as parsed (`login_name`, `password` always `<redacted>`) | `{"ev":"options","db":"trace","create":true,"sectors":"100","listen_port":"2300","password":"<redacted>"}` |
| `settings` | `reason`, then the settings in effect: `program_dir`, `db`, `db_open`, `sectors`, `server_host`, `server_port`, `listen_port`, `accept_external`, `external_address`, `allow_lerkers`, `reconnect`, `reconnect_delay`, `connected`, `clients`, `use_login`, `login_script`, `game`, `login_name` and `password` (always `<redacted>`), `log_enabled`, `log_ansi`, `log_data`, `log_binary`, `log_file`, `cache`, `recording`. Written at the end of start-up and whenever a database opens. | `{"ev":"settings","reason":"database opened","db":"trace","sectors":100,"server_host":"127.0.0.1","server_port":54645,"listen_port":58083,"password":"<redacted>", ...}` |
| `net.recv` | `conn`, `role`, `asked`, bytes. Exactly what `recv` returned, before telnet or ANSI processing. The proxy reads the server 256 bytes at a time, so a big burst is several records. | `{"ev":"net.recv","conn":3,"role":"server","asked":256,"len":6,"hex":"fffdf6","text":"\\xff\\xfd\\xf6"}` |
| `net.send` | `conn`, `role`, `requested`, bytes actually taken by the socket (`len` < `requested` is a partial send) | `{"ev":"net.send","conn":2,"role":"client","requested":59,"len":59,"hex":"0d0a1b5b...","text":"\\r\\n\\x1b[31;1mTWX Proxy Server ..."}` |
| `net.recv_eof`, `net.recv_failed`, `net.send_failed` | `conn`, `role`, `asked`/`requested`. `net.recv_failed` with nothing waiting is normal: the proxy reads until recv says "would block". | `{"ev":"net.recv_failed","conn":3,"role":"server","asked":256}` |
| `net.event` | `conn`, `role`, `event`: `lookup`, `connecting`, `connect`, `disconnect`, `listen`, `accept`, `read` (a readable event, with or without data) | `{"ev":"net.event","conn":3,"role":"server","event":"connect"}` |
| `net.open`, `net.lookup` | the connect to the game server: `host`, `address`, `port`; the DNS result `name`, `ip`, `ok`, `elapsed_ms` | `{"ev":"net.lookup","conn":3,"name":"127.0.0.1","ip":"127.0.0.1","ok":true,"elapsed_ms":0}` |
| `net.connect_failed`, `net.error`, `net.exception`, `net.open_failed` | `code` (Windows socket error numbers, as the original shows them), `event` or `api` | `{"ev":"net.connect_failed","conn":3,"role":"server","code":10061}` |
| `net.listen`, `net.listen_failed`, `net.accept`, `net.accept_failed`, `net.close` | listen `port`; failure `api` (`bind`/`listen`) and `code`; accept (`listener` = id of the listening socket); close `how` (`disconnect` or `destroyed`) | `{"ev":"net.accept","conn":2,"role":"client","remote":"127.0.0.1:47148","listener":1}` |
| `script.load` | `file`, `resolved`, `compiled_from_source` (a `.ts` compiled; a `.cts` loaded), `silent`, `running` | `{"ev":"script.load","sid":1,"script":"...\\DEMO.TS","resolved":"/d/scripts/demo.ts","compiled_from_source":true}` |
| `script.error` | `kind` (`load`, `compile`, `runtime`), `text` (the message the player saw), `where`, `line`, `cmd` (command name, run-time) | `{"ev":"script.error","kind":"runtime","where":"execute","text":"Unknown variable ...","line":12,"cmd":"ADD"}` |
| `script.stop` | `reason`: `halt or stop command, or the end of the script`, `run-time error`, `compile error`, `load error`, `stop all`, `loaded again`, `stopped by the stop command of X`, or `stopped from outside the script (menu, shutdown, or another script)` | `{"ev":"script.stop","sid":1,"reason":"run-time error"}` |
| `trigger.set` | `type` (`text`, `textline`, `textout`, `auto`, `event`, `delay`, `sleep`), `name`, `label`, `value` (the pattern) | `{"ev":"trigger.set","sid":1,"type":"text","name":"1","label":":GOT","value":"ECHO:"}` |
| `trigger.kill`, `trigger.kill_all` | `type`, `name` (`found:false` when there was none) / `count` | `{"ev":"trigger.kill","sid":1,"type":"text","name":"1"}` |
| `trigger.fire` | `name`, `type`, `label`, `value`, `response` (auto triggers), `line` (the text that matched) | `{"ev":"trigger.fire","sid":1,"name":"1","type":"text","label":":GOT","value":"ECHO:","line":"ECHO:~\\u00fd"}` |
| `script.send` | bytes: what a script's `send` gave the proxy to send to the server (the bytes on the wire are the `net.send` records of role `server`) | `{"ev":"script.send","sid":1,"len":6,"hex":"68656c6c6f0d","text":"hello\\r"}` |
| `script.input_open`, `script.input_answer`, `menu.line` | a script's `getInput`/`getConsoleInput` prompt (`kind`, `var`, `prompt`) and the answer (`text`, `redacted`); a line typed into a text menu | `{"ev":"script.input_answer","sid":1,"var":"$X","text":"first line","redacted":false}` |
| `menu.open`, `menu.key`, `menu.close` | `menu` (e.g. `TWX_MAIN`, `TWX_CONNECT`, a script's menu), `from`, `reference`, `key` (the command key chosen in a menu), `terminate_script` | `{"ev":"menu.key","menu":"TWX_MAIN","key":"C","client":0}` |
| `db.open`, `db.opened`, `db.open_failed`, `db.close`, `db.create`, `db.delete` | `file`, `resolved`; `db.opened` has `sectors`, `warps`, `db_size`; failures have `why` | `{"ev":"db.opened","file":"data\\trace.xdb","sectors":100,"warps":0}` |
| `settings.load`, `settings.save`, `settings.skipped` | the settings file (`TWX2401.dat`): `file`, `resolved`, `found`; `settings.skipped` has `what` (a stored property or auto-run script that could not be used) | `{"ev":"settings.load","file":"TWX2401.dat","found":false}` |
| `file.read`, `file.write`, `file.rename`, `file.copy` | the file layer: `file`/`from`/`to`, `resolved`, `ok`, `bytes`, `oserror`, `text` (error text) | `{"ev":"file.rename","from":"a.txt","to":"b.txt","ok":true}` |
| `io.op` | a Pascal file routine (open, create, append, erase, close) of the Delphi compatibility layer: `op`, `file` (real path), `ok`, `error` (the routine's own error code), `pending_before` (an unread error carried in), `pending_after` (what stays pending). A script's `delete` of a missing file, a failed settings read and the like show here. | `{"ev":"io.op","op":"Reset","file":"TWX2401.dat","ok":false,"error":2,"pending_before":0,"pending_after":2}` |
| `log.open`, `log.open_failed`, `log.close`, `capture.play_start`, `capture.play_failed`, `capture.play_end` | the log (capture) file and capture playback: `file`, `resolved` | `{"ev":"log.open","file":"logs\\11-29-2026 trace.log"}` |
| `export.start`, `import.start` | `file`, `resolved` | |
| `note` | the player's own words, see "Adding a note" below: `source` (`terminal`, `gui`, `cmdline`), `conn` (the terminal's id, `null` otherwise), `text`, `len`, `redacted`, and context: `last_server_seq` (the `seq` of the last `net.recv` from the server), `last_line` (the last complete line of server text, as the proxy's parser saw it, ANSI removed), `prompt` (the partial line on screen), `sector`, `scripts` (running scripts, comma separated), `connected` | `{"ev":"note","source":"terminal","conn":2,"text":"my note text","len":12,"redacted":false,"last_server_seq":107,"last_line":"ECHO:other","prompt":"","sector":0,"scripts":"","connected":true}` |
| `notported` | `name`: a call of `NotPorted(...)`, as on stderr | `{"ev":"notported","name":"GUI form (main): no forms in headless"}` |
| `loop.exception`, `loop.unhandled_exception`, `startup.exception` | the exception an event handler (or the start-up) raised: `class`, `message` | `{"ev":"loop.exception","class":"ESocketError","message":"ESocketError: ..."}` |
| `shutdown`, `exit` | `shutdown`: the event loop ended (clean path). `exit`: `code`, `clean` (code 0, no run-time error), `runtime_error` | `{"ev":"exit","code":0,"clean":true,"runtime_error":false}` |

A trace with no final `exit` record ended without the program running its exit code (killed, power loss,
a crash the run-time could not report).

## Adding a note

While a trace is on, the player can leave a comment at the exact point something looked wrong.

* **In any terminal** (works the same for `twxpd` and the GUI, because the terminal goes through the proxy):
  press **Ctrl-T** (byte 0x14). The proxy does not forward the key. It shows `Trace note> ` on that terminal
  only, you type the note (Backspace edits, **Esc** cancels, **Enter** saves) and it answers `Note saved (seq N)`.
  Nothing you type is sent to the server or seen by scripts' text triggers, and the event loop is not blocked:
  server data keeps arriving on the screen and in scripts meanwhile, so the screen may scroll under the prompt.
  Only one note is typed at a time; another terminal's Ctrl-T is passed on as it is while one is open. (Arrow
  keys send Esc first and so cancel the note.) A pasted line works.
  Change the key with `--trace-note-key N` or `TWXP_TRACE_NOTE_KEY=N` (a byte value 1..31; `0` turns the
  note key off, and then every byte is passed on as before). The default is 20 (Ctrl-T). With tracing off the
  key is an ordinary byte and nothing is intercepted.
* **In the GUI**: the tray / status-item popup menu has **Add trace note...** (only while tracing; without a
  trace the menu is the original's). It opens a small input box and writes the same record with
  `"source":"gui"`. There is no global keyboard shortcut (the LCL has none that works on all three widget
  sets without the window focused).
* **At start**: `--trace-note "text"` (`twxpd` and the GUI) writes a `note` with `"source":"cmdline"` once
  start-up is done, as a session label ("testing the port script").

The note is written as one `note` record (see the table). With `--trace-redact`, the stored password inside a
note is replaced like everywhere else.

**For readers (people and LLM agents):** a `note` record is the player's own words about what looked wrong,
or what they were testing, at that point of the session. Read the records just before it (`seq` order,
especially `net.recv` up to `last_server_seq`, and the `script.*`, `trigger.*` and `menu.*` records) first, and
treat the note as the question to answer.

## What it is not

* Not every script command is traced: scripts show up by what they load, wait for, send, ask and stop for,
  and by their errors. The terminal-side screen is in the `net.send` records to the `client` terminals.
* GUI-only actions (the Setup form, tray, window buttons) are not traced except through what they cause:
  network, database, settings and file records. A GUI `NotPorted` call is recorded.
* The program's own working state (variables, the sector database contents) is not written.

## Redaction

* **Settings records always redact**: the database's stored login password and login name are written as
  `"<redacted>"` in `settings` and `options`, and the values after `--password` and `--login-name` are removed from
  the `cmdline` of `start`.
* **Byte streams are faithful by default.** The trace is for debugging, so it does not try to find
  passwords in what the server sent or what you typed. If you typed a password at a prompt, it is in the trace
  (in `net.recv` of a `client`, in `net.send` of the `server`, in `menu.line` and `script.input_answer` for
  scripts that ask).
* **`--trace-redact` / `TWXP_TRACE_REDACT=1`**: any occurrence of the stored login password (from the database
  header) in the bytes a terminal sent, the bytes sent to the server, a script's `send`, and typed menu/`getInput`
  lines is replaced by `<redacted>` before it is written, and the record gets `"redacted":true`.
  `hex` and `text` both show the replacement, so the password is not in the file in any form. This covers the
  *stored* password only. A password that is not the stored one (a different account, a password typed into a
  game prompt that is not the login) is not known to the program and is written. The bytes the program really
  sends are not changed. The server's own output is not scrubbed.

## Cost

Trace off: one Boolean test at each hook, no allocation, no file. Trace on: each record is built and written
to the file with no buffering, so a session with heavy traffic writes a lot (every byte three times: hex,
text, and the byte itself in a chunk) and is a little slower. Nothing the player sees, and no file other than
the trace, changes.

## Checks

* `make test` runs the FPCUnit tests in `Source/TWX27/tests/TestTrace.pas` (off writes nothing; server bytes
  are recorded exactly including 0x00, 0xFF, ESC, CR/LF; every line is JSON; `seq` increases; settings and
  `--trace-redact`) and `tests/trace/check_trace.py`, which runs `twxpd --trace` against
  `tests/gui/fake_server.py` and compares the trace's server bytes with what the fake server sent.
* `python3 tests/trace/check_trace.py --demo --keep FILE` also starts a small script and keeps the trace as a sample.
* `TWXP_TRACE=FILE` can be given to the replay tests' port runs (`make test-replay-port`); see
  `tests/replay/README.md`.
