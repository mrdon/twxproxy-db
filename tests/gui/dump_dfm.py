#!/usr/bin/env python3
"""Dump the ORIGINAL forms' component trees to machine-readable JSON.

    python3 tests/gui/dump_dfm.py [--rev e38486e] [--out out/gui/dfm]

Reads each .dfm from git (the pristine upstream tip by default, so the dump does not depend on
the working tree, where the forms are converted to .lfm) and writes out/gui/dfm/<Form>.json:

  {"form": "FormSetup", "source": "e38486e:Source/TWX27/FormSetup.dfm",
   "components": [ {name, class, parent, path, depth, index, geometry{Left,Top,Width,Height,
                    ClientWidth,ClientHeight}, caption, text, hint, show_hint, tab_order,
                    tab_stop, visible, enabled, align, anchors, font{...}, parent_font,
                    menu{shortcut, checked, default, image_index, radio_item, group_index},
                    events{OnX: handler}, props{all raw props}} ... ]}

This is the reference tests/gui/check_forms.py compares the converted .lfm files against.
"""

import argparse
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dfmparse  # noqa: E402

# forms of TWXP.dpr (the GUI program); the dead forms are dumped too, marked used=False
FORMS = {
    "FormMain": True,
    "FormSetup": True,
    "FormHistory": True,
    "FormAbout": True,
    "FormLicense": True,
    "FormChangeIcon": False,
    "FormUpgrade": False,
    "Debug": False,
    "FormCap": False,
    "FormCapFind": False,
}

GEOM = ("Left", "Top", "Width", "Height", "ClientWidth", "ClientHeight")
FONT_KEYS = ("Font.Charset", "Font.Color", "Font.Height", "Font.Name", "Font.Style", "Font.Pitch")


def jsonable(v):
    if isinstance(v, dict) and "ident" in v:
        return v["ident"]
    return v


def flatten(root):
    out = []
    paths = {}
    counters = {}

    def visit(comp, parent, depth):
        ppath = paths.get(id(parent), "") if parent else ""
        path = (ppath + "/" if ppath else "") + comp["name"]
        paths[id(comp)] = path
        idx = counters.get(id(parent), 0)
        counters[id(parent)] = idx + 1
        p = comp["props"]
        rec = {
            "name": comp["name"],
            "class": comp["class"],
            "parent": parent["name"] if parent else None,
            "path": path,
            "depth": depth,
            "index": idx,
            "geometry": {k: p[k] for k in GEOM if k in p},
            "caption": p.get("Caption"),
            "text": p.get("Text"),
            "hint": p.get("Hint"),
            "show_hint": jsonable(p.get("ShowHint")),
            "tab_order": p.get("TabOrder"),
            "tab_stop": jsonable(p.get("TabStop")),
            "visible": jsonable(p.get("Visible")),
            "enabled": jsonable(p.get("Enabled")),
            "align": jsonable(p.get("Align")),
            "anchors": (p.get("Anchors") or {}).get("set") if isinstance(p.get("Anchors"), dict) else None,
            "font": {k[5:]: jsonable(p[k]) for k in FONT_KEYS if k in p},
            "parent_font": jsonable(p.get("ParentFont")),
            "menu": None,
            "events": {k: jsonable(v) for k, v in p.items() if k.startswith("On")},
            "props": {k: jsonable(v) for k, v in p.items()},
        }
        if comp["class"] in ("TMenuItem",):
            rec["menu"] = {
                "shortcut": p.get("ShortCut"),
                "checked": jsonable(p.get("Checked")),
                "default": jsonable(p.get("Default")),
                "image_index": p.get("ImageIndex"),
                "radio_item": jsonable(p.get("RadioItem")),
                "group_index": p.get("GroupIndex"),
            }
        out.append(rec)

    for comp, parent, depth in dfmparse.walk(root):
        visit(comp, parent, depth)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rev", default="e38486e")
    ap.add_argument("--out", default="out/gui/dfm")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    for form, used in FORMS.items():
        src = "%s:Source/TWX27/%s.dfm" % (args.rev, form)
        data = subprocess.run(["git", "show", src], check=True, capture_output=True).stdout
        root = dfmparse.parse_bytes(data, "dfm")
        doc = {
            "form": form,
            "source": src,
            "used_by_twxp_dpr": used,
            "root_class": root["class"],
            "components": flatten(root),
        }
        path = os.path.join(args.out, form + ".json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump(doc, f, indent=1, ensure_ascii=False)
        print("%-16s %3d components -> %s" % (form, len(doc["components"]), path))


if __name__ == "__main__":
    main()
