#!/usr/bin/env python3
"""Drive the TWGS admin telnet port (default 2003) non-interactively.

TWGS has no command-line or config-file way to create a game; the only
scriptable path is its admin telnet menu, which can run BIGBANG on an empty
game slot. This script is used at image build time to create the test game.

  twgs_admin.py create-game --slot A --title "TWX Test" --seed 2002 --sectors 1000
  twgs_admin.py create-game --slot B --title "TWX Gold" --seed 2002 --sectors 1000 --gold
  twgs_admin.py activate --slot A
  twgs_admin.py status

Notes (TWGS v2.20b, unactivated):
- The server answers every new connection with NUL + IAC DO 0xF6 and waits
  for a telnet reply before it shows the name prompt.
- Only one connection is accepted at a time across the game and admin ports
  ("Game server is currently full."), so never hold a session open.
- BIGBANG output is buffered: nothing arrives until generation finishes
  (about 100 s for 1000 sectors under Wine).
"""
import argparse
import re
import socket
import sys
import time

IAC = 0xFF


class Session:
    def __init__(self, host, port, log=None):
        self.buf = b''
        self.log = log
        deadline = time.time() + 60
        while True:
            self.sock = socket.create_connection((host, port), timeout=10)
            first = self._recv_some(5)
            if b'currently full' not in first:
                break
            self.sock.close()
            if time.time() > deadline:
                raise RuntimeError('TWGS: server full (another session is open)')
            time.sleep(2)
        self.buf = first
        self.sock.sendall(bytes([IAC, 0xFC, 0xF6]))  # IAC WONT 0xF6

    def _recv_some(self, timeout):
        self.sock.settimeout(timeout)
        try:
            data = self.sock.recv(65536)
        except socket.timeout:
            return b''
        if self.log and data:
            self.log.write(data)
            self.log.flush()
        return data

    def expect(self, pattern, timeout=30):
        """Wait until `pattern` (bytes regex) appears; return text before+match."""
        rx = re.compile(pattern, re.S)
        deadline = time.time() + timeout
        while True:
            m = rx.search(self.buf)
            if m:
                out, self.buf = self.buf[:m.end()], self.buf[m.end():]
                return out
            left = deadline - time.time()
            if left <= 0:
                tail = self.buf[-400:].decode('cp437', 'replace')
                raise TimeoutError('timed out waiting for %r; tail: %r' % (pattern, tail))
            data = self._recv_some(min(left, 5))
            self.buf += data

    def send(self, text):
        self.sock.sendall(text.encode('latin-1'))

    def close(self):
        try:
            self.sock.close()
        finally:
            time.sleep(3)  # give TWGS time to free its single node


def login(args, log=None):
    s = Session(args.host, args.port, log)
    s.expect(rb'enter your name')
    s.send('\r')
    s.expect(rb'Enter admin password')
    s.send(args.password + '\r')
    s.expect(rb'Selection \(\? for menu\)')
    return s


def cmd_status(args, log):
    s = Session(args.host, args.port, log)
    s.expect(rb'enter your name')
    s.send('\r')
    s.expect(rb'Enter admin password')
    s.send(args.password + '\r')
    out = s.expect(rb'Selection \(\? for menu\)')
    s.send('Q')
    s.close()
    text = re.sub(rb'\x1b\[[0-9;]*[A-Za-z]', b'', out).decode('cp437')
    for line in text.splitlines():
        if 'Slot' in line or 'No games' in line:
            print(line.strip())


EDITOR = rb'BigBang Setup Editor[^:]*:'


def _plain(data):
    return re.sub(rb'\x1b\[[0-9;]*[A-Za-z]', b'', data)


def _set_field(s, key, value, verify):
    """Set one numeric BIGBANG editor field and verify the redrawn menu.

    TWGS buffers the field's help text and prompt until more input arrives,
    and discards the input that triggered the flush, so the value may have to
    be typed twice. Loop until the editor menu comes back showing the value.
    """
    s.send(key)
    for _ in range(4):
        time.sleep(1)
        s.send('%d\r' % value)
        try:
            out = s.expect(EDITOR, timeout=8)
        except TimeoutError:
            continue
        if re.search(verify, _plain(out)):
            return
        raise RuntimeError('BIGBANG field %s: value %d not shown after edit' % (key, value))
    raise RuntimeError('BIGBANG field %s: editor did not return' % key)


