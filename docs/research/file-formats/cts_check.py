#!/usr/bin/env python3
"""Strict structural parser for TWX compiled scripts (.cts), versions 2..6. Read-only.

Usage: python3 -I cts_check.py FILE_OR_DIR...      # prints per-version stats and any file that fails
       python3 -I cts_check.py -v FILE.cts         # dumps header, tables, first commands

Layout verified against ScriptCmp.pas:WriteToFile/LoadFromFile and Script.pas:ProcessCmd (see docs/file-formats.md s2).
Checks: header magic/pad, code walks exactly to CodeSize, every param-ref index < number of table params,
label locations are on command boundaries, file is consumed exactly (labels are read until EOF).
"""
import os, struct, sys, collections

def walk_param(code, i, t, nparams, errs):
    """Return index after one param whose type byte t has already been consumed."""
    if t == 1:   # PARAM_VAR: int32 table index, byte index-count, then index-count typed params
        ref, = struct.unpack_from('<i', code, i); i += 4
        if not 0 <= ref < nparams: errs.append('var ref %d out of range' % ref)
        n = code[i]; i += 1
        for _ in range(n): t2 = code[i]; i = walk_param(code, i + 1, t2, nparams, errs)
    elif t == 2: # PARAM_CONST: int32 table index
        ref, = struct.unpack_from('<i', code, i); i += 4
        if not 0 <= ref < nparams: errs.append('const ref %d out of range' % ref)
    elif t == 3: # PARAM_SYSCONST: word id, byte index-count, indexes
        i += 2; n = code[i]; i += 1
        for _ in range(n): t2 = code[i]; i = walk_param(code, i + 1, t2, nparams, errs)
    elif t == 4: # PARAM_PROGVAR: no payload
        pass
    elif t == 5: # PARAM_CHAR: one byte
        i += 1
    else:
        raise ValueError('bad param type %d' % t)
    return i

def parse(path, verbose=False):
    b = open(path, 'rb').read()
    errs = []
    if len(b) < 24: raise ValueError('short file')
    if b[0] != 10 or b[1:11] != b'TWX SCRIPT': raise ValueError('bad magic')
    ver, = struct.unpack_from('<H', b, 12)
    ds, cs = struct.unpack_from('<ii', b, 16)
    pad = (b[11], b[14], b[15])
    pos = 24 + ds
    code = b[pos:pos + cs]; pos += cs
    if len(code) != cs: raise ValueError('code truncated')
    # param table
    params = []
    while True:
        t = b[pos]; pos += 1
        if t == 0: break
        ln, = struct.unpack_from('<i', b, pos); pos += 4
        v = bytes(c ^ 113 for c in b[pos:pos + ln]); pos += ln
        if t == 1: params.append(('cmdparam', v, None))
        elif t == 2:
            ln2, = struct.unpack_from('<i', b, pos); pos += 4
            nm = bytes(c ^ 113 for c in b[pos:pos + ln2]); pos += ln2
            params.append(('varparam', v, nm))
        else: raise ValueError('bad table type %d at %d' % (t, pos - 1))
    # includes
    incs = []
    while True:
        ln, = struct.unpack_from('<i', b, pos); pos += 4
        if ln == 0: break
        incs.append(b[pos:pos + ln]); pos += ln
    # labels (until EOF)
    labels = []
    while pos < len(b):
        loc, ln = struct.unpack_from('<ii', b, pos); pos += 8
        labels.append((loc, b[pos:pos + ln])); pos += ln
    if pos != len(b): raise ValueError('trailing bytes')
    # code walk
    i = 0; starts = set(); cmds = collections.Counter(); first = []
    while i < len(code):
        starts.add(i)
        sid = code[i]; line, cmd = struct.unpack_from('<HH', code, i + 1); i += 5
        cmds[cmd] += 1
        if len(first) < 8: first.append((sid, line, cmd))
        while True:
            t = code[i]; i += 1
            if t == 0: break
            i = walk_param(code, i, t, len(params), errs)
    if i != len(code): errs.append('code walk overran')
    for loc, nm in labels:
        if loc != len(code) and loc not in starts: errs.append('label %r at %d not on cmd boundary' % (nm, loc))
    if verbose:
        print('version', ver, 'pad bytes (11,14,15)', pad, 'desc', ds, 'code', cs, 'params', len(params), 'includes', incs, 'labels', len(labels))
        print('first cmds (scriptid,line,cmdid):', first)
        for k, p in enumerate(params[:12]): print(' param', k, p)
        print(' labels', labels[:8])
    return ver, ds, pad, errs, cmds

def main(argv):
    verbose = '-v' in argv; argv = [a for a in argv if a != '-v']
    files = []
    for a in argv:
        if os.path.isdir(a):
            for r, _, fs in os.walk(a): files += [os.path.join(r, f) for f in fs if f.lower().endswith('.cts')]
        else: files.append(a)
    stats = collections.Counter(); bad = 0; pads = collections.Counter(); descs = 0; maxcmd = collections.defaultdict(int)
    for f in sorted(files):
        try:
            ver, ds, pad, errs, cmds = parse(f, verbose)
        except Exception as e:
            bad += 1; print('FAIL', f, e); continue
        stats[ver] += 1; pads[pad] += 1; descs += ds > 0
        maxcmd[ver] = max(maxcmd[ver], max(cmds) if cmds else 0)
        if errs: bad += 1; print('ERR ', f, errs[:3])
    print('files', len(files), 'bad', bad, 'by version', dict(sorted(stats.items())))
    print('header pad byte tuples (b11,b14,b15):', dict(pads))
    print('files with DescSize>0:', descs, '| max cmd id by version:', dict(sorted(maxcmd.items())))
    return 1 if bad else 0
if __name__ == '__main__': sys.exit(main(sys.argv[1:]))
