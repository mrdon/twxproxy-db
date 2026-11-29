#!/usr/bin/env python3
"""gen_corpus.py: the inputs of the Windows collation run (see README.md).

Deterministic (fixed seeds): running it again rewrites the same files in input/.

  input/corpus.txt   strings whose LCMapStringA sort keys (flags 0 and NORM_IGNORECASE) are
                     recorded, one per line, hex ("_" is the empty string)
  input/pairs.txt    "hexA hexB" pairs whose CompareStringA results are recorded
  input/lists.txt    lists (space-separated hex) that are sorted with Delphi 2007's
                     TStringList.QuickSort and CompareStringA(NORM_IGNORECASE)
  input/alpha3.txt   the alphabet of the exhaustive three-byte key dump (hex bytes)

The strings are byte strings (code page 1252, as the original sees them). They are meant to
expose Windows' word-sort rules: ignored characters, hyphen and apostrophe, punctuation and
symbol weights, digits, expansions (ss, ae, oe, ...), diacritic and case ties, prefixes.
"""
import os
import random

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "input")


def hx(s):
    return s.hex() if s else "_"


# bytes that are interesting for the special rules
SPECIAL = bytes([0x00, 0x01, 0x02, 0x09, 0x0A, 0x0D, 0x1F, 0x20, 0x21, 0x22, 0x23, 0x26, 0x27, 0x28,
                 0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x3A, 0x3C, 0x3D, 0x40, 0x5B, 0x5C, 0x5E, 0x5F,
                 0x60, 0x7B, 0x7E, 0x7F, 0x80, 0x81, 0x82, 0x84, 0x85, 0x88, 0x89, 0x8A, 0x8B,
                 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
                 0x99, 0x9A, 0x9C, 0x9D, 0x9E, 0x9F, 0xA0, 0xA1, 0xA8, 0xAA, 0xAD, 0xAF, 0xB2,
                 0xB3, 0xB4, 0xB5, 0xB7, 0xB8, 0xB9, 0xBA, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0, 0xC1,
                 0xC4, 0xC5, 0xC6, 0xC7, 0xC9, 0xD0, 0xD1, 0xD6, 0xD7, 0xD8, 0xDE, 0xDF, 0xE0,
                 0xE1, 0xE4, 0xE5, 0xE6, 0xE7, 0xE9, 0xF0, 0xF1, 0xF6, 0xF7, 0xF8, 0xFE, 0xFF])
LETTERS = b"abcdeosstzABCDEOSSTZ"
DIGITS = b"0123456789"
CORE = b"aAeEsSoO-'"   # the bytes most of the generated near-misses are made of

# every word of the old characterisation probe (p_collate in gen_probes.py), as bytes
P_COLLATE_WORDS = [w.encode("latin-1") for w in [
    "co-op", "coop", "co op", "Co-op", "coOp", "a'b", "ab", "a-b", "-ab", "_ab", "ab_", "Ab", "aB",
    "AB", "1", "10", "2", "-1", "+1", "e", "E", "\xe9", "\xc9", "f", "\xdf", "ss", "SS",
    "\xe6", "ae", "\xc6", "\xf0", "d", "\xfe", "th", "\xd8", "O", "o", "\xf8", "\xff", "y",
    "\x9f", "\xb5", "m", "\xaa", "a", "\xba", "\xb9", "\xb2", "\xbd", "\xa3", "\x80",
    "\x9c", "oe", "\x8a", "S", "\x9e", "z", "a b", "ab ", " ab", "a.b", "a,b", "a_b", "a~b",
    "b-a", "ba", "_x", "Z", "zz", "a1", "a10", "a2", "A1", "x\x01y", "xy", "x\xady", "~", "!a",
    "a!", "#1", "$1", "%", "&", "(", ")", "[", "]", "{", "}", "@", "^", "`", "|", "\\", "/", ":",
    ";", "<", "=", ">", "?", "-", "'", "''", "--", "-'-", "'a", "a'", "a''b", "a--b"]]
P_COLLATE_PAIRS = [tuple(x.encode("latin-1") for x in p) for p in [
    ("ab", "a\x01b"), ("ab", "a\xadb"), ("ab", "a-b"), ("coop", "co-op"), ("a", "A"),
    ("\xe9", "\xc9"), ("ss", "\xdf"), ("ae", "\xe6"), ("", " "), ("a\x00", "a"),
    ("a", "a\x00"), ("ab", "a\x00b"), ("x\x7fy", "xy"), ("A\x02", "A"), ("1", "\xb9"),
    ("2", "\xb2"), ("a", "\xaa"), ("o", "\xba"), ("e", "\xe9")]]

