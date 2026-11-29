#!/usr/bin/env python3
"""Clipped-caption check for the GUI forms on Linux/Qt6 (Phase 4, fonts).

    python3 tests/gui/check_clipping.py [--no-run] [--out test-results/phase4/clipping]

Every form keeps the ORIGINAL geometry (tests/gui/check_forms.py), but the original's face,
MS Sans Serif 8 pt, does not exist on Linux; gui/UILook.pas picks a replacement at run time.
This check measures every caption with the real widgetset and fails if one does not fit.

1. Runs the test build out/bin/linux-x86_64/twxp-qt6-layoutcheck (build-gui.mk layoutcheck;
   gui/LayoutCheck.pas) under Xvfb in the twxg/gui-test image, once per scenario:
     chain          the run-time choice with the image's full font set   <- the gate
     chain-nowine   the same with Wine's font files hidden (no fonts-wine)
     chain-minimal  the same with only DejaVu (fonts-dejavu-core) visible to fontconfig
     chain-bare     both: no Wine fonts and only DejaVu (the last resort, fontconfig's substitute)
     <face>         each candidate face forced, for the table
   Each run writes one JSON line per control (caption, resolved font, text width in pixels,
   preferred width of check boxes and radio buttons).
2. Compares the widths with the space the ORIGINAL form gives each caption (the .dfm at
   e38486e, parsed by tests/gui/dfmparse.py):
     TLabel        auto-sized: from its left edge to the nearest control to its right on the same
                   rows (or the parent's client edge; right-aligned labels grow to the left);
                   fixed size: its width
     TCheckBox,
     TRadioButton  the painted width (box + gap + caption, measured on a scratch copy) within its width and
                   left of the nearest control to its right on the same rows
     TButton       caption + 4 px within its width
     TGroupBox     caption + 16 px within its width
     TMemo         hint memos (not the License text, which wraps in the original too): every
                   line within the client width, i.e. no extra wrapped lines
3. Writes <out>/table.md and <out>/report.json (clipped captions per scenario, with the words)
   and exits 1 if the gate scenario has any clipped caption.
"""
import argparse
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dfmparse  # noqa: E402
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'lib'))
import slots  # noqa: E402  (host-wide limit on Xvfb containers)
from dump_dfm import FORMS, flatten  # noqa: E402

CANDIDATES = ["none", "wine", "Liberation Sans", "Arimo", "DejaVu Sans Condensed", "Noto Sans",
              "FreeSans", "Nimbus Sans", "DejaVu Sans"]
SCENARIOS = ["chain", "chain-nowine", "chain-minimal", "chain-bare"] + CANDIDATES
GATE = "chain"
BIN = "out/bin/linux-x86_64/twxp-qt6-layoutcheck"
# memos whose text is a paragraph that wraps in the original as well
WRAPPING_MEMOS = {("FormLicense", "memLicense")}

RUNNER = r'''
set -u
export DISPLAY=:99 QT_QPA_PLATFORM=xcb NO_AT_BRIDGE=1
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
for i in $(seq 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.1; done
mkdir -p /tmp/minfc
cat >/tmp/minfc/fonts.conf <<'EOF'
<?xml version="1.0"?><!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig><dir>/usr/share/fonts/truetype/dejavu</dir><cachedir>/tmp/minfc/cache</cachedir>
<include ignore_missing="yes">/etc/fonts/conf.d/60-latin.conf</include></fontconfig>
EOF
run() { # run NAME [env...]
  local n=$1; shift
  rm -rf /tmp/prog; mkdir -p /tmp/prog/data /tmp/prog/scripts
  cp /work/@BIN@ /tmp/prog/twxp
  ( cd /tmp/prog && env "$@" TWXP_LAYOUT_OUT="/work/@OUT@/raw/$n.jsonl" timeout 60 ./twxp \
      >"/work/@OUT@/raw/$n.log" 2>&1 )
  echo "$n rc=$?"
}
mkdir -p /work/@OUT@/raw
for s in @SCEN@; do
  case "$s" in
    chain) run chain ;;
    chain-minimal) run chain-minimal FONTCONFIG_FILE=/tmp/minfc/fonts.conf ;;
    chain-bare) mv /usr/share/wine/fonts /usr/share/wine/fonts.hidden
                run chain-bare FONTCONFIG_FILE=/tmp/minfc/fonts.conf
                mv /usr/share/wine/fonts.hidden /usr/share/wine/fonts ;;
    chain-nowine) mv /usr/share/wine/fonts /usr/share/wine/fonts.hidden; run chain-nowine; mv /usr/share/wine/fonts.hidden /usr/share/wine/fonts ;;
    *) run "$s" TWXP_LAYOUT_FONT="$s" ;;
  esac
done
chown -R @HOSTID@ /work/@OUT@
'''


