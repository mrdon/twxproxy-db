#!/usr/bin/env python3
"""gen.py: grammar-based generator of small random TWX scripts for the differential fuzzer (fuzz.py).

A script is a list of UNITS. A unit is one statement (or one block: if/while with nested units, a
forward goto with its label, a subroutine, a trigger handler) followed by a TRACE echo
    echo "@<k> " $v1 "|" $v2 "*"
that shows on the terminal what the statement left in the variables it touched. Units are what the
minimiser (fuzz.py) removes or flattens. Every script ends with a FOOTER that dumps every scalar
variable and the first array cells, then `halt`; subroutines and trigger handlers come after it.

Placeholders, replaced by fuzz.py when a script is put into a batch (so that copies and minimised
variants of one script do not share state in a session):
    @W@  the script's own work directory under the program directory (wID)
    @K@  a per-copy unique key (names of saveVar/saveGlobal variables)
    @I@  the per-copy prefix of the script's include files (scripts\\ID_iN.ts)

Deterministic: Gen(seed, index) gives the same script for the same (seed, index). Commands and system
constants that are random, read the clock, the network, the GUI or the user are not generated:
exclusions.py lists them with the reason.
"""
import random

from exclusions import EXCLUDED

NUMS = ["0", "1", "2", "3", "7", "10", "13", "100", "255", "256", "1000", "65535", "65536", "1e3",
        "3.5", "2.5", "0.5", "1.005", "0.1", "0.3", "1.25", "3.14159265358979", "123456789.123456789",
        "0.000001", "1.", ".5", "12345", "99", "4", "5", "6", "8", "0.25", "33.333"]
# limits, overflow, precision loss: a quarter of the numbers (most of them stop the script)
EDGE = ["2147483647", "2147483648", "2147483646", "4294967295", "4294967296",
        "9223372036854775807", "9223372036854775808", "18446744073709551616",
        "99999999999999999999", "1E10", "1e18", "1e19", "1E400", "1e-400", "1.5e-7",
        "1.7976931348623157e308", "4.9e-324", "1e15", "999999999999999", "0.1e1", "5e-5"]
QNUMS = ["-1", "-7", "-2.5", "-0.5", "-2147483648", "-2147483649", "-9223372036854775808", "-0",
         "+7", " 12", "12 ", "007", "1,5", "$1", "5e", "0x10", "1e", ".", "-", "+", "1.2.3", "--3",
         "1 2", "Inf", "NaN", "1e308", "-1e308", "0.0", "00.50", "2e2", "1d3"]
STRS = ["", "a", "abc", "ABC", "Hello World", "hello world", "  spaced  out  ", "a,b,c", "a b",
        "one two three four", "x=1;y=2", "TRUE", "FALSE", "~1red~2", "aaa", "abcabc", "ab ab ab",
        "\tTab\t", "Mixed Case 123", "  lead", "trail  ", "x", "0", "1", "-", ".", " ", "  ",
        "caf\xe9", "\xff\xfe\xfd", "\xc0\xe0\xc9\xe9", "\x80\x8a\x9f", "Stra\xdfe", "\xc4\xd6\xdc\xe4\xf6\xfc",
        "\x01ctrl\x02", "\x1b[32mgreen\x1b[0m", "\x1b[1;33mYel", "line*break", "a**b", "100%",
        "semi;colon", "under_score", "q?mark", "[br]", "{c}", "a(b)c", "\xa0nbsp",
        "co-op", "coop", "\xdf", "ss", "\xe6", "ae", "ALPHA beta Gamma", "Sector 123 : 45"]
SYMS = ["#32", "#65", "#97", "#9", "#13", "#10", "#27", "#128", "#160", "#200", "#233", "#255", "#126", "#42",
        "#1", "#0"]
SYSCONST = ["TRUE", "FALSE", "CONNECTED", "CURRENTLINE", "CURRENTANSILINE", "SECTORS", "GAME", "GAMENAME",
            "LOGINNAME", "PASSWORD", "STARDOCK", "ALPHACENTAURI", "RYLOS", "CURRENTSECTOR", "TWXPARAMCOUNT",
            "ANSI_0", "ANSI_1", "ANSI_7", "ANSI_10", "ANSI_15", "LINE", "ANSI", "TURNS", "CREDITS",
            "FIGHTERS", "SHIPNUMBER", "ALIGNMENT", "CORP", "TWGSTYPE", "TW2002VER", "TWGSVER",
            "SECTOR.WARPCOUNT[1]", "SECTOR.WARPS[1][1]", "SECTOR.EXPLORED[1]", "SECTOR.DENSITY[5]",
            "PORT.CLASS[1]", "PORT.EXISTS[1]", "SECTOR.WARPCOUNT[0]", "SECTOR.EXPLORED[1001]",
            "PORT.CLASS[abc]", "SECTOR.BEACON[2]", "LIBPARMCOUNT", "LIBSILENT", "SECTOR.UPDATED[3]",
            "QUICKSTATS", "SECTOR.WARPINCOUNT[1]", "SECTOR.DEADEND[1]", "TWXPARAM[0]"]
