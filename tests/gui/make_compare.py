#!/usr/bin/env python3
"""Build the T8 contact sheet test-results/phase4/compare.html (stdlib only).

    python3 tests/gui/make_compare.py [--dir test-results/phase4] [--notes tests/gui/compare_notes.json]

One row per screenshot id of the reference set (test-results/phase4/reference/manifest.json,
the ORIGINAL under Wine), then the same id from each build: qt6 (Linux, Xvfb + openbox +
stalonetray), win32 (the win64 build under Wine), the original and the port on a native Windows
runner (windows-native/, from the ci/gui-windows workflow, when downloaded) and gtk2 (secondary). Image paths are relative, so the folder can be
opened or copied as is. Per-row notes (observed defects) come from --notes; the form check and
the GUI-vs-twxpd session comparison are summarised at the top when present.
"""
import argparse
import html
import json
import os

COLS = [("reference", "Original 2.7.00a (Wine)"), ("qt6", "Port qt6 (Linux product)"),
        ("win32", "Port win32 (Wine)"), ("windows-native/original", "Original 2.7.00a (native Windows)"),
        ("windows-native/port", "Port win32 (native Windows)"), ("macos-arm64", "Port Cocoa (macOS arm64, CI)"),
        ("macos-x86_64", "Port Cocoa (macOS x86_64, CI)"), ("gtk2", "Port gtk2 (secondary)")]
EXTRA = ["setup-server-filled"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default="test-results/phase4")
    ap.add_argument("--notes", default="tests/gui/compare_notes.json")
    a = ap.parse_args()
    with open(os.path.join(a.dir, "reference", "manifest.json")) as f:
        man = json.load(f)
    shots = man.get("shots") or man.get("items") or man.get("screenshots") or []
    ids = [s["id"] for s in shots] + [e for e in EXTRA if e not in [s["id"] for s in shots]]
    refnotes = {s["id"]: s.get("notes", "") for s in shots}
    notes = {}
    if os.path.exists(a.notes):
        with open(a.notes) as f:
            notes = json.load(f)
    out = ["<!doctype html><html><head><meta charset='utf-8'><title>TWX GUI compare</title>",
           "<style>body{font:13px sans-serif;margin:16px;background:#f4f4f4}"
           "table{border-collapse:collapse}td,th{border:1px solid #bbb;padding:6px;vertical-align:top;background:#fff}"
           "th{background:#e8e8e8;position:sticky;top:0}img{max-width:420px;display:block}"
           ".id{font-weight:bold;white-space:nowrap}.miss{color:#a00}.note{max-width:300px}"
           "pre{white-space:pre-wrap;background:#fff;border:1px solid #ccc;padding:8px}</style></head><body>",
           "<h1>TWX Proxy GUI: original vs port (Phase 4, T8)</h1>",
           "<p>Xvfb 1280x1024x24 for every column. Original: %s under Wine %s. Port: Lazarus 4.8 / FPC 3.2.2; "
           "Linux builds under openbox + stalonetray (twxg/gui-test), win32 build under Wine like the original "
           "(no window manager, Wine draws the frames). Cropped to the window (menus: to what changed on screen); "
           "full-screen versions are in each column's <code>full/</code> folder.</p>" % (
               html.escape(str(man.get("twx_build", ""))), html.escape(str(man.get("wine_version", ""))))]
    fc = os.path.join(a.dir, "form-check.json")
    if os.path.exists(fc):
        with open(fc) as f:
            rep = json.load(f)
        out.append("<h2>Form check (tests/gui/check_forms.py)</h2><pre>")
        for form, r in rep["forms"].items():
            out.append(html.escape("%-12s %3d components: %3d identical, %2d with allowlisted differences, %d not allowlisted" % (
                form, r["components"], r["identical"], r["with_differences"], r["unallowed"])))
        out.append("</pre>")
    sc = os.path.join(a.dir, "gui-vs-twxpd.json")
    if os.path.exists(sc):
        with open(sc) as f:
            rep = json.load(f)
        out.append("<h2>GUI vs headless twxpd (tests/gui/compare_sessions.py)</h2><pre>")
        out.append(html.escape("twxpd round trip (terminal->proxy->server->proxy->terminal) median %.2f ms" % rep["headless_latency_ms"]["median"]))
        for r in rep["runs"]:
            out.append(html.escape("%s: %s; settings %s; exit %s/%s; RTT median %.2f ms" % (
                r["run"].split("/")[-1], ", ".join("%s %s" % (k, v.split(" ")[0]) for k, v in r["steps"].items()),
                r["settings"].split(" ")[0], r.get("exit-status-phase1", "-"), r.get("exit-status-phase2", "-"),
                r.get("latency_ms", {}).get("median", float("nan")))))
        out.append("</pre>")
    cl = os.path.join(a.dir, "clipping", "table.md")
    if os.path.exists(cl):
        with open(cl) as f:
            out.append("<h2>Clipped captions per font (tests/gui/check_clipping.py, Qt6)</h2><pre>%s</pre>"
                       % html.escape(f.read()))
    for name, title in (("t4-gui/report.json", "T4 through the GUI (tests/gui/t4_gui.py)"),
                        ("replay-gui/linux-summary.json", "T3/T5/T6 replays through the GUI, Qt6 (tests/gui/replay_gui.py)"),
                        ("replay-gui/win64-summary.json", "T3/T5/T6 replays through the GUI, win64 under Wine")):
        pth = os.path.join(a.dir, name)
        if os.path.exists(pth):
            with open(pth) as f:
                rep = json.load(f)
            lines = []
            for k, v in rep.items():
                ok = v.get("passed", v.get("identical"))
                lines.append("%s %s" % ("PASS" if ok else "FAIL", k))
            out.append("<h2>%s</h2><pre>%s</pre>" % (html.escape(title), html.escape("\n".join(lines))))
    out.append("<table><tr><th>id</th>%s<th>notes</th></tr>" % "".join("<th>%s</th>" % html.escape(t) for _, t in COLS))
    for i in ids:
        out.append("<tr><td class='id'>%s</td>" % html.escape(i))
        for col, _ in COLS:
            p = os.path.join(col, i + ".png")
            if not os.path.isdir(os.path.join(a.dir, col)):
                out.append("<td class='miss'>no run</td>")
            elif os.path.exists(os.path.join(a.dir, p)):
                out.append("<td><a href='%s'><img src='%s' loading='lazy'></a></td>" % (
                    html.escape(os.path.join(col, "full", i + ".png")), html.escape(p)))
            else:
                out.append("<td class='miss'>not captured</td>")
        n = notes.get(i, "")
        r = refnotes.get(i, "")
        out.append("<td class='note'>%s%s</td></tr>" % (
            html.escape(n), ("<br><small>original: %s</small>" % html.escape(r)) if r else ""))
    out.append("</table></body></html>")
    path = os.path.join(a.dir, "compare.html")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(out))
    print("wrote", path, "(%d ids)" % len(ids))


if __name__ == "__main__":
    main()