def run_all(out):
    scen = " ".join("'%s'" % s for s in SCENARIOS)
    script = (RUNNER.replace("@BIN@", BIN).replace("@OUT@", out).replace("@SCEN@", scen)
              .replace("@HOSTID@", "%d:%d" % (os.getuid(), os.getgid())))
    with slots.slots(1, "gui clipping check"):
        subprocess.run(["docker", "run", "--rm", "--name", "twxg-clip-%d" % os.getpid(),
                        "-v", "%s:/work" % os.getcwd(), "twxg/gui-test", "bash", "-c", script], check=True)


def original_forms():
    res = {}
    for form, used in FORMS.items():
        if not used:
            continue
        data = subprocess.run(["git", "show", "e38486e:Source/TWX27/%s.dfm" % form], check=True,
                              capture_output=True).stdout
        res[form] = flatten(dfmparse.parse_bytes(data, "dfm"))
    return res


def geom(c):
    p = c["props"]
    return p.get("Left", 0), p.get("Top", 0), p.get("Width", 0), p.get("Height", 0)


def client_width(comps, name):
    """Client width of a container in the original (Windows metrics)."""
    c = comps[name]
    p = c["props"]
    if "ClientWidth" in p:
        return p["ClientWidth"]
    if c["class"] == "TTabSheet":
        return client_width(comps, c["parent"]) - 8      # page control border and tab margins
    if c["class"] == "TPageControl":
        return p.get("Width", 0)
    if c["class"] in ("TPanel", "TGroupBox"):
        return p.get("Width", 0) - (4 if c["class"] == "TGroupBox" else 2)
    return p.get("Width", 0)


def hidden(comps, c):
    """never shown: on a tab sheet with TabVisible = False (the Registration and Auth Proxy
    tabs of Setup), or not visible itself"""
    while c is not None:
        if c["props"].get("TabVisible") == "False" or c["props"].get("Visible") == "False":
            return True
        c = comps.get(c["parent"]) if c["parent"] else None
    return False


def room_right(comps, c):
    """x where the caption must end: nearest sibling to the right on the same rows, or the
    parent's client edge."""
    l, t, w, h = geom(c)
    edge = client_width(comps, c["parent"])
    for s in comps.values():
        if s is c or s["parent"] != c["parent"] or s["class"] in ("TMenuItem", "TImageList"):
            continue
        if s["props"].get("Visible") == "False":
            continue
        sl, st, sw, sh = geom(s)
        if sw == 0 or sh == 0:
            continue
        if st < t + h and t < st + sh and sl > l:
            edge = min(edge, sl)
    return edge


def room_left(comps, c):
    l, t, w, h = geom(c)
    edge = 0
    for s in comps.values():
        if s is c or s["parent"] != c["parent"]:
            continue
        sl, st, sw, sh = geom(s)
        if sw == 0 or sh == 0:
            continue
        if st < t + h and t < st + sh and sl + sw <= l + w and sl < l:
            edge = max(edge, sl + sw)
    return edge


# Labels the port adds in code (not in the original .dfm): (form, name) -> width, height. Wrapped
# text must fit the height (the About box build line, gui/FormAbout.pas: 186 x 39).
PORT_LABELS = {("FormAbout", "lbBuild"): (186, 39)}


