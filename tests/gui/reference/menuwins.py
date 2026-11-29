#!/usr/bin/env python3
"""Print geometry 'x y w h' of every viewable, unnamed top-level twxp.exe window
(Wine popup menus), one per line, left-to-right."""
import re, subprocess
out = subprocess.run(["xwininfo", "-root", "-children"], capture_output=True, text=True).stdout
res = []
for m in re.finditer(r'^\s+(0x[0-9a-f]+) (.*?): \("twxp.exe" "twxp.exe"\)\s+(\d+)x(\d+)\+(-?\d+)\+(-?\d+)', out, re.M):
    wid, name, w, h, x, y = m.groups()
    if name != "(has no name)":
        continue
    info = subprocess.run(["xwininfo", "-id", wid], capture_output=True, text=True).stdout
    if "IsViewable" not in info or int(w) < 20 or int(h) < 20:
        continue
    res.append((int(x), int(y), int(w), int(h)))
for r in sorted(res):
    print(*r)
