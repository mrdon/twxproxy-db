#!/usr/bin/env python3
"""term_client.py OUT.BIN GOFILE TIMEOUT [PORT [IDLE]]: terminal client for run_probes.sh session B (runs inside the
twx-original container) and run_port_terminal.py. Connects to the program's listening port (PORT,
default 2300), touches GOFILE (the probe
master waits for it), records every byte the program sends to OUT.BIN, and types a line (text + CR)
whenever the stream contains a marker  <<SEND:text>>  (a probe echoes it). Stops after ###ALLDONE###,
or after IDLE seconds (default 45) without a byte from the program (appending ###TERMINAL-IDLE-<IDLE>s###)."""
import re
import socket
import sys
import time

out, gofile, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
port = int(sys.argv[4]) if len(sys.argv) > 4 else 2300
idle = int(sys.argv[5]) if len(sys.argv) > 5 else 45
t0 = time.time()
s = None
while s is None:
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
    except OSError:
        if time.time() - t0 > 120:
            sys.exit("cannot connect to the program's listening port")
        time.sleep(0.5)
s.settimeout(0.5)
time.sleep(1.0)
open(gofile, "w").write("go")
buf = b""
last_rx = time.time()
done_at = None
sent = 0
marker = re.compile(rb"<<SEND:(.*?)>>")
while time.time() - t0 < timeout:
    try:
        d = s.recv(65536)
        if not d:
            break
        buf += d
        last_rx = time.time()
    except socket.timeout:
        pass
    for m in list(marker.finditer(buf))[sent:]:
        sent += 1
        s.sendall(m.group(1) + b"\r")
    if b"###ALLDONE###" in buf and done_at is None:
        done_at = time.time()
    if done_at and time.time() - done_at > 2:
        break
    if time.time() - last_rx > idle:   # the program stopped talking (crashed, or a probe is stuck)
        buf += b"\n###TERMINAL-IDLE-%ds###\n" % idle
        break
open(out, "wb").write(buf)