SCALARS = ["$a", "$b", "$c", "$s", "$t"]
OPS_ARITH = ["+", "-", "*", "/", "%"]
OPS_CMP = ["=", "<>", "<", ">", "<=", ">="]
OPS_BOOL = ["AND", "OR", "XOR"]
FORMATS = ["NUMBER", "CURRENCY", "DATETIMETOSTR", "STRTODATETIME", "number", "BOGUS"]
DT_FMTS = ["yyyy-mm-dd", "hh:nn:ss", "c", "dddddd", "mm/dd/yy", "dd mmm yyyy", "t", "hh:nn am/pm", "",
           "yyyy\"x\"", "z", "dddd"]


def q(s):
    """A string literal (TWX has no escapes: a '"' inside is not representable)."""
    return '"' + s.replace('"', "'") + '"'


class Gen:
    def __init__(self, seed, index):
        self.r = random.Random("%s:%d" % (seed, index))
        self.k = 0          # trace counter (unit ids)
        self.lab = 0        # label counter
        self.subs = []      # subroutine units (rendered after the footer)
        self.handlers = []  # trigger handler units
        self.n_sub = 0
        self.cmds = set()   # every command generated (coverage)
        self.fams = set()   # families
        self.files = {}     # aux files: relpath -> bytes
        self.includes = 0
        self.arrays = {"$ar": None, "$m": None, "$sa": None}
        self.depth = 0
        self.compile_error = False

    # --- values -------------------------------------------------------------------------
    def num(self):
        r = self.r.random()
        if r < 0.62:
            return self.r.choice(NUMS)
        if r < 0.77:
            return self.r.choice(EDGE)
        if r < 0.87:
            return q(self.r.choice(QNUMS))
        return q(self.r.choice(NUMS + EDGE))

    def small(self):
        r = self.r.random()
        if r < 0.7:
            return str(self.r.choice([0, 1, 2, 3, 4, 5, 6, 8, 10, 12, 20]))
        if r < 0.85:
            return q(self.r.choice(["-1", "-3", "0.5", "2.7", "abc", "", "1e2", "999999", "2147483648"]))
        return self.var()

    def count(self, big=True):
        """A length or repeat count: never a variable (one holding 2147483647 would build a 2 GB string).
        BIG: also counts above 2^32 whose low 32 bits are small or negative (repeat/padLeft/padRight
        take the low 32 bits). Never 2^31: a 2 GB string makes the original run out of memory (an
        "Unknown script run-time error") and the port run until it hits the container's memory cap."""
        r = self.r.random()
        if r < 0.8:
            return str(self.r.choice([0, 1, 2, 3, 4, 5, 6, 8, 10, 12, 20]))
        return q(self.r.choice(["-1", "-3", "0.5", "2.7", "abc", "", "1e2"] +
                               (["4294967297", "4294967296", "6442450946", "4294967303"] if big else [])))

    def str_(self):
        r = self.r.random()
        if r < 0.75:
            return q(self.r.choice(STRS))
        if r < 0.85:
            return self.r.choice(SYMS)
        return q(self.r.choice(STRS)) + " & " + self.r.choice(SYMS) + " & " + q(self.r.choice(STRS))

    def var(self):
        r = self.r.random()
        if r < 0.75:
            return self.r.choice(SCALARS)
        return self.cell()

    def cell(self):
        r = self.r.random()
        if r < 0.45:
            return "$ar[%s]" % self.r.choice(["1", "2", "3", "0", "$i", "10", "$c"])
        if r < 0.75:
            return "$sa[%s]" % self.r.choice(["1", "2", "3", "0", "4", "5", "6", "$i"])
        return "$m[%s][%s]" % (self.r.choice(["1", "2", "0"]), self.r.choice(["1", "2", "3"]))

    def sysconst(self):
        self.fams.add("sysconst")
        return self.r.choice(SYSCONST)

    def value(self):
        r = self.r.random()
        if r < 0.35:
            return self.num()
        if r < 0.65:
            return self.str_()
        if r < 0.9:
            return self.var()
        return self.sysconst()

    def nval(self):
        """A value meant to be a number (a number literal, a variable; now and then anything)."""
        r = self.r.random()
        if r < 0.6:
            return self.num()
        if r < 0.92:
            return self.var()
        return self.value()

    def join(self, a, op, b):
        sp = " " if self.r.random() < 0.8 or op in OPS_BOOL else ""
        e = "%s%s%s%s%s" % (a, sp, op, sp, b)
        return "(" + e + ")" if self.r.random() < 0.85 else e

    def nexpr(self, depth=0):
        """A numeric expression: + - * / % of numeric values."""
        if depth > 1 or self.r.random() < 0.45:
            return self.nval()
        return self.join(self.nexpr(depth + 1), self.r.choice(OPS_ARITH), self.nexpr(depth + 1))

    def sexpr(self, depth=0):
        """A string expression: values joined with &."""
        if depth > 1 or self.r.random() < 0.55:
            return self.value()
        return self.join(self.sexpr(depth + 1), "&", self.sexpr(depth + 1))

    def expr(self, depth=0):
        r = self.r.random()
        if r < 0.45:
            return self.nexpr(depth)
        if r < 0.8:
            return self.sexpr(depth)
        if r < 0.95:
            return self.cmp()
        return self.join(self.cmp(), self.r.choice(OPS_BOOL), self.cmp())

    def cmp(self):
        """A comparison: numbers with any operator, strings with = and <>."""
        if self.r.random() < 0.6:
            return self.join(self.nexpr(1), self.r.choice(OPS_CMP), self.nexpr(1))
        return self.join(self.value(), self.r.choice(["=", "<>", "=", "<>", "<", ">"]), self.value())

    def cond(self):
        r = self.r.random()
        if r < 0.65:
            c = self.cmp()
        elif r < 0.85:
            c = self.join(self.cmp(), self.r.choice(OPS_BOOL), self.cmp())
        else:
            c = self.value()
        return c if c.startswith("(") and c.endswith(")") else "(" + c + ")"

    # --- units --------------------------------------------------------------------------
    def unit(self, lines, traced, fam, cmd, kids=None, tail=None):
        self.k += 1
        self.fams.add(fam)
        for c in cmd.split():
            self.cmds.add(c.lower())
        # the unit's principal command (signatures name it): the last one that is not a plain setVar
        words = cmd.split()
        non = [w for w in words if w.lower() != "setvar"]
        u = {"id": self.k, "fam": fam, "cmd": (non[-1] if non else words[0]).lower(), "lines": list(lines), "kids": kids,
             "tail": list(tail or [])}
        if traced:
            parts = []
            for i, v in enumerate(traced):
                parts.append(("\"|\" " if i else "") + v)
            u["trace"] = 'echo "@%d " %s "*"' % (self.k, " ".join(parts))
        else:
            u["trace"] = 'echo "@%d*"' % self.k
        return u

    def target(self):
        return self.var()

    def st_arith(self):
        v = self.target()
        r = self.r.random()
        # most of the time the target holds a number first (a string in it stops the script at once)
        pre = ["setVar %s %s" % (v, self.num())] if self.r.random() < 0.6 else []
        if r < 0.45:
            c = self.r.choice(["add", "subtract", "multiply", "divide", "modulus"])
            return self.unit(pre + ["%s %s %s" % (c, v, self.nexpr(1) if self.r.random() < 0.3 else self.num())], [v],
                             "arith", c if not pre else "setVar " + c)
        if r < 0.6:
            c = self.r.choice(["round", "truncate"])
            if c == "round" and self.r.random() < 0.6:
                return self.unit(pre + ["round %s %s" % (v, self.small())], [v], "arith", c)
            return self.unit(pre + ["%s %s" % (c, v)], [v], "arith", c)
        if r < 0.7:
            # the AND/OR/XOR commands cannot be written (the compiler turns the words into operators):
            # only as operators
            op = self.r.choice(OPS_BOOL)
            return self.unit(["setVar %s (%s %s %s)" % (v, self.value(), op, self.value())], [v], "arith", "setVar(bool)")
        if r < 0.8:
            p = self.r.choice(["0", "1", "2", "3", "5", "10", "18", "20", "\"-1\"", "\"x\"", "2.5", "30"])
            return self.unit(["setPrecision %s" % p, "setVar %s %s" % (v, self.nexpr())], [v], "arith",
                             "setPrecision setVar")
        if r < 0.9:
            op = self.r.choice(["+=", "-=", "*=", "/=", "%=", "&=", ":="])
            return self.unit(pre + ["%s %s %s" % (v, op, self.num())], [v], "arith", "assignop")
        c = self.r.choice(["isNumber"])
        return self.unit(["isNumber %s %s" % (v, self.value())], [v], "arith", c)

    def st_compare(self):
        v = self.target()
        c = self.r.choice(["isEqual", "isNotEqual", "isGreater", "isLesser", "isGreaterEqual", "isLesserEqual"])
        if self.r.random() < 0.3:
            return self.unit(["setVar %s %s" % (v, self.cond())], [v], "compare", "setVar(cmp)")
        return self.unit(["%s %s %s %s" % (c, v, self.value(), self.value())], [v], "compare", c)

    def st_setvar(self):
        v = self.target()
        return self.unit(["setVar %s %s" % (v, self.expr())], [v], "expr", "setVar")

    def st_string(self):
        v = self.target()
        s = self.str_() if self.r.random() < 0.7 else self.value()
        r = self.r.randrange(22)
        if r == 0:
            return self.unit(["cutText %s %s %s %s" % (s, v, self.small(), self.small())], [v], "string", "cutText")
        if r == 1:
            c = self.r.choice(["padLeft", "padRight", "center"])
            extra = " " + self.r.choice(['"*"', '"ab"', '""', '"-"', '"xyz"']) if self.r.random() < 0.4 else ""
            return self.unit(["setVar %s %s" % (v, s), "%s %s %s%s" % (c, v, self.count(big=(c != "center")), extra)], [v], "string", "setVar " + c)
        if r == 2:
            return self.unit(["repeat %s %s %s" % (v, self.count(), self.r.choice(['"ab"', '"x"', '""', '"abc"', '"-="']))],
                             [v], "string", "repeat")
        if r == 3:
            c = self.r.choice(["trim", "upperCase", "lowerCase"])
            return self.unit(["setVar %s %s" % (v, s), "%s %s" % (c, v)], [v], "string", "setVar " + c)
        if r == 4:
            return self.unit(["setVar %s %s" % (v, s), "replaceText %s %s %s" % (v, self.str_(), self.str_())], [v],
                             "string", "setVar replaceText")
        if r == 5:
            n = self.r.randint(1, 3)
            return self.unit(["setVar %s %s" % (v, s), "stripText %s %s" % (v, " ".join(self.str_() for _ in range(n)))],
                             [v], "string", "setVar stripText")
        if r == 6:
            return self.unit(["getLength %s %s" % (s, v)], [v], "string", "getLength")
        if r == 7:
            extra = " " + self.str_() if self.r.random() < 0.4 else ""
            return self.unit(["getWord %s %s %s%s" % (s, v, self.small(), extra)], [v], "string", "getWord")
        if r == 8:
            return self.unit(["getWordPos %s %s %s" % (s, v, self.str_())], [v], "string", "getWordPos")
        if r == 9:
            return self.unit(["getWordCount %s %s" % (s, v)], [v], "string", "getWordCount")
        if r == 10:
            return self.unit(["getText %s %s %s %s" % (s, v, self.str_(), self.str_())], [v], "string", "getText")
        if r == 11:
            return self.unit(["mergeText %s %s %s" % (s, self.value(), v)], [v], "string", "mergeText")
        if r == 12:
            return self.unit(["setVar %s %s" % (v, s), "concat %s %s" % (v, " ".join(self.value() for _ in range(self.r.randint(1, 3))))],
                             [v], "string", "setVar concat")
        if r == 13:
            return self.unit(["getCharCode %s %s" % (self.r.choice(SYMS + [q(x) for x in STRS[:12]] + ['"\xe9"', '"\xff"', '"\x80"']), v)],
                             [v], "string", "getCharCode")
        if r == 14:
            return self.unit(["stripANSI %s %s" % (v, s)], [v], "string", "stripANSI")
        if r == 15:
            f = self.r.choice(FORMATS)
            return self.unit(["format %s %s %s" % (self.value(), v, f)], [v], "format", "format")
        if r == 16:
            return self.unit(["setVar %s %s" % (v, s), "%s++" % v if self.r.random() < 0.5 else "%s--" % v], [v],
                             "arith", "setVar incdec")
        if r == 17:
            return self.unit(["getText %s %s %s %s" % (q("[" + self.r.choice(STRS) + "]"), v, '"["', '"]"')], [v],
                             "string", "getText")
        if r == 18:
            return self.unit(["cutText %s %s %s" % (s, v, self.small())], [v], "string", "cutText")
        if r == 19:
            return self.unit(["getWords %s %s %s" % (s, v, self.r.choice(SCALARS))], [v], "string", "getWords")
        if r == 20:
            return self.unit(["setVar %s %s" % (v, s), "lowerCase %s" % v, "upperCase %s" % v], [v], "string",
                             "setVar lowerCase upperCase")
        return self.unit(["setVar %s %s & %s" % (v, s, self.value())], [v], "string", "setVar(concat)")

    def arr_dump(self, a):
        if a == "$m":
            return ["$m", "$m[1]", "$m[1][1]", "$m[2][2]"]
        if a == "$sa":
            return ["$sa", "$sa[1]", "$sa[2]"]
        return ["$ar", "$ar[1]", "$ar[2]", "$ar[3]"]

    def st_array(self):
        r = self.r.randrange(12)
        if r == 0:
            n = self.r.choice(["3", "5", "1", "0", "\"-1\"", "\"x\"", "2.5", "100"])
            return self.unit(["setArray $sa %s" % n], ["$sa"], "array", "setArray")
        if r == 1:
            return self.unit(["setArray $m %s %s" % (self.r.choice(["2", "3", "1"]), self.r.choice(["2", "3", "0"]))],
                             ["$m"], "array", "setArray")
        if r == 2:
            return self.unit(["splitText %s $ar%s" % (self.str_(), (" " + self.str_()) if self.r.random() < 0.4 else "")],
                             self.arr_dump("$ar"), "array", "splitText")
        if r == 3:
            c = self.cell()
            return self.unit(["setVar %s %s" % (c, self.value())], [c], "array", "setVar(cell)")
        if r == 4:
            return self.unit(["cutLengths %s $ar %s" % (self.str_(), q(self.r.choice(["1,2,3", "2", "0,1", "5,5", "a,1", "-1,2", "", "1,,2"])))],
                             self.arr_dump("$ar"), "array", "cutLengths")
        if r == 5:
            return self.unit(["sort $ar $ar"] if self.r.random() < 0.3 else ["sort $ar $sa"],
                             self.arr_dump("$ar") + ["$sa", "$sa[1]"], "array", "sort")
        if r == 6:
            return self.unit(["find $ar %s $c%s" % (self.str_(), (" " + self.small()) if self.r.random() < 0.3 else "")],
                             ["$c"], "array", "find")
        if r == 7:
            return self.unit(["findAll $ar $sa %s" % self.str_()], ["$sa", "$sa[1]", "$sa[2]"], "array", "findAll")
        if r == 8:
            return self.unit(["setVar $ar[%s] %s" % (self.r.choice(["1", "2", "3", "$i", "4"]), self.str_()),
                              "setVar $ar[%s][%s] %s" % (self.r.choice(["1", "2"]), self.r.choice(["1", "2"]), self.value())],
                             ["$ar", "$ar[1]", "$ar[1][1]", "$ar[2][2]"], "array", "setVar(cell)")
        if r == 9:
            return self.unit(["setVar $i %s" % self.small(), "setVar $ar[$i] %s" % self.value()], ["$i", "$ar[$i]"],
                             "array", "setVar(cell)")
        if r == 10:
            c = self.cell()
            return self.unit(["add %s %s" % (c, self.num())], [c], "array", "add(cell)")
        return self.unit(["setVar $sa[%s] %s" % (self.r.choice(["1", "3", "0", "9", "$i"]), self.value())],
                         ["$sa"], "array", "setVar(cell)")

    def body(self, n):
        self.depth += 1
        out = [self.stmt(block_ok=self.depth < 2) for _ in range(n)]
        self.depth -= 1
        return out

    def st_control(self):
        r = self.r.randrange(9)
        if r <= 2:
            kids = self.body(self.r.randint(1, 2))
            u = self.unit(["if %s" % self.cond()], [], "control", "if", kids=kids)
            tails = []
            if self.r.random() < 0.4:
                tails.append(("elseif %s" % self.cond(), self.body(1)))
            if self.r.random() < 0.5:
                tails.append(("else", self.body(1)))
            u["branches"] = tails
            u["tail"] = ["end"]
            return u
        if r == 3:
            self.lab += 1
            lc = "$lc%d" % self.lab
            n = self.r.choice(["3", "0", "2", "1.5", "\"2\"", "-1"])
            kids = self.body(self.r.randint(1, 2))
            u = self.unit(["setVar %s 0" % lc, "while (%s < %s)" % (lc, n)], [lc], "control", "while", kids=kids)
            u["tail"] = ["add %s 1" % lc, "end"]
            return u
        if r == 4:
            self.lab += 1
            L = ":fw%d" % self.lab
            kids = self.body(self.r.randint(1, 2))
            u = self.unit(["goto %s" % L], [], "control", "goto", kids=kids)
            u["tail"] = [L]
            return u
        if r == 5:
            self.lab += 1
            L = ":br%d" % self.lab
            kids = self.body(1)
            u = self.unit(["branch %s %s" % (self.cond() if self.r.random() < 0.7 else self.value(), L)], [], "control",
                          "branch", kids=kids)
            u["tail"] = [L]
            return u
        if r <= 7:
            return self.gosub()
        # odd control flow: return without gosub, goto a missing label, labelExists, computed goto
        x = self.r.randrange(5)
        if x == 0:
            return self.unit(["return"], [], "control", "return")
        if x == 1:
            return self.unit(["goto :nowhere%d" % self.r.randint(1, 3)], [], "control", "goto")
        if x == 2:
            return self.unit(["labelExists $c %s" % self.r.choice(['":fw1"', '"fw1"', '":nolabel"', '":sub1"', '""', '":SUB1"'])],
                             ["$c"], "control", "labelExists")
        if x == 3:
            self.lab += 1
            L = "cg%d" % self.lab
            u = self.unit(["setVar $c %s" % q(":" + L), "goto $c"], [], "control", "goto", kids=self.body(1))
            u["tail"] = [":" + L]
            return u
        return self.unit(["gosub %s" % self.r.choice(['":nosub"', '""', '"sub1"'])], [], "control", "gosub")

    def gosub(self):
        own = [x for x in self.subs if x["fam"] == "control"]
        if own and self.r.random() < 0.4:
            name = self.r.choice(own)["name"]
        else:
            self.n_sub += 1
            name = ":sub%d" % self.n_sub
            self.depth += 1
            kids = [self.stmt(block_ok=False) for _ in range(self.r.randint(1, 2))]
            self.depth -= 1
            su = self.unit([name], [], "control", "sub", kids=kids)
            su["name"] = name
            su["tail"] = ["return"] if self.r.random() < 0.95 else []
            self.subs.append(su)
        return self.unit(["gosub %s" % name], [], "control", "gosub")

    def path(self):
        r = self.r.random()
        names = ["f1.txt", "f2.txt", "in1.txt", "in2.txt", "missing.txt", "F1.TXT", "sub\\f3.txt", "nodir\\x.txt",
                 "f1.txt.bak", "", "in3.txt", "sub"]
        if r < 0.9:
            return q("@W@\\" + self.r.choice(names))
        return q(self.r.choice(["@W@", "@W@\\", "@W@\\*.txt", "@W@\\..\\@W@\\f1.txt", "@W@\\.\\f2.txt"]))

    def st_file(self):
        self.fams.add("file")
        r = self.r.randrange(14)
        p = self.path()
        if r <= 2:
            c = self.r.choice(["write", "write", "writeEx"])
            vals = " ".join(self.value() for _ in range(self.r.choice([1, 1, 1, 2])))
            return self.unit(["%s %s %s" % (c, p, vals)], [], "file", c)
        if r == 3:
            return self.unit(["read %s $s %s" % (p, self.small())], ["$s"], "file", "read")
        if r == 4:
            return self.unit(["readToArray %s $ar" % p], self.arr_dump("$ar"), "file", "readToArray")
        if r == 5:
            return self.unit(["delete %s" % p], [], "file", "delete")
        if r == 6:
            return self.unit(["rename %s %s" % (p, self.path())], [], "file", "rename")
        if r == 7:
            return self.unit(["fileExists $c %s" % p], ["$c"], "file", "fileExists")
        if r == 8:
            return self.unit(["getFileList $ar %s" % q(self.r.choice(["@W@\\*.*", "@W@\\*.txt", "@W@\\in*", "@W@\\nomatch*", "@W@\\*", "@W@\\sub\\*"]))],
                             self.arr_dump("$ar"), "file", "getFileList")
        if r == 9:
            return self.unit(["getDirList $ar %s%s" % (q(self.r.choice(["@W@", "@W@\\", "@W@\\sub", "@W@\\sub\\"])),
                                                       (" " + q(self.r.choice(["*", "*.txt", "s*"]))) if self.r.random() < 0.5 else "")],
                             self.arr_dump("$ar"), "file", "getDirList")
        if r == 10:
            c = self.r.choice(["makeDir", "removeDir"])
            return self.unit(["%s %s" % (c, q("@W@\\" + self.r.choice(["sub", "d2", "sub\\d3", "nodir\\x", ""])))], [], "file", c)
        if r == 11:
            return self.unit(["dirExists $c %s" % q("@W@\\" + self.r.choice(["sub", "d2", "nodir", "", "f1.txt"]))], ["$c"],
                             "file", "dirExists")
        if r == 12:
            # a failed delete followed by a write: the pending I/O error (tests/traps t_file2)
            return self.unit(["delete %s" % q("@W@\\missing%d.txt" % self.r.randint(1, 3)), "write %s %s" % (q("@W@\\f1.txt"), self.value())],
                             [], "file", "delete write")
        return self.unit(["write %s %s" % (p, self.value()), "read %s $s %s" % (p, self.small())], ["$s"], "file", "write read")

    def st_savevar(self):
        r = self.r.randrange(4)
        v = "$kv@K@_%d" % self.r.randint(1, 2)
        if r == 0:
            return self.unit(["setVar %s %s" % (v, self.value()), "saveVar %s" % v], [v], "savevar", "setVar saveVar")
        if r == 1:
            return self.unit(["setVar %s %s" % (v, self.value()), "saveVar %s" % v, "setVar %s \"changed\"" % v, "loadVar %s" % v],
                             [v], "savevar", "setVar saveVar setVar loadVar")
        if r == 2:
            return self.unit(["loadVar %s" % v], [v], "savevar", "loadVar")
        return self.unit(["setVar $kv@K@_3[1] %s" % self.value(), "saveVar $kv@K@_3[1]", "loadVar $kv@K@_3[1]"],
                         ["$kv@K@_3[1]"], "savevar", "setVar saveVar loadVar")

    def st_global(self):
        r = self.r.randrange(5)
        g = "$g@K@_%d" % self.r.randint(1, 2)
        if r == 0:
            return self.unit(["setVar %s %s" % (g, self.value()), "saveGlobal %s" % g], [g], "global", "setVar saveGlobal")
        if r == 1:
            return self.unit(["setVar %s \"x\"" % g, "loadGlobal %s" % g], [g], "global", "setVar loadGlobal")
        if r == 2:
            return self.unit(["listGlobals $c $t"], ["$c", "$t"], "global", "listGlobals")
        if r == 3:
            return self.unit(["clearGlobals", "loadGlobal %s" % g], [g], "global", "clearGlobals loadGlobal")
        return self.unit(["setVar %s %s" % (g, self.value()), "saveGlobal %s" % g, "setVar %s \"\"" % g, "loadGlobal %s" % g],
                         [g], "global", "setVar saveGlobal setVar loadGlobal")

    def st_trigger(self):
        r = self.r.randrange(6)
        self.lab += 1
        if r <= 1:
            # a delay trigger and a pause: the script goes on at the label
            L = ":dt%d" % self.lab
            u = self.unit(["setDelayTrigger dt%d %s %s" % (self.lab, L, self.r.choice(["1", "10", "0"])), "pause"],
                          [], "trigger", "setDelayTrigger pause", kids=[])
            u["tail"] = [L]
            return u
        if r == 2:
            return self.unit(["setTextLineTrigger tt%d :th%d %s" % (self.lab % 3, self.lab, self.str_()),
                              "setTextLineTrigger tt%d :th%d %s" % (self.lab % 3, self.lab, self.str_())], [], "trigger",
                             "setTextLineTrigger")
        if r == 3:
            return self.unit(["killTrigger %s" % self.r.choice(["tt0", "tt1", "nosuch", "dt1"])], [], "trigger", "killTrigger")
        if r == 4:
            return self.unit(["setTextTrigger tx%d :th%d %s" % (self.lab, self.lab, self.str_()), "killAllTriggers"], [],
                             "trigger", "setTextTrigger killAllTriggers")
        # processIn with text no trigger of this script waits for
        return self.unit(["processIn %s %s" % (self.r.choice(["0", "1"]), self.str_())], ["CURRENTLINE"], "trigger", "processIn")

    def st_datetime(self):
        v = self.target()
        r = self.r.randrange(3)
        d = self.r.choice(["0", "1", "36526", "45000.5", "\"-1\"", "2958465", "2958466", "\"abc\"", "\"\"", "1.25", "\"-693594\""])
        if r == 0:
            return self.unit(["dateTimeToStr %s %s %s" % (v, d, q(self.r.choice(DT_FMTS)))], [v], "datetime", "dateTimeToStr")
        if r == 1:
            return self.unit(["setVar %s %s" % (v, d), "dateTimeAdd %s %s %s" % (v, self.small(), self.r.choice(['"days"', '"hours"', '"minutes"', '"seconds"', '"years"', '"x"', '"months"']))],
                             [v], "datetime", "setVar dateTimeAdd")
        return self.unit(["dateTimeDiff %s %s %s%s" % (v, d, self.r.choice(["0", "1", "36526", "\"x\""]),
                                                       (" " + self.r.choice(['"days"', '"hours"', '"minutes"', '"seconds"', '"x"'])) if self.r.random() < 0.6 else "")],
                         [v], "datetime", "dateTimeDiff")

    def st_rnd(self):
        v = self.target()
        lo, hi = self.r.choice([("3", "3"), ("\"x\"", "3"), ("0", "0"), ("\"-2\"", "\"-2\""), ("1", "\"\""), ("2.5", "2.5")])
        traced = [v] if lo == hi else []
        return self.unit(["getRnd %s %s %s" % (v, lo, hi)], traced, "rnd", "getRnd")

    def st_misc(self):
        r = self.r.randrange(6)
        if r == 0:
            return self.unit(["echo %s" % " ".join(self.value() for _ in range(self.r.randint(1, 3)))], [], "echo", "echo")
        if r == 1:
            return self.unit(["echoEx %s" % self.value()], [], "echo", "echoEx")
        if r == 2:
            return self.unit(["clientMessage %s" % self.value()], [], "echo", "clientMessage")
        if r == 3:
            v = self.target()
            return self.unit(["setVar %s %s" % (v, self.sysconst())], [v], "sysconst", "setVar(sysconst)")
        if r == 4:
            return self.unit(["getSectorParameter %s %s $c" % (self.small(), q(self.r.choice(["P", "fz", "", "x y"]))),
                              "setSectorParameter 2 \"fz@K@\" %s" % self.value(), "getSectorParameter 2 \"fz@K@\" $t"],
                             ["$c", "$t"], "sector", "getSectorParameter setSectorParameter getSectorParameter")
        v = self.target()
        return self.unit(["getSector %s $sec" % self.small(), "setVar %s $sec.warps" % v], [v], "sector", "getSector")

    def st_include(self):
        # the include line goes after the footer: an include is compiled in place, so in the main
        # flow its subroutine would run inline
        self.includes += 1
        n = self.includes
        name = "@I@_i%d" % n
        lines = ["# include %d" % n, ":isub", "setVar $iv %s" % self.expr(), "echo \"inc " + str(n) + " \" $iv \"*\"",
                 "setVar $a %s" % self.value(), "return"]
        if self.r.random() < 0.15:
            self.compile_error = True
            lines.insert(2, self.r.choice(["end", "if (1)", "badcommand 1", "setVar $x"]))
        self.files["scripts/" + name + ".ts"] = ("\r\n".join(lines) + "\r\n").encode("latin-1")
        self.fams.add("include")
        su = self.unit(["include %s" % q("scripts\\" + name)], [], "include", "include")
        su["cmd"] = "sub"
        su["name"] = ":" + name + "~isub"
        self.subs.append(su)
        return self.unit(["gosub :%s~isub" % name], ["$a"], "include", "gosub")

    def st_compile_error(self):
        self.compile_error = True
        e = self.r.choice([
            ["end"], ["else"], ["elseif (1)"], ["if (1)", "else", "else", "end"], ["while (1)", "else", "end"],
            ["if"], ["while"], ["boguscmd 1"], ["setVar"], ["setVar $a 1 2 3"], ["add 5 1"], ["setVar $a #300"],
            ["setVar $a #"], ["setVar $a #x"], ["setVar $a \"open"], ["setVar $a ()"], ["setVar $a (1"],
            ["setVar $a 1)"], ["setVar $a + 1"], ["setVar $a 1 +"], ["setVar $a 1 + + 2"], [":"], [":a b"],
            ["include \"scripts\\nosuch\""], ["include"], ["include \"a\" \"b\""], ["setVar $a[ 1"],
            ["setVar $a[1][2][3][4][5][6][7][8][9][10][11]"], ["getWord \"a\" 5 1"], ["setVar $ 1"],
            ["setVar $a -5"], ["halt 1"], ["if (1) 2"], ["end 1"],
            ["goto"], ["gosub :a :b"], ["setVar $a[] 1"], ["setVar $a [1]"], ["waitOn"], ["waitOn \"x\" \"y\""],
        ])
        return self.unit(e, [], "compile_error", (e[0].split() or ["?"])[0])

    def stmt(self, block_ok=True):
        fams = [("arith", 14, self.st_arith), ("compare", 7, self.st_compare), ("expr", 10, self.st_setvar),
                ("string", 18, self.st_string), ("array", 9, self.st_array), ("file", 8, self.st_file),
                ("savevar", 2, self.st_savevar), ("global", 2, self.st_global), ("trigger", 2, self.st_trigger),
                ("datetime", 3, self.st_datetime), ("rnd", 1, self.st_rnd), ("misc", 4, self.st_misc)]
        if block_ok:
            fams.append(("control", 9, self.st_control))
            fams.append(("include", 1, self.st_include))
        tot = sum(w for _, w, _ in fams)
        x = self.r.uniform(0, tot)
        for name, w, f in fams:
            x -= w
            if x <= 0:
                return f()
        return fams[-1][2]()

    def script(self):
        units = []
        n = self.r.randint(3, 10)
        for _ in range(n):
            units.append(self.stmt())
        if self.r.random() < 0.06:
            units.insert(self.r.randrange(len(units) + 1), self.st_compile_error())
        # input files in the work directory
        contents = [b"line one\r\nline two\r\n", b"a\nb\nc", b"", b"\r\n\r\n", b"caf\xe9\r\n\xff\x80\r\n",
                    b"no newline", b"x\ry\rz\r", b"tab\there\r\n  spaced  \r\n", b"1\r\n2\r\n3\r\n4\r\n5\r\n",
                    b"z\x1az\r\n", b"nul\x00byte\r\n"]
        for f in ("in1.txt", "in2.txt"):
            self.files["@W@/" + f] = self.r.choice(contents)
        # sub/ always exists: getDirList of a missing directory leaves the current directory where it
        # is (the program directory, whose listing depends on the harness)
        self.files["@W@/sub/in3.txt"] = self.r.choice(contents)
        if self.r.random() < 0.15:
            units.insert(0, self.unit(["clearGlobals"], [], "global", "clearGlobals"))
        return {"units": units, "subs": self.subs, "fams": sorted(self.fams), "cmds": sorted(self.cmds),
                "files": self.files, "compile_error": self.compile_error}


