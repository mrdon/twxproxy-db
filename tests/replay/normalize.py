"""Option B: the precise masks that make oracle output comparable WITHOUT pinning the clock.

Every mask is listed with the reason. Anything not listed here must be byte-identical.
Used by compare_runs.py --mask, and by the future golden comparison when the clock is not pinned.
"""
from __future__ import annotations

import re
import struct

# --- terminal stream (proxy -> terminal) ----------------------------------------------------------
# TCP.pas:1256/1316 (Connection accepted / Connection lost) and TCP.pas:1333: `DateTimeToStr(Now)`
# between two ANSI colour codes: ESC[36;1m <date time> ESC[35;1m ')'
TERM_MASKS = [
    ('connection-accepted-clock',
     re.compile(rb'(Connection accepted\. \x1b\[35;1m\(\x1b\[36;1m)[^\x1b]*(\x1b)'), rb'\1<DATETIME>\2'),
    ('connection-lost-clock',
     re.compile(rb'(Connection lost\. ?\x1b\[35;1m\(\x1b\[36;1m)[^\x1b]*(\x1b)'), rb'\1<DATETIME>\2'),
    # TCP.pas:776 banner "You are logging to file: logs\MM-DD-YYYY <db>.log": the file name is the date
    ('banner-log-file-date',
     re.compile(rb'(logs\\)\d{1,2}-\d{1,2}-\d{4}( [^\r\n\x1b]*\.log)'), rb'\1<DATE>\2'),
]


def norm_term(b: bytes) -> bytes:
    for _, rx, rep in TERM_MASKS:
        b = rx.sub(rep, b)
    return b


# --- logs\<date> <db>.log (the proxy's text log; file name carries the date too) -----------------------
LOG_MASKS = [
    ('log-connection-clock', re.compile(rb'(Connection (?:accepted|lost)\. \()[^)]*(\))'), rb'\1<DATETIME>\2'),
    ('log-reopen-clock', re.compile(rb'(Logging renabled\. \()[^)]*(\))'), rb'\1<DATETIME>\2'),
]


def norm_log(b: bytes) -> bytes:
    for _, rx, rep in LOG_MASKS:
        b = rx.sub(rep, b)
    return b


# --- .xdb ------------------------------------------------------------------------------------------
# TDateTime stamps written with Now by Database.pas SaveSector: TSector.UpDate (offset 312, 8 bytes)
# and TSector.SPort.UpDate (offset 72 in the sector). TDataHeader.LastPortCIM (712) is also a Now.
# (Offsets: docs/file-formats.md 1.2 / 1.4.) Masked only where non-zero: "was it ever stamped"
# is still compared.
XDB_HEADER_SIZE, XDB_SECTOR_SIZE = 720, 352
SECTOR_DATE_OFFSETS = (72, 312)
HEADER_DATE_OFFSETS = (712,)


def norm_xdb(b: bytes) -> bytes:
    b = bytearray(b)
    sectors = struct.unpack_from('<H', b, 14)[0]
    for off in HEADER_DATE_OFFSETS:
        if any(b[off:off + 8]):
            b[off:off + 8] = b'\xff' * 8
    for i in range(sectors + 1):
        base = XDB_HEADER_SIZE + i * XDB_SECTOR_SIZE
        for off in SECTOR_DATE_OFFSETS:
            if any(b[base + off:base + off + 8]):
                b[base + off:base + off + 8] = b'\xff' * 8
    return bytes(b)


def norm_for(stream: str):
    if stream.startswith('term.'):
        return norm_term
    if stream.endswith('.log'):
        return norm_log
    if stream.endswith('.xdb'):
        return norm_xdb
    return lambda b: b
