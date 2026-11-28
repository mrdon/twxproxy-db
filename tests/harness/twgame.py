"""Log a player into the dockerized TWGS test game (directly or through a proxy).

The same prompt-driven routine handles a brand-new player (first login after
`make reset-twgs`) and a returning one. It answers whichever known prompt
shows up next until the sector command prompt appears.

Quirks of TWGS v2.20b under Wine that this encodes (see docker/twgs/README.md):
- After 'T' (Play Trade Wars 2002) the game waits for ENTER behind a prompt it
  never sends; nothing else is printed until ENTER arrives.
- Unactivated TWGS accepts one connection at a time.
"""
from __future__ import annotations

import re

from tnclient import ExpectTimeout, TelnetClient

COMMAND_PROMPT = rb'Command \[TL=[^\]]*\]:\[(\d+)\] \(\?=Help\)\? : '

DEFAULTS = dict(name='Tester', password='pw1234', ship='Testship', planet='Testhome', game='A')

# (pattern, reply) pairs tried against new output, in order. A reply may use
# {name} etc. `None` means "the command prompt: stop".
_PROMPTS = [
    (rb'Please enter your name \(ENTER for none\): ', '\r'),
    (rb'Selection \(\? for menu\): ', '{game}'),
    (rb'What is your name\? ', '{name}\r'),
    (rb'Use ANSI graphics\? ', 'Y'),
    (rb'Enter your choice: ', 'T'),
    (rb"Show today's log\? \(Y/N\) \[N\] ", 'N'),
    (rb'start a new character in this game\?\s+\(Type Y or N\) ', 'Y'),
    (rb'Repeat password to verify\.\s+Password\? ', '{password}\r'),
    (rb'Password\? ', '{password}\r'),
    (rb'Use \(N\)ew Name or \(B\)BS Name \[B\] \? ', 'B'),
    (rb'What do you want to name your ship\? \(30 letters\)\s+', '{ship}\r'),
    (rb'What do you want to name your home planet\?[^\n]*\n[^\n]*\n', '{planet}\r'),
    (rb'is what you want\? ', 'Y'),
    (rb'Planet command \(\?=help\) \[D\] ', 'Q'),
    (rb'\[Pause\]', ' '),
    (COMMAND_PROMPT, None),
]
_ANY = re.compile(b'|'.join(b'(' + p + b')' for p, _ in _PROMPTS), re.S)


def login(c: TelnetClient, timeout: float = 20.0, max_steps: int = 80, trace: list | None = None, **who) -> int:
    """Drive `c` from the TWGS name prompt to the sector command prompt.

    If `trace` is a list, the matched prompt text of every step is appended
    to it (lets callers assert which path, e.g. new player, was taken).
    Returns the current sector number. Raises ExpectTimeout with the
    unconsumed tail if an unknown prompt blocks progress.
    """
    who = {**DEFAULTS, **who}
    sent_t = False
    for _ in range(max_steps):
        try:
            # Short wait right after 'T': the game needs a blind ENTER there.
            out = c.expect_plain(_ANY.pattern, timeout=4.0 if sent_t else timeout)
        except ExpectTimeout:
            if not sent_t:
                raise
            sent_t = False
            c.send('\r')
            continue
        sent_t = False
        m = None
        for m in _ANY.finditer(out):
            pass  # last match in the consumed chunk is the one at its end
        reply = _reply_for(m)
        if trace is not None:
            trace.append(m.group(0).decode('cp437').strip())
        if reply is None:
            return int(re.search(COMMAND_PROMPT, m.group(0)).group(1))
        text = reply.format(**who)
        c.send(text)
        sent_t = (text == 'T')
    raise ExpectTimeout('login did not reach the command prompt in %d steps' % max_steps)


def _reply_for(m: re.Match):
    for pat, reply in _PROMPTS:
        if re.fullmatch(pat, m.group(0), re.S):
            return reply
    raise AssertionError('matched text maps to no prompt: %r' % m.group(0))


def quit_game(c: TelnetClient, timeout: float = 15.0) -> None:
    """From the sector command prompt, quit the game and leave TWGS cleanly.

    Q, Y (confirm), X + ENTER at the Trade Wars menu, Q at the TWGS menu.
    Through a proxy the server then drops the connection (the proxy prints
    "Connection lost"); directly, TWGS closes the socket.
    """
    c.send('Q')
    c.expect_plain(rb'Confirmed\? \(Y/N\)\? ', timeout)
    c.send('Y')
    c.expect_plain(rb'Enter your choice: ', timeout)
    c.send('X\r')
    c.expect_plain(rb'Selection \(\? for menu\): ', timeout)
    c.send('Q')
