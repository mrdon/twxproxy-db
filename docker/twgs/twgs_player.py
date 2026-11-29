"""Log a player into the TWGS game port (23) and drive a few game commands.

Prompt-driven, same flow as tests/harness/twgame.py (re-implemented here so
the image does not depend on tests/): answers whichever known prompt shows up
next until the sector command prompt appears, for a brand-new player (first
login) and for a returning one.

Quirk: after 'T' (Play Trade Wars 2002) the game waits for ENTER behind a
prompt it never sends. login() sends one blind ENTER when output stops there.
"""
import re

from twgs_term import ExpectTimeout, Term

COMMAND_PROMPT = r'Command \[TL=[^\]]*\]:\[(\d+)\] \(\?=Help\)\? : '

# (pattern, reply). reply None = the command prompt: stop.
_PROMPTS = [
    (r'Please enter your name \(ENTER for none\): ', '\r'),
    (r'Selection \(\? for menu\): ', '{game}'),
    (r'What is your name\? ', '{name}\r'),
    (r'Use ANSI graphics\? ', 'Y'),
    (r'Enter your choice: ', 'T'),
    (r"Show today's log\? \(Y/N\) \[N\] ", 'N'),
    (r'start a new character in this game\?\s+\(Type Y or N\) ', 'Y'),
    (r'Repeat password to verify\.\s+Password\? ', '{password}\r'),
    (r'Password\? ', '{password}\r'),
    (r'Use \(N\)ew Name or \(B\)BS Name \[B\] \? ', 'B'),
    (r'What do you want to name your ship\? \(30 letters\)\s+', '{ship}\r'),
    (r'What do you want to name your home planet\?[^\n]*\n[^\n]*\n', '{planet}\r'),
    (r'is what you want\? ', 'Y'),
    (r'Planet command \(\?=help\) \[D\] ', 'Q'),
    (r'Do you wish to engage a Cloaking Device\? ', 'N'),
    (r'\[Pause\]', ' '),
    (COMMAND_PROMPT, None),
]
_ANY = re.compile('|'.join('(%s)' % p for p, _ in _PROMPTS), re.S)

DEFAULTS = dict(name='Tester', password='pw1234', ship='Testship', planet='Testhome', game='A')


def login(t, timeout=25, max_steps=80, trace=None, **who):
    """Drive `t` from the TWGS name prompt to the sector command prompt; return the sector."""
    who = {**DEFAULTS, **who}
    sent_t = False
    for _ in range(max_steps):
        try:
            idx, out = t.expect_any([_ANY.pattern], timeout=4 if sent_t else timeout)
        except ExpectTimeout:
            if not sent_t:
                raise
            sent_t = False
            t.send('\r')            # hidden ENTER after 'T'
            continue
        sent_t = False
        m = None
        for m in _ANY.finditer(out):
            pass
        if trace is not None:
            trace.append(m.group(0).strip())
        reply = None
        for pat, r in _PROMPTS:
            if re.fullmatch(pat, m.group(0), re.S):
                reply = r
                break
        if reply is None:
            return int(re.search(COMMAND_PROMPT, m.group(0)).group(1))
        text = reply.format(**who)
        t.send(text)
        sent_t = (text == 'T')
    raise ExpectTimeout('login did not reach the command prompt in %d steps' % max_steps)


def quit_game(t, timeout=15):
    """From the sector command prompt: Q, Y, X + ENTER, Q (leaves TWGS cleanly)."""
    t.send('Q')
    t.expect(r'Confirmed\? \(Y/N\)\? ', timeout)
    t.send('Y')
    t.expect(r'Enter your choice: ', timeout)
    t.send('X\r')
    t.expect(r'Selection \(\? for menu\): ', timeout)
    t.send('Q')


def command(t, keys, timeout=20):
    """Send a game command from the command prompt; return its text up to the next command prompt.

    [Pause] prompts are answered with a space. Output of the command is returned
    without the final prompt line.
    """
    t.send(keys)
    chunks = []
    while True:
        i, out = t.expect_any([COMMAND_PROMPT, r'\[Pause\]'], timeout)
        chunks.append(out)
        if i == 0:
            return ''.join(chunks)
        t.send(' ')
