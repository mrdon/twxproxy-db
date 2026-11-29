"""Parser for Delphi .dfm / Lazarus .lfm text form files (stdlib only).

Both formats share the same grammar:

    object|inherited|inline NAME: CLASS [ '[' index ']' ]
      Prop = value
      Prop.Sub = value
      object ... end
    end

Values: integers, floats, identifiers (incl. True/False), strings ('..' with #nnn codes and
'+' continuation across lines), sets [a, b], lists ( v v v ), binary { hex }, collections
< item ... end >.

parse(text) returns the root component as a dict:
    {"name", "class", "props": {name: value}, "children": [component...], "line"}
Values: int, float, str (strings keep their decoded text; identifiers are {"ident": "X"}),
{"set": [...]}, {"list": [...]}, {"binary": nbytes, "sha1": hex}, {"collection": [ {props} ]}.

Strings: the DFM is single-byte (cp1252 in Delphi 2007); #nnn codes are taken as code points
(cp1252 for 128..255 in a .dfm, Unicode in an .lfm). Raw bytes >127 are decoded with the
caller-given encoding (cp1252 for .dfm, utf-8 for .lfm).
"""

import hashlib
import re

CP1252_SPECIAL = bytes(range(128, 160)).decode("cp1252", errors="replace")


class ParseError(Exception):
    pass


class _Lexer:
    TOKEN = re.compile(
        r"""
        (?P<ws>[ \t\r\n]+)
      | (?P<str>(?:'(?:[^'\n]|'')*'|\#\$?[0-9A-Fa-f]+)+)
      | (?P<num>[-+]?(?:\d+\.\d*(?:[eE][-+]?\d+)?|\d+[eE][-+]?\d+|\$[0-9A-Fa-f]+|\d+))
      | (?P<ident>[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)
      | (?P<binary>\{[0-9A-Fa-f\s]*\})
      | (?P<punct>[=:\[\],()<>+\-])
        """,
        re.VERBOSE,
    )

    def __init__(self, text, codepoints):
        self.text = text
        self.pos = 0
        self.codepoints = codepoints  # how #nnn maps: 'cp1252' or 'unicode'
        self.tokens = []
        self._lex()
        self.i = 0

    def _lex(self):
        t = self.text
        line = 1
        while self.pos < len(t):
            m = self.TOKEN.match(t, self.pos)
            if not m:
                raise ParseError("line %d: cannot lex %r" % (line, t[self.pos:self.pos + 20]))
            kind = m.lastgroup
            val = m.group(kind)
            if kind != "ws":
                self.tokens.append((kind, val, line))
            line += val.count("\n")
            self.pos = m.end()
        self.tokens.append(("eof", "", line))

    def peek(self, k=0):
        return self.tokens[self.i + k]

    def next(self):
        tok = self.tokens[self.i]
        self.i += 1
        return tok

    def expect(self, kind, val=None):
        tok = self.next()
        if tok[0] != kind or (val is not None and tok[1].lower() != val.lower()):
            raise ParseError("line %d: expected %s %r, got %s %r" % (tok[2], kind, val, tok[0], tok[1]))
        return tok

    def decode_string(self, s):
        out = []
        i = 0
        while i < len(s):
            if s[i] == "'":
                j = i + 1
                buf = []
                while True:
                    if s[j] == "'":
                        if j + 1 < len(s) and s[j + 1] == "'":
                            buf.append("'")
                            j += 2
                            continue
                        break
                    buf.append(s[j])
                    j += 1
                out.append("".join(buf))
                i = j + 1
            elif s[i] == "#":
                m = re.match(r"#(\$[0-9A-Fa-f]+|\d+)", s[i:])
                code = m.group(1)
                n = int(code[1:], 16) if code.startswith("$") else int(code)
                if self.codepoints == "cp1252" and 128 <= n <= 255:
                    out.append(bytes([n]).decode("cp1252", errors="replace"))
                else:
                    out.append(chr(n))
                i += m.end()
            else:
                raise ParseError("bad string %r" % s)
        return "".join(out)


