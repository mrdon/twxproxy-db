"""Helpers for driving the original TWX Proxy (oracle) through its telnet terminal.

Facts encoded here (observed on 2.7.00a under Wine, see docs/status.md):
- `$` opens the proxy menu (`Main> `); menu state is global to the proxy, not
  per client, so always leave menus cleanly.
- `c` in the Main menu connects to the game server and closes the menu.
- Closing the last menu level reprints the game's last prompt.
- While a script waits in getConsoleInput, `$` terminates that script instead
  of opening the menu.
"""
from __future__ import annotations

import json
import os
import re
import time
from pathlib import Path

from tnclient import ExpectTimeout, TelnetClient, to_text

REPO = Path(__file__).resolve().parents[2]
BANNER_END = rb'Press \$ to activate terminal menu'
CMD_PROMPT = rb'Command \[TL=[^\]]*\]:\[(\d+)\] \(\?=Help\)\? : '
WARPS_RE = re.compile(r'Warps to Sector\(s\)\s*:\s*([^\n]*)')


def artifact_dir() -> Path:
    d = Path(os.environ.get('ORACLE_ARTIFACTS', REPO / 'test-results' / 'phase0' / 'oracle'))
    d.mkdir(parents=True, exist_ok=True)
    return d


def parse_warps(text: str) -> list:
    """Warp list from the LAST 'Warps to Sector(s)' line in `text` (with or without parentheses)."""
    found = WARPS_RE.findall(text)
    if not found:
        raise AssertionError('no "Warps to Sector(s)" line in output:\n' + text[-500:])
    return [int(n) for n in re.findall(r'\d+', found[-1])]


def open_terminal(host: str, port: int):
    c = TelnetClient(host, port)
    banner = to_text(c.expect_plain(BANNER_END, timeout=30))
    return c, banner


def menu_open(c: TelnetClient) -> None:
    c.send('$')
    c.expect_plain(rb'Main> ', 10)


def menu_enter(c: TelnetClient, key: str, prompt: bytes, timeout: float = 10) -> str:
    c.send(key)
    return to_text(c.expect_plain(prompt, timeout))


def menu_close_to_game(c: TelnetClient, levels: int, expect: bytes = CMD_PROMPT) -> str:
    """Send `q` `levels` times (Script>/Data> -> Main> -> game) and wait for the game prompt."""
    for _ in range(levels):
        c.send('q')
    return to_text(c.expect_plain(expect, 10))


def to_command_prompt(c: TelnetClient, timeout: float = 20.0) -> int:
    """Wait for the sector command prompt, pressing a key at [Pause]. Returns the sector."""
    deadline = time.time() + timeout
    while True:
        out = c.expect_plain(rb'(\[Pause\])|' + CMD_PROMPT, max(deadline - time.time(), 1))
        m = re.search(CMD_PROMPT, out)
        if m:
            return int(m.group(1))
        c.send(' ')


def move_to(c: TelnetClient, sector: int) -> tuple:
    """From the command prompt, `M`ove to an adjacent sector. Returns (new_sector, output_text)."""
    c.send('M')
    c.expect_plain(rb'To which Sector \[\d+\] \? ', 10)
    c.send('%d\r' % sector)
    start = len(c.plain)
    here = to_command_prompt(c)
    return here, c.plain[start:].decode('cp437')


class Summary:
    """Collects what a run did; written to summary.json even when the test fails."""

    def __init__(self):
        self.data = {'checks_passed': [], 'checks_failed': []}

    def check(self, name: str, cond, detail: str = '') -> None:
        if cond:
            self.data['checks_passed'].append(name)
        else:
            self.data['checks_failed'].append(name)
            raise AssertionError('CHECK FAILED: %s %s' % (name, detail))

    def __setitem__(self, k, v):
        self.data[k] = v

    def save(self, d: Path) -> None:
        (d / 'summary.json').write_text(json.dumps(self.data, indent=2, default=str) + '\n')


def save_transcripts(c: TelnetClient, d: Path, stem: str = 'terminal') -> None:
    (d / (stem + '.recv.raw')).write_bytes(bytes(c.raw_received))
    (d / (stem + '.sent.raw')).write_bytes(bytes(c.raw_sent))
    (d / (stem + '.transcript.txt')).write_text(to_text(bytes(c.received)), encoding='utf-8')
