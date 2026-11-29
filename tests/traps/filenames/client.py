"""client.py OUT GOFILE: terminal client for run.sh: touches GOFILE, waits for ###DONE###, then lists the
script directory through the menu ($ s d) and saves everything it received."""
import socket, sys, time
out, gofile = sys.argv[1], sys.argv[2]
t0 = time.time()
s = None
while s is None:
    try:
        s = socket.create_connection(("127.0.0.1", 2300), timeout=5)
    except OSError:
        if time.time() - t0 > 120: sys.exit("no connect")
        time.sleep(0.5)
s.settimeout(0.3)
buf = b""
def rd(t, until=None):
    global buf
    e = time.time() + t
    while time.time() < e:
        try:
            d = s.recv(65536)
            if not d: break
            buf += d
        except socket.timeout:
            pass
        if until and until in buf: break
rd(2)
open(gofile, "w").write("go")
rd(60, b"###DONE###")
rd(2)
buf += b"\n###MENU###\n"
s.sendall(b"$"); rd(1); s.sendall(b"s"); rd(1); s.sendall(b"d"); rd(3)
open(out, "wb").write(buf)