def analyse(forms, rows):
    """-> list of clipped items {form, name, class, text, need, room}"""
    clipped = []
    checked = 0
    for r in rows:
        if r.get("meta"):
            continue
        pl = PORT_LABELS.get((r["form"], r["name"]))
        if pl and r.get("text"):
            checked += 1
            need = -(-r["text_w"] // pl[0]) * r["text_h"]
            if need > pl[1]:
                clipped.append({"form": r["form"], "name": r["name"], "class": "TLabel",
                                "text": r["text"], "need": need, "room": pl[1], "font": r.get("font")})
            continue
        comps = {c["name"]: c for c in forms[r["form"]]}
        c = comps.get(r["name"])
        if c is None or c["depth"] == 0 or hidden(comps, c):
            continue
        cls = c["class"]
        p = c["props"]
        l, t, w, h = geom(c)
        need = room = None
        if cls == "TLabel" and r.get("text"):
            if p.get("WordWrap") == "True":
                # wrapped text: the lines it needs (approximately: total width / label width)
                # must fit the label's height
                need = -(-r["text_w"] // max(w, 1)) * r["text_h"]
                room = h
            elif p.get("AutoSize", "True") == "False":
                need, room = r["text_w"], w
            elif p.get("Alignment") == "taRightJustify":
                need, room = r["text_w"], l + w - room_left(comps, c)
            else:
                need, room = r["text_w"], room_right(comps, c) - l
        elif cls in ("TCheckBox", "TRadioButton") and r.get("text"):
            need = r["painted_w"] if r.get("painted_w", -1) > 0 else r["pref_w"]
            room = min(w, room_right(comps, c) - l)
        elif cls == "TButton" and r.get("text"):
            need, room = r["text_w"] + 4, w
        elif cls == "TGroupBox" and r.get("text"):
            need, room = r["text_w"] + 16, w
        elif cls in ("TMemo", "TRichEdit") and (r["form"], r["name"]) not in WRAPPING_MEMOS and r.get("lines"):
            sb = 17 if p.get("ScrollBars") in ("ssVertical", "ssBoth") else 0
            room = w - 4 - sb - 8                              # borders, scroll bar, text margins
            need = max(x["w"] for x in r["lines"])
        if need is None:
            continue
        checked += 1
        if need > room:
            clipped.append({"form": r["form"], "name": r["name"], "class": cls,
                            "text": r.get("text") or " / ".join(x["text"] for x in r["lines"]),
                            "need": need, "room": room, "font": r.get("font")})
    return checked, clipped


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="test-results/phase4/clipping")
    ap.add_argument("--no-run", action="store_true", help="analyse the existing raw/*.jsonl only")
    ap.add_argument("--scenarios", help="comma-separated scenario names for --no-run (raw files made elsewhere, "
                    "e.g. on macOS: chain,Helvetica,Arial); the first is the gate")
    a = ap.parse_args()
    global SCENARIOS, GATE
    if a.scenarios:
        SCENARIOS = a.scenarios.split(",")
        GATE = SCENARIOS[0]
    if not a.no_run:
        if not os.path.exists(BIN):
            sys.exit("missing %s: make -f build-gui.mk layoutcheck (in the toolchain image)" % BIN)
        run_all(a.out)
    forms = original_forms()
    report = {}
    lines = ["| scenario | face used (source) | captions checked | clipped | clipped captions |",
             "|---|---|---|---|---|"]
    for s in SCENARIOS:
        path = os.path.join(a.out, "raw", s + ".jsonl")
        if not os.path.exists(path):
            report[s] = {"error": "no output"}
            lines.append("| %s | - | - | ERROR | no output (see raw/%s.log) |" % (s, s))
            continue
        with open(path, encoding="latin-1") as f:
            rows = [json.loads(x) for x in f if x.strip()]
        meta = rows[0] if rows and rows[0].get("meta") else {}
        checked, clipped = analyse(forms, rows)
        report[s] = {"meta": meta, "checked": checked, "clipped": clipped}
        face = meta.get("face") or "MS Sans Serif (fontconfig substitute)"
        lines.append("| %s | %s (%s) | %d | %d | %s |" % (
            s, face, meta.get("source", "?"), checked, len(clipped),
            "; ".join("%s.%s '%s' %d>%d" % (c["form"][4:], c["name"], c["text"][:40], c["need"], c["room"])
                      for c in clipped)))
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "report.json"), "w") as f:
        json.dump(report, f, indent=1)
    with open(os.path.join(a.out, "table.md"), "w") as f:
        f.write("\n".join(lines) + "\n")
    print("\n".join(lines))
    gate = report.get(GATE, {})
    ok = "clipped" in gate and not gate["clipped"]
    print("clipping check (%s): %s -> %s" % (GATE, "PASS" if ok else "FAIL", a.out))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