HAND = [s.encode("latin-1") for s in [
    "", " ", "  ", "a", "a ", "a  ", " a", "ab", "abc", "abcd", "abcde", "a-", "-a", "a-b-c", "ab-c",
    "a-bc", "-abc", "abc-", "--abc", "a--bc", "a'", "'a", "a'b'c", "ab'c", "a'bc", "a-'b", "a'-b",
    "a\xadb", "a\xad\xadb", "\xadab", "ab\xad", "a\x00b", "\x00ab", "ab\x00", "a\x00\x00b", "a\x01b",
    "a\x7fb", "a\x81b", "a\x8db", "a\x8fb", "a\x90b", "a\x9db", "a\xa0b", "a b", "a\tb", "a\nb", "a\rb",
    "a\x96b", "a\x97b", "a\x92b", "a\x91b", "a\x93b", "a\x94b", "a\x85b", "a...b", "a\x95b",
    "strasse", "stra\xdfe", "STRASSE", "Stra\xdfe", "strase", "strasze", "\xdf", "s\xdf", "\xdfs",
    "ss", "sss", "\xdf\xdf", "ssss", "Ss", "sS", "SS", "\xe6", "ae", "AE", "Ae", "aE", "\xc6",
    "\xe6r", "aer", "afr", "adr", "\x9c", "oe", "\x8c", "OE", "\xfe", "th", "TH", "\xde", "\xf0",
    "d", "dh", "\xd0", "\xbd", "1/2", "\xbc", "1/4", "\xbe", "3/4", "\xb9", "1", "\xb2", "2", "\xb3",
    "3", "\xaa", "a", "\xba", "o", "\x83", "f", "\x99", "tm", "TM", "\x89", "%", "%o", "\x8a", "S",
    "\x9a", "s", "\x8e", "Z", "\x9e", "z", "\x9f", "Y", "\xff", "y", "\xdd", "\xfd", "\xb5", "m", "M",
    "resume", "r\xe9sum\xe9", "r\xe9sume", "resum\xe9", "R\xe9sum\xe9", "RESUME", "R\xc9SUM\xc9",
    "cote", "cot\xe9", "c\xf4te", "c\xf4t\xe9", "Cote", "COTE", "c\xf4tE", "co-te", "co'te",
    "naive", "na\xefve", "NAIVE", "NA\xcfVE", "\xe0", "\xe1", "\xe2", "\xe3", "\xe4", "\xe5",
    "\xc0", "\xc1", "\xc2", "\xc3", "\xc4", "\xc5", "a\xe0", "\xe0a", "aa", "\xe0\xe0", "A\xe0",
    "\xc0a", "1", "01", "001", "10", "100", "1a", "a1", "a01", "a10", "a2", "a9", "a11", "1.0",
    "1,0", "1-0", "-1", "+1", "1e5", "\xbd1", "1\xbd", "co-op", "coop", "co op", "coop-",
    "-coop", "c-oop", "coo-p", "c-o-o-p", "co--op", "co'op", "co-'op", "Co-op", "CO-OP", "coOp",
    "it's", "its", "it-s", "its'", "'its", "IT'S", "Its", "zebra", "Zebra", "ZEBRA", "zebras",
    "~", "~a", "a~", "!", "!a", "a!", "_", "_a", "a_", "__", "@", "@a", "#", "#a", "$", "$a",
    "\x80", "\x80a", "\xa3", "\xa5", "\xa2", "\xa4", "\xa7", "\xb6", "\xa9", "\xae", "\xb0",
    "\xb1", "\xd7", "\xf7", "\xac", "\xa6", "\xab", "\xbb", "\x8b", "\x9b", "\xbf", "\xa1",
    "\xa8", "\xaf", "\xb4", "\xb8", "\x88", "\x98", "\xb7", "\x86", "\x87", "\x82", "\x84",
    "x\x88y", "x\x98y", "x\xa8y", "x\xb4y", "x\xb8y", "x\xafy", "x\xb7y", "x\x86y",
    "\xe7", "c", "\xc7", "C", "\xf1", "n", "\xd1", "N", "\xf8", "\xd8", "o", "O", "\xf6",
    "\xd6", "\xf5", "\xd5",
]]


def mutate(rng, s):
    """a near-miss of s: one insertion, deletion, replacement or case/accent change"""
    k = rng.randrange(6)
    pos = rng.randint(0, len(s))
    if k == 0:   # insert a special byte
        return s[:pos] + bytes([rng.choice(SPECIAL)]) + s[pos:]
    if k == 1 and s:   # delete
        p = rng.randrange(len(s))
        return s[:p] + s[p + 1:]
    if k == 2 and s:   # flip ASCII case / latin-1 case
        p = rng.randrange(len(s))
        c = s[p]
        if 0x41 <= c <= 0x5A or 0xC0 <= c <= 0xDE:
            c += 0x20
        elif 0x61 <= c <= 0x7A or 0xE0 <= c <= 0xFE:
            c -= 0x20
        return s[:p] + bytes([c]) + s[p + 1:]
    if k == 3 and s:   # replace with a special byte
        p = rng.randrange(len(s))
        return s[:p] + bytes([rng.choice(SPECIAL)]) + s[p + 1:]
    if k == 4:   # append
        return s + bytes([rng.choice(SPECIAL + LETTERS)])
    # swap two adjacent bytes
    if len(s) >= 2:
        p = rng.randrange(len(s) - 1)
        return s[:p] + s[p + 1:p + 2] + s[p:p + 1] + s[p + 2:]
    return s + b"a"


