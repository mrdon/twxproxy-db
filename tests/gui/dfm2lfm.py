#!/usr/bin/env python3
"""Mechanical Delphi .dfm -> Lazarus .lfm conversion of the TWX forms (stdlib only).

    python3 tests/gui/dfm2lfm.py FILE.lfm...     (converts in place; input is the renamed .dfm)

Line-based, so the .lfm stays a minimal diff of the .dfm. What it changes, and why (each item is
also an allowlist reason in tests/gui/form_allowlist.json):

  * encoding: the .dfm is cp1252 (Delphi 2007 ANSI); an .lfm is UTF-8. Only raw bytes > 127
    inside string literals are affected (FormAbout's copyright sign).
  * properties the LCL does not have, removed:
      OldCreateOrder            VCL-only form streaming flag (Lazarus' converter drops it too)
      TextHeight                VCL design-time text metric (the LCL has no such property)
      ExplicitLeft/Top/Width/Height   Delphi 2006+ design-time "explicit bounds" of aligned or
                                hidden controls; the LCL has no such properties
      Ctl3D on dialogs          TColorDialog.Ctl3D does not exist in the LCL
  * classes with no LCL equivalent, mapped to the closest one:
      TRichEdit -> TMemo        the LCL has no RichEdit; the History form only uses it as a
                                plain read-only text list (Lines.Add/Clear, Font, Color)

Everything else (names, classes, geometry, fonts, captions, tab order, menus, shortcuts, hints,
event handler names, binary Icon/ImageList/Picture data: the LCL reads Delphi's formats) is
kept byte for byte.
"""

import re
import sys

DROP_ALWAYS = re.compile(r"^\s*(OldCreateOrder|TextHeight|ExplicitLeft|ExplicitTop|ExplicitWidth|ExplicitHeight)\s*=")
CLASS_MAP = {"TRichEdit": "TMemo"}
# (class, property) pairs the LCL lacks
DROP_FOR_CLASS = {("TColorDialog", "Ctl3D"), ("TFontDialog", "Ctl3D")}

OBJ = re.compile(r"^(\s*)(object|inherited|inline)\s+(\w+)\s*:\s*(\w+)(.*)$")
PROP = re.compile(r"^\s*([A-Za-z_][\w.]*)\s*=")


def convert(data):
    text = data.decode("cp1252")
    out = []
    stack = []
    for line in text.splitlines(keepends=True):
        m = OBJ.match(line)
        if m:
            cls = m.group(4)
            stack.append(cls)
            if cls in CLASS_MAP:
                line = "%s%s %s: %s%s%s" % (m.group(1), m.group(2), m.group(3), CLASS_MAP[cls], m.group(5),
                                            "\r\n" if line.endswith("\r\n") else "\n")
            out.append(line)
            continue
        if re.match(r"^\s*end\s*$", line) and stack:
            stack.pop()
            out.append(line)
            continue
        if DROP_ALWAYS.match(line):
            continue
        p = PROP.match(line)
        if p and stack and (stack[-1], p.group(1)) in DROP_FOR_CLASS:
            continue
        out.append(line)
    return "".join(out).encode("utf-8")


def main():
    for path in sys.argv[1:]:
        with open(path, "rb") as f:
            data = f.read()
        new = convert(data)
        if new != data:
            with open(path, "wb") as f:
                f.write(new)
            print("converted", path)
        else:
            print("unchanged", path)


if __name__ == "__main__":
    main()