FOOTER_VARS = SCALARS + ["$ar", "$ar[1]", "$ar[2]", "$sa", "$sa[1]", "$m", "$m[1][1]"]


def render_unit(u, out, trace=True):
    out.extend(u["lines"])
    for k in (u.get("kids") or []):
        render_unit(k, out)
    for head, kids in u.get("branches", []):
        out.append(head)
        for k in kids:
            render_unit(k, out)
    out.extend(u.get("tail", []))
    if trace and u.get("trace") and u["cmd"] not in ("sub",):
        out.append(u["trace"])


def render(sc, header="# fuzz script"):
    """The script text (str, latin-1 characters) of a script dict."""
    out = [header]
    for u in sc["units"]:
        render_unit(u, out)
    out.append('echo "@end " %s "*"' % ' "|" '.join(FOOTER_VARS))
    out.append("halt")
    for s in sc["subs"]:
        render_unit(s, out, trace=False)
    return "\r\n".join(out) + "\r\n"


def generate(seed, index):
    g = Gen(seed, index)
    return g.script()


if __name__ == "__main__":
    import sys
    seed = sys.argv[1] if len(sys.argv) > 1 else "1"
    for i in range(int(sys.argv[2]) if len(sys.argv) > 2 else 3):
        sc = generate(seed, i)
        sys.stdout.write("=== %d %s\n" % (i, sc["fams"]))
        sys.stdout.write(render(sc).replace("\r\n", "\n"))