def rand_word(rng, maxlen=7):
    n = rng.randint(1, maxlen)
    r = rng.random()
    if r < 0.35:
        pool = CORE + SPECIAL[:20]
    elif r < 0.6:
        pool = LETTERS + SPECIAL
    elif r < 0.8:
        pool = bytes(range(256))
    else:
        pool = LETTERS + DIGITS + b"-' "
    return bytes(rng.choice(pool) for _ in range(n))


def main():
    os.makedirs(OUT, exist_ok=True)
    rng = random.Random(1252)
    corpus = []
    seen = set()

    def add(s):
        if s not in seen:
            seen.add(s)
            corpus.append(s)

    for s in HAND + P_COLLATE_WORDS:
        add(s)
    for a, b in P_COLLATE_PAIRS:
        add(a)
        add(b)
    while len(corpus) < 2500:
        add(rand_word(rng))
    base = list(corpus)
    while len(corpus) < 4000:
        add(mutate(rng, rng.choice(base)))

    pairs = []
    for a, b in P_COLLATE_PAIRS:
        pairs.append((a, b))
    hand = HAND + P_COLLATE_WORDS
    # every pair of the hand-picked strings that are short (most informative ties)
    short = [s for s in dict.fromkeys(hand) if len(s) <= 3]
    for i in range(len(short)):
        for j in range(i + 1, len(short)):
            if rng.random() < 0.12:
                pairs.append((short[i], short[j]))
    while len(pairs) < 6000:
        a = rng.choice(corpus)
        r = rng.random()
        if r < 0.55:
            b = mutate(rng, a)
            if rng.random() < 0.4:
                b = mutate(rng, b)
        elif r < 0.75:
            b = rng.choice(corpus)
        else:
            b = a[:rng.randint(0, len(a))]   # prefixes
        if rng.random() < 0.5:
            a, b = b, a
        pairs.append((a, b))
    for a, b in pairs:
        add(a)
        add(b)

    lists = []
    # the old characterisation lists: every single byte except "0" (sortArray stops at "0")
    lists.append([bytes([c]) for c in range(1, 256) if c != 0x30])
    lists.append([w for w in P_COLLATE_WORDS if w != b"0"])
    for k in range(200):
        n = rng.randint(3, 40)
        pool_base = [rng.choice(corpus) for _ in range(max(2, n // 3))]
        lst = []
        for _ in range(n):
            s = rng.choice(pool_base)
            for _ in range(rng.randint(0, 2)):
                s = mutate(rng, s)
            if s and s != b"0" and b"\x00" not in s:
                lst.append(s)
        if len(lst) >= 2:
            lists.append(lst)
    # strings that compare equal case-insensitively, in many orders (QuickSort's handling of ties)
    eqs = [b"Ab", b"aB", b"AB", b"ab", b"a-b", b"A-b", b"a'b", b"ab\xad", b"a\x01b", b"aB\x00"]
    for k in range(20):
        lst = [rng.choice(eqs) for _ in range(rng.randint(5, 25))]
        lists.append(lst)
    for lst in lists:
        for s in lst:
            add(s)

    alpha3 = bytes([0x61, 0x41, 0x62, 0x65, 0xE9, 0xC9, 0x73, 0x53, 0xDF, 0x2D, 0x27, 0x20, 0x00,
                    0x01, 0xAD, 0x31, 0xB9, 0x21, 0x2E, 0x7E, 0xE6, 0x96, 0x97, 0x92, 0xA0, 0x7F,
                    0x81])

    with open(os.path.join(OUT, "corpus.txt"), "w", newline="\n") as fh:
        for s in corpus:
            fh.write(hx(s) + "\n")
    with open(os.path.join(OUT, "pairs.txt"), "w", newline="\n") as fh:
        for a, b in pairs:
            fh.write(hx(a) + " " + hx(b) + "\n")
    with open(os.path.join(OUT, "lists.txt"), "w", newline="\n") as fh:
        for lst in lists:
            fh.write(" ".join(hx(s) for s in lst) + "\n")
    with open(os.path.join(OUT, "alpha3.txt"), "w", newline="\n") as fh:
        fh.write(alpha3.hex() + "\n")
    print("corpus %d, pairs %d, lists %d (%d strings), alpha3 %d" % (
        len(corpus), len(pairs), len(lists), sum(len(x) for x in lists), len(alpha3)))


if __name__ == "__main__":
    main()
