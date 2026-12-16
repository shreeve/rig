#!/usr/bin/env python3
"""addmark.py: the 0.7.5 missing-marks migration rule, as a function.
fix(src, line, offered) -> new src, or None (refuse: hand fix).
  offered: the text the error offers, e.g. `tail(?v1)`, `?v0.name`, `?hw[1..]`.
Rule: B = offered with its one `?` taken out. On the error's line, B must occur exactly once
as a whole expression (not preceded by an identifier char, `.`, `?`, `!`, `<`, `+`; not followed
by an identifier char, `.`, `[`, `(` unless B itself ends there). Replace it by `offered`.
Anything else (no `?`, two `?`, zero or several matches) is refused."""
import re
def fix(src, line, offered):
    if offered.count('?') != 1: return None
    bare = offered.replace('?', '', 1)
    lines = src.split('\n')
    if not (1 <= line <= len(lines)): return None
    l = lines[line - 1]
    pat = re.compile(r'(?<![\w.?!<+])' + re.escape(bare) + r'(?![\w.\[(])')
    m = list(pat.finditer(l))
    if len(m) != 1: return None
    a, b = m[0].span()
    lines[line - 1] = l[:a] + offered + l[b:]
    return '\n'.join(lines)