def _enable_gold(s):
    """BIGBANG option J (Enable Gold Features). Observed flow: the help text and the Y/N prompt are only
    flushed after one more key (ENTER); then 'Clear all custom Aliens, Ships and Planets?' (Y), a
    [Pause] (ENTER), and the editor redraws with Gold Features Yes and the internal aliens/Ferrengi No.
    This is independent of the TWGS registration (works unregistered too)."""
    s.send('J')
    time.sleep(1.5)
    s.send('\r')
    s.expect(rb'Enable Trade Wars Gold features\?(?:\x1b\[[0-9;]*m| )*', timeout=15)
    s.send('Y')
    s.expect(rb'Clear all custom Aliens, Ships and Planets to INACTIVE\?(?:\x1b\[[0-9;]*m| )*', timeout=15)
    s.send('Y')
    s.expect(rb'\[Pause\]', timeout=15)
    s.send('\r')
    out = _plain(s.expect(EDITOR, timeout=15))
    if not re.search(rb'Enable Gold Features\s*:\s*Yes', out):
        raise RuntimeError('BIGBANG: Gold features not shown as enabled')


def cmd_create_game(args, log):
    s = login(args, log)
    s.send('B')
    s.expect(rb'Select game \(Q for none\)')
    s.send(args.slot)
    s.expect(rb'Are you sure\?')
    s.send('Y')
    s.expect(rb'enter a game title')
    s.send(args.title + '\r')
    s.expect(rb'Start with default data.*?Select')
    s.send('B')
    menu = _plain(s.expect(EDITOR, timeout=120))
    if args.gold:
        _enable_gold(s)        # before the seed/size: it redraws the editor with a new random seed
    _set_field(s, 'R', args.seed, rb'Random Seed[^\d]*%d\b' % args.seed)
    size_rx = rb'Universe Size in Sectors[^\d]*%d\b' % args.sectors
    if not re.search(size_rx, menu):
        # Only touch the size when it differs from the default: editing it
        # resets other fields and ends in a [Pause] prompt.
        _set_field(s, 'A', args.sectors, size_rx)
    s.send('Z')
    # After Z, BIGBANG waits for one more keypress behind a prompt it never
    # flushes to the client; without it generation never starts.
    time.sleep(3)
    s.send('\r')
    s.expect(rb'now ready to play', timeout=900)
    s.expect(rb'Selection \(\? for menu\)', timeout=60)
    s.send('Q')
    s.close()
    print('created game %s "%s" seed=%d sectors=%d%s' % (args.slot, args.title, args.seed, args.sectors,
                                                       ' gold' if args.gold else ''))


def cmd_activate(args, log):
    s = login(args, log)
    s.send('*')
    s.expect(rb'Remote Command Menu.*?Selection \(\? for menu\)')
    s.send('9')
    out = s.expect(rb'Select game \(Q for none\)')
    line = [l for l in out.split(b'\n') if (b'<%s>' % args.slot.encode()) in l]
    if not line:
        raise RuntimeError('game %s does not exist' % args.slot)
    if b'INACTIVE' not in line[0]:
        s.send('Q')
        s.expect(rb'Selection \(\? for menu\)')
        print('game %s already active' % args.slot)
    else:
        s.send(args.slot)
        s.expect(rb'Are you sure\?')
        s.send('Y')
        s.expect(rb'Selection \(\? for menu\)')
        print('game %s activated' % args.slot)
    s.send('Q')
    s.expect(rb'Selection \(\? for menu\)')
    s.send('Q')
    s.close()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--host', default='127.0.0.1')
    p.add_argument('--port', type=int, default=2003)
    p.add_argument('--password', default='admin')
    p.add_argument('--log', help='write the raw server byte stream to this file')
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('status')
    c = sub.add_parser('create-game')
    c.add_argument('--slot', default='A')
    c.add_argument('--title', default='TWX Test')
    c.add_argument('--seed', type=int, default=2002)
    c.add_argument('--sectors', type=int, default=1000)
    c.add_argument('--gold', action='store_true', help='enable Trade Wars Gold features (BIGBANG J)')
    a = sub.add_parser('activate')
    a.add_argument('--slot', default='A')
    args = p.parse_args()
    log = open(args.log, 'ab') if args.log else None
    {'status': cmd_status, 'create-game': cmd_create_game, 'activate': cmd_activate}[args.cmd](args, log)


if __name__ == '__main__':
    try:
        main()
    except Exception as e:  # noqa: BLE001 - report and fail the build
        print('twgs_admin: FAILED: %s' % e, file=sys.stderr)
        sys.exit(1)
