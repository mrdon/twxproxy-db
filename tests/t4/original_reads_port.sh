#!/bin/bash
# original_reads_port.sh: T4, "the original reads the port's output" (docs/port-plan.md section 7).
#
# HOST-side, needs docker and the twx/twx-original image (never rebuilt here). NOT part of `make test` or CI.
#   1. the port's own Persistence code writes TWX2401.dat with a value in every module that differs from the
#      defaults (FPCUnit test TestWriteDistinctiveFileForOriginal, run in the twx/toolchain image);
#   2. a throwaway container (no network, name $T4_CONTAINER or twxt4-orig-<pid>) starts a fresh original
#      2.7.00a install with that file, no database, reads the Setup form, cancels it and exits through the tray
#      menu so the original saves its settings (tests/t4/original_reads_port_inner.sh);
#   3. this script then checks (a) no error dialogs, (b) the file the original wrote back is byte-identical to the
#      port's file, (c) the visible settings (check boxes of the Program and Logging tabs) match the file and
#      differ from a no-file control run, and also reports what the original does with a 2.6.21a file renamed to
#      TWX2401.dat (compared with what the port saves for the same file).
# T4_MUTATE=1 flips one byte of the file given to the original (the checks must then FAIL).
# Results: out/t4-roundtrip/ (log.txt, <scenario>/readback-TWX2401.dat, screenshots, summary.txt). Exit 0 = all pass.
set -eu
. "$(dirname "$0")/../lib/slots.sh"
slots_hold 1 "t4 original reads port" "$@"      # host-wide limit on heavy containers (tests/lib/slots.py)
cd "$(dirname "$0")/../.."
name="${T4_CONTAINER:-twxt4-orig-$$}"
res=out/t4-roundtrip
rm -rf "$res"; mkdir -p "$res"
uidgid="$(id -u):$(id -g)"

# 1. the port-written inputs (out/t4/port-distinctive-TWX2401.dat, out/t4/port-from-2621-TWX2401.dat)
docker image inspect twx/toolchain >/dev/null 2>&1 || { echo "twx/toolchain image missing (make image-toolchain)"; exit 2; }
docker image inspect twx/twx-original >/dev/null 2>&1 || { echo "twx/twx-original image missing (make image-twx-original)"; exit 2; }
docker run --rm --user "$uidgid" -e HOME=/tmp/home -v "$PWD":/work -w /work twx/toolchain bash -c '
  make -f build.mk out/bin/linux-x86_64/twxtests >/dev/null &&
  out/bin/linux-x86_64/twxtests --suite=TTestPersistence 2>&1 | grep -E "^(Number of (errors|failures))|T4:"' | tee "$res/port-side.txt"
[ -s out/t4/port-distinctive-TWX2401.dat ] && [ -s out/t4/port-from-2621-TWX2401.dat ] || { echo "port-written files missing"; exit 2; }

# what the original is given: a copy (T4_MUTATE=1 flips one payload byte in it, to show that the verdict then fails)
mkdir -p "$res/in"; cp out/t4/port-distinctive-TWX2401.dat out/t4/port-from-2621-TWX2401.dat "$res/in/"
if [ "${T4_MUTATE:-0}" = 1 ]; then
  python3 - "$res/in/port-distinctive-TWX2401.dat" <<'PY'
import sys
p = sys.argv[1]; b = bytearray(open(p, "rb").read()); b[-3] ^= 1; open(p, "wb").write(b)
PY
  echo "T4_MUTATE=1: one byte of the file given to the original was flipped"
fi

# 2. the original
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker run -d --rm --name "$name" --network none -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  -v "$PWD/$res":/o -v "$PWD/$res/in":/in:ro -v "$PWD/fixtures/golden/t4":/golden:ro \
  -v "$PWD/tests/t4/original_reads_port_inner.sh":/inner.sh:ro twx/twx-original sleep 900 >/dev/null
docker exec "$name" bash /inner.sh

# 3. verdict
python3 - "$res" <<'PY'
import re, sys, os, hashlib
res = sys.argv[1]
log = open(os.path.join(res, "log.txt")).read()
out, ok = [], True
def check(label, cond, detail):
    global ok
    ok &= bool(cond)
    out.append("%-4s %s: %s" % ("PASS" if cond else "FAIL", label, detail))
def scen(s): return [l for l in log.split("\n") if (" " + s + ":") in l or ("== " + s + ":") in l]
for s in ("port-distinctive", "file-2621-renamed", "defaults-control"):
    L = "\n".join(scen(s))
    check("(a) %s: no error dialog after start and after exit" % s,
          "error dialogs: none" in L and L.count("error dialogs: none") == 2, "see log.txt")
port = open("out/t4/port-distinctive-TWX2401.dat", "rb").read()
rb = os.path.join(res, "port-distinctive", "readback-TWX2401.dat")
check("(b) original's re-saved file == port-written file", os.path.exists(rb) and open(rb, "rb").read() == port,
      "%d bytes, sha256 %s" % (len(port), hashlib.sha256(port).hexdigest()[:16]))
def boxes(s):
    t = open(os.path.join(res, s, "checks.txt")).read()
    return dict(re.findall(r"(\w+)=(\d)", t))
a, c = boxes("port-distinctive"), boxes("defaults-control")
want = dict(reconnect="1", broadcast="0", cache="1", localecho="1", streaming="0", lerkers="1", external="1",
            logdata="1", ansi="1", binary="1", notify="0")
check("(c) check boxes show the port-written values", a == want, "got %s" % a)
check("(c) ... and differ from the no-file control", a != c, "control %s" % c)
# a 2.6.21a file renamed to TWX2401.dat: what the original saves vs what the port saves for the same file
r26 = os.path.join(res, "file-2621-renamed", "readback-TWX2401.dat")
p26 = open("out/t4/port-from-2621-TWX2401.dat", "rb").read()
g27 = open("fixtures/golden/t4/wine/2.7.00a-dbopen-setup-ok/TWX2401.dat", "rb").read()
if os.path.exists(r26):
    o26 = open(r26, "rb").read()
    check("2.6.21a file renamed: original's re-save == port's save of that file", o26 == p26,
          "original %d bytes, port %d bytes" % (len(o26), len(p26)))
    check("2.6.21a file renamed: ... == the original's own 2.7.00a file for the same scenario", o26 == g27, "%d bytes" % len(g27))
else:
    check("2.6.21a file renamed: original saved a file", False, "none written")
rd = os.path.join(res, "defaults-control", "readback-TWX2401.dat")
g = open("fixtures/golden/t4/wine/2.7.00a-nodb-defaults/TWX2401.dat", "rb").read()
check("control: no input file -> original's save == committed nodb-defaults golden",
      os.path.exists(rd) and open(rd, "rb").read() == g, "%d bytes" % len(g))
text = "\n".join(out) + "\n"
open(os.path.join(res, "summary.txt"), "w").write(text)
print(text + ("T4 original-reads-port: PASS" if ok else "T4 original-reads-port: FAIL"))
sys.exit(0 if ok else 1)
PY