def _parse_value(lx):
    kind, val, line = lx.next()
    if kind == "str":
        s = lx.decode_string(val)
        # continuation: 'abc' + 'def'
        while lx.peek()[0] == "punct" and lx.peek()[1] == "+" and lx.peek(1)[0] == "str":
            lx.next()
            s += lx.decode_string(lx.next()[1])
        return s
    if kind == "num":
        if val.startswith("$"):
            return int(val[1:], 16)
        if re.search(r"[.eE]", val):
            return float(val)
        return int(val)
    if kind == "punct" and val == "-" and lx.peek()[0] == "num":
        v = _parse_value(lx)
        return -v
    if kind == "ident":
        return {"ident": val}
    if kind == "binary":
        hexs = re.sub(r"[\s{}]", "", val)
        data = bytes.fromhex(hexs)
        return {"binary": len(data), "sha1": hashlib.sha1(data).hexdigest(), "head": data[:8].hex()}
    if kind == "punct" and val == "[":
        items = []
        while not (lx.peek()[0] == "punct" and lx.peek()[1] == "]"):
            items.append(_parse_value(lx))
            if lx.peek()[0] == "punct" and lx.peek()[1] == ",":
                lx.next()
        lx.next()
        return {"set": [i["ident"] if isinstance(i, dict) and "ident" in i else i for i in items]}
    if kind == "punct" and val == "(":
        items = []
        while not (lx.peek()[0] == "punct" and lx.peek()[1] == ")"):
            items.append(_parse_value(lx))
        lx.next()
        return {"list": items}
    if kind == "punct" and val == "<":
        items = []
        while not (lx.peek()[0] == "punct" and lx.peek()[1] == ">"):
            lx.expect("ident", "item")
            props = {}
            while not (lx.peek()[0] == "ident" and lx.peek()[1].lower() == "end"):
                pname = lx.expect("ident")[1]
                lx.expect("punct", "=")
                props[pname] = _parse_value(lx)
            lx.next()
            items.append(props)
        lx.next()
        return {"collection": items}
    raise ParseError("line %d: unexpected value token %s %r" % (line, kind, val))


def _parse_object(lx):
    kind, kw, line = lx.next()
    if kind != "ident" or kw.lower() not in ("object", "inherited", "inline"):
        raise ParseError("line %d: expected object, got %r" % (line, kw))
    name = lx.expect("ident")[1]
    cls = None
    if lx.peek()[0] == "punct" and lx.peek()[1] == ":":
        lx.next()
        cls = lx.expect("ident")[1]
    else:
        # anonymous: "object TFoo"
        name, cls = "", name
    if lx.peek()[0] == "punct" and lx.peek()[1] == "[":
        lx.next()
        lx.next()
        lx.expect("punct", "]")
    comp = {"name": name, "class": cls, "kind": kw.lower(), "line": line, "props": {}, "children": []}
    order = []
    while True:
        tok = lx.peek()
        if tok[0] == "ident" and tok[1].lower() == "end":
            lx.next()
            break
        if tok[0] == "ident" and tok[1].lower() in ("object", "inherited", "inline") and lx.peek(1)[0] == "ident":
            comp["children"].append(_parse_object(lx))
            continue
        pname = lx.expect("ident")[1]
        lx.expect("punct", "=")
        comp["props"][pname] = _parse_value(lx)
        order.append(pname)
    comp["prop_order"] = order
    return comp


def parse(text, kind="dfm"):
    """Parse .dfm (kind='dfm', single-byte cp1252) or .lfm (kind='lfm', utf-8) text."""
    lx = _Lexer(text, "cp1252" if kind == "dfm" else "unicode")
    root = _parse_object(lx)
    return root


def parse_bytes(data, kind="dfm"):
    return parse(data.decode("cp1252" if kind == "dfm" else "utf-8"), kind)


def walk(comp, parent=None, depth=0):
    """Yield (component, parent, depth) depth-first in file order."""
    yield comp, parent, depth
    for ch in comp["children"]:
        yield from walk(ch, comp, depth + 1)


def ident(v):
    return v["ident"] if isinstance(v, dict) and "ident" in v else None
