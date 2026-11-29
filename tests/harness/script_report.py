"""report.md for make verify-scripts (stdlib only)."""
from __future__ import annotations

from pathlib import Path


import re


def scrub(t: str) -> str:
    """No registration detail of a registered TWGS (its banner / game text) in a report."""
    return re.sub(r'([Rr]egistered to) [^\s\r\n.]+(\.[A-Za-z0-9-]+)*', r'\1 <REGISTERED>', t)


def write_report(root: Path, summaries: list, wall: float):
    nskip = sum(1 for s in summaries if s.get('status') == 'SKIPPED')
    L = ['# Scenario script tests: oracle (original under Wine) vs port (twxpd)', '',
         '%d cases, %d PASS, %d FAIL, %d SKIPPED (scenario missing in the TWGS image); wall time %.0f s.' % (
             len(summaries), sum(1 for s in summaries if s.get('status') == 'PASS'),
             sum(1 for s in summaries if s.get('status') not in ('PASS', 'SKIPPED')), nskip, wall), '',
         '| scenario/script | result | mode | failing checks | normalisations applied | session s (oracle/port) |', '|---|---|---|---|---|---|']
    hits: dict = {}
    for s in summaries:
        chk = s.get('checks', [])
        bad = [c['check'] for c in chk if c['status'] != 'PASS']
        norms = s.get('normalisations', {})
        for k, v in norms.items():
            h = hits.setdefault(k, [0, v.get('what', '')])
            h[0] += v['applied']
        run = s.get('run', {})
        L.append('| %s | %s | %s | %s | %s | %s / %s |' % (
            s.get('case'), s.get('status'), s.get('mode', ''), ', '.join(bad) or '-',
            ', '.join('%s x%d' % (k, v['applied']) for k, v in sorted(norms.items())) or '-',
            run.get('oracle', {}).get('session_s', '-'), run.get('port', {}).get('session_s', '-')))
    L += ['', '## Normalisations (named; every other difference is a failure)', '']
    for k, (n, what) in sorted(hits.items()):
        L.append('- **%s** (applied %d times): %s' % (k, n, what))
    L += ['', '## Failures', '']
    for s in summaries:
        if s.get('status') in ('PASS', 'SKIPPED'):
            continue
        L += ['### %s (%s)' % (s.get('case'), s.get('mode')), '', s.get('title', ''), '']
        if s.get('error'):
            L += ['```', s['error'][:3000], '```', '']
        for c in s.get('checks', []):
            if c['status'] != 'PASS':
                L += ['**%s**' % c['check'], '', '```', c.get('detail', '')[:3500], '```', '']
    (root / 'report.md').write_text(scrub('\n'.join(L) + '\n'))
