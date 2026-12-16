#!/usr/bin/env python3
"""proj.py OUT.jsonl [BPLUS_SAMPLE]: the safety review's corpus for the 0.7.3 projection experiment (../PROJECTION-spec.md).

One JSON object a line:
  id, fam, src,
  want_now   the verdict under today's rule (v0.7.2, B+): OK, MARK, OWN, ANY, REF (as in the B+ corpus)
  want_proj  the verdict under the spec's rule
  twin       the id of the row that writes the `?` (every `?` the bare row leaves out), where one exists
  equiv      true when the spec makes the row and its twin one program: same verdict, same loans, same Zig
  line       the line an error should be on (MARK rows), fix (text the message should offer), nofix (text it must not offer)
  q          the ../PROJECTION-questions.md item a verdict depends on, if any
  why        one line
Verdicts: OK accepted; MARK rejected by the spelling rule (a `?` is missing); OWN rejected by the loan check; ANY rejected,
by any check (a made value, or an owner type expected); REF today's verdict stands, whatever it is.

Families:
  path.*   a start (an existing read view, an owner, a write view, a made value) + a path of steps + a keep + what happens next
  hdr.*    a header over a path that starts at a read view, and a keep of its name or a part of it
  gen.*    generic bodies at Int, String, List[String], a plain object, and an object holding a String
  flip.*   the `?@` -> `!@` (and `?R` -> `!R`) change: one report per keep
  bp.*     the B+ corpus (bplus/gen.py, patched by bplus/patch.py), the rows the rule changes and a sample of the rest
  bptrap.* the B+ traps (bplus/traps.py), relabelled

Running it (every shard through Ripsaw; METE_INDEX and METE_COUNT are the names kept from mete):
  python3 proj.py corpus.jsonl && python3 traps.py traps.jsonl && cat corpus.jsonl traps.jsonl > all.jsonl
  ripsaw run -l rig:proj -n 8 -t 40m -- sh -c 'METE_INDEX=$RIPSAW_INDEX METE_COUNT=$RIPSAW_COUNT python3 chk.py all.jsonl out/now BIN'
  cat out/now.0* > out/now.res
  python3 sanity.py all.jsonl out/now.res final.jsonl       # v0.7.2: want_now, and each pair's `?` twin; marks `drop`
  The builder: the same chk.py run with a rule-on BIN, then judge.py final.jsonl RES --proj (skip rows with `drop`),
  run.py (sanitizer + --release; accepted rows must print what their twin printed), zig.py (same Zig for each pair).
"""
import json, os, re, subprocess, sys, collections, random
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[1]; BPS = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
ROWS = []
def row(**r):
    r.setdefault('twin', None); r.setdefault('equiv', False); r.setdefault('line', None); r.setdefault('fix', None); r.setdefault('nofix', None); r.setdefault('q', None)
    ROWS.append(r)

PRE = '''obj In
  name: String
  n: Int

  fun nam(?@) -> ?String
    ?@name

obj Pt
  x: Int
  y: Int

obj H
  hv: ?String

enum Tok
  name(s: String)
  who(p: In)
  num(n: Int)
  eof

obj R
  name: String
  n: Int
  pt: Pt
  xs: List[String]
  ins: List[In]
  inn: In
  o: String?
  oi: In?
  hv: ?String
  h: H
  bx: ^In
  sh: *In
  tk: Tok
  ns: List[Int]
  xss: List[List[String]]
  m: Map[Int, String]
METHOD
enum ER
  has(r: R)
  no

obj W
  r: ?R

obj WO
  r: R

fun mk() -> String
  String("alpha beta", " gamma delta")

fun mki() -> In
  In(name: String("inner one"), n: 3)

fun mkxs() -> List[String]
  x = List[String]()
  !x.push(mk())
  !x.push(String("second item"))
  <x

fun mkr(t: ?String) -> R
  ins = List[In]()
  !ins.push(mki())
  ns = List[Int]()
  !ns.push(11)
  xss = List[List[String]]()
  !xss.push(mkxs())
  m = Map[Int, String]()
  !m.put(1, String("mapped"))
  R(name: mk(), n: 5, pt: Pt(x: 1, y: 2), xs: mkxs(), ins: <ins, inn: mki(), o: String("opt text"), oi: mki(), hv: t, h: H(hv: t), bx: ^mki(), sh: *mki(), tk: Tok.who(p: mki()), ns: <ns, xss: <xss, m: <m)

fun mkrs(t: ?String) -> List[R]
  x = List[R]()
  !x.push(mkr(t))
  !x.push(mkr(t))
  <x

fun first(rs: ?List[R]) -> ?R
  ?rs[0]

fun pass(r: ?R) -> ?R
  r

fun tail(s: ?String) -> ?String
  ?s[1..]

fun nm(i: ?In) -> ?String
  ?i.name

fun idv[T](x: T) -> T
  x

fun yes() -> Bool
  mk().len > 2

fun work(v: ?String) -> Int
  v.len

fun worki(v: ?In) -> Int
  v.n

fun workn(v: Int) -> Int
  v

sub stash(l: !List[?String], v: ?String) keeps v
  !l.push(v)

sub eat(s: String)
  print(s.len)

sub clr(t: !String)
  t = String("gone gone gone gone gone gone gone")

'''
# Paths: id -> (bare, `?` form, kind, type of the result). S stands for the start. kind: own (an owned place: a view under the rule),
# plain (copied), vw (a read view field: copied, as today), hcopy (an object holding a view: copied), sv (the start itself)
PATH = {
 'name': ('S.name', '?S.name', 'own', '?String'), 'nsl': ('S.name[1..]', '?S.name[1..]', 'own', '?String'), 'inn': ('S.inn', '?S.inn', 'own', '?In'),
 'inam': ('S.inn.name', '?S.inn.name', 'own', '?String'), 'xs': ('S.xs', '?S.xs', 'own', '?List[String]'), 'xi': ('S.xs[0]', '?S.xs[0]', 'own', '?String'),
 'xisl': ('S.xs[0][1..]', '?S.xs[0][1..]', 'own', '?String'), 'xsl': ('S.xs[0..]', '?S.xs[0..]', 'own', '[]String'), 'xsl2': ('S.xs[1..2]', '?S.xs[1..2]', 'own', '[]String'),
 'ii': ('S.ins[0]', '?S.ins[0]', 'own', '?In'), 'iin': ('S.ins[0].name', '?S.ins[0].name', 'own', '?String'), 'isl': ('S.ins[0..]', '?S.ins[0..]', 'own', '[]In'),
 'xss': ('S.xss[0][1]', '?S.xss[0][1]', 'own', '?String'), 'bxn': ('S.bx.name', '?S.bx.name', 'own', '?String'), 'shn': ('S.sh.name', '?S.sh.name', 'own', '?String'),
 'bx': ('S.bx', '?S.bx', 'own', '?In'), 'sh': ('S.sh', '?S.sh', 'own', '?In'), 'o': ('S.o', '?S.o', 'own', '(?String)?'), 'oi': ('S.oi', '?S.oi', 'own', '(?In)?'),
 'trim': ('S.name.trim()', '?S.name.trim()', 'own', '?String'), 'nmc': ('nm(S.inn)', 'nm(?S.inn)', 'own', '?String'), 'tlc': ('tail(S.name)', 'tail(?S.name)', 'own', '?String'),
 'mth': ('S.inn.nam()', '?S.inn.nam()', 'own', '?String'), 'mget': ('S.m.get(1) ?? "none"', '?S.m.get(1) ?? "none"', 'own', '?String'),
 'oq': ('S.o ?? "none"', '?S.o ?? "none"', 'own', '?String'), 'oiq': ('S.oi?.name', '?S.oi?.name', 'own', '(?String)?'),
 'n': ('S.n', None, 'plain', 'Int'), 'pt': ('S.pt', None, 'plain', 'Pt'), 'ptx': ('S.pt.x', None, 'plain', 'Int'), 'ini': ('S.inn.n', None, 'plain', 'Int'),
 'nsi': ('S.ns[0]', None, 'plain', 'Int'), 'iinn': ('S.ins[0].n', None, 'plain', 'Int'), 'len': ('S.name.len', None, 'plain', 'Int'), 'shnn': ('S.sh.n', None, 'plain', 'Int'),
 'qn': ('?S.n', None, 'qplain', '?Int'), 'qpt': ('?S.pt', None, 'qplain', '?Pt'),
 'hv': ('S.hv', '?S.hv', 'vw', '?String'), 'hvs': ('S.hv[1..]', '?S.hv[1..]', 'vw', '?String'), 'hhv': ('S.h.hv', '?S.h.hv', 'vw', '?String'), 'h': ('S.h', None, 'hcopy', 'H'),
 'self': ('S', '?S', 'sv', '?R'),
}
Q_OPT = {'oq', 'oiq'}  # no legal `?` form today: ../PROJECTION-questions.md Q4
# Starts: id -> dict. cls: view (an existing read view: the rule applies), write, owner, temp, ocall (Q1)
#  fn: the keep is in a function `f` taking `sig`, called by `call` from main; else it is in main. head: lines that open a block, the keep inside.
#  pre: lines before; S: the start's text; own: the owner's place, for `chg`; rep: what re-points the start, for `rep`
ST = {
 'par':   dict(cls='view', fn=1, sig='r: ?R', S='r', call='f(?rr)', mk='rr', own='rr'),
 'self':  dict(cls='view', fn=2, sig='?@', S='@', call='?rr.f()', mk='rr', own='rr'),
 'pas':   dict(cls='view', fn=1, sig='r: ?R', S='pass(r)', call='f(?rr)', mk='rr', own='rr'),
 'forv':  dict(cls='view', fn=1, sig='rs: ?List[R]', head='for r in rs', S='r', call='f(?rs)', mk='rs', own='rs'),
 'ifas':  dict(cls='view', fn=1, sig='o: ?(R?)', head='if o as r', S='r', call='f(?o)', mk='o', own='o'),
 'pay':   dict(cls='view', fn=1, sig='e: ?ER', head='match e\n  .has(r) =>', tailh='  .no => print("o")', S='r', call='f(?e)', mk='e', own='e'),
 'res':   dict(cls='view', fn=1, sig='rs: ?List[R]', S='first(rs)', call='f(?rs)', mk='rs', own='rs'),
 'idx':   dict(cls='view', fn=1, sig='rs: ?List[R]', S='rs[0]', call='f(?rs)', mk='rs', own='rs'),
 'loc':   dict(cls='view', pre='r = ?rr', S='r', mk='rr r2', own='rr', rep='r = ?r2'),
 'forq':  dict(cls='view', head='for r in ?rs', S='r', mk='rs', own='rs'),
 'vfld':  dict(cls='view', pre='w = W(r: ?rr)', S='w.r', mk='rr r2', own='rr', rep='w = W(r: ?r2)', q='Q2'),
 'velt':  dict(cls='view', pre='vs = List[?R]()\n!vs.push(?rr)', S='vs[0]', mk='rr', own='rr', rep='!vs.clear()', q='Q2'),
 'wpar':  dict(cls='write', fn=1, sig='r: !R', S='r', call='f(!rr)', mk='rr', own='rr'),
 'wself': dict(cls='write', fn=2, sig='!@', S='@', call='!rr.f()', mk='rr', own='rr'),
 'wpay':  dict(cls='write', fn=1, sig='e: !ER', head='match !e\n  .has(r) =>', tailh='  .no => print("o")', S='r', call='f(!e)', mk='e', own='e'),
 'held':  dict(cls='write', pre='hw = !rr', S='hw', mk='rr', own='rr'),
 'wfor':  dict(cls='write', head='for r in !rs', S='r', mk='rs', own='rs'),
 'own':   dict(cls='owner', S='rr', mk='rr', own='rr'),
 'ofld':  dict(cls='owner', pre='w = WO(r: mkr(?t))', S='w.r', mk='', own='w'),
 'obind': dict(cls='owner', head='for r in rs', S='r', mk='rs', own='rs'),
 'oif':   dict(cls='owner', head='if o as r', S='r', mk='o', own='o'),
 'hnd':   dict(cls='owner', pre='s = *mkr(?t)', S='s', mk='', own='s', q='Q3'),
 'box':   dict(cls='owner', pre='b = ^mkr(?t)', S='b', mk='', own='b'),
 'ocall': dict(cls='ocall', S='first(rs)', mk='rs', own='rs', q='Q1'),
 'opass': dict(cls='ocall', S='pass(rr)', mk='rr', own='rr', q='Q1'),
 'made':  dict(cls='temp', S='mkr(?t)', mk=''),
 'mres':  dict(cls='temp', S='first(mkrs(?t))', mk=''),
 'mpas':  dict(cls='temp', S='pass(mkr(?t))', mk=''),
}
MK = {'rr': 'rr = mkr(?t)', 'r2': 'r2 = mkr(?t)', 'rs': 'rs = mkrs(?t)', 'o': 'o: R? = mkr(?t)', 'e': 'e = ER.has(r: mkr(?t))'}
CHG = {'rr': 'rr = mkr(?t)', 'rs': 'rs = mkrs(?t)', 'o': 'o = mkr(?t)', 'e': 'e = ER.no'}
USE = {'?String': 'print(K)', '?In': 'print(K.name, K.n)', '?List[String]': 'print(K.len, K[0])', '[]String': 'print(K.len, K[0])', '[]In': 'print(K.len, K[0].name)',
       '(?String)?': 'if K as z\n  print(z)', '(?In)?': 'if K as z\n  print(z.name)', 'Int': 'print(K)', 'Pt': 'print(K.x, K.y)', '?Int': 'print(K)', '?Pt': 'print(K.x)', 'H': 'print(K.hv)',
       '?R': 'print(K.n, K.name)'}
NUM = {'?String': 'K.len', '?In': 'K.n', 'Int': 'K', '?List[String]': 'K.len', '[]String': 'K.len', '[]In': 'K.len', 'Pt': 'K.x', '?R': 'K.n'}
DEF = {'?String': '"none"', 'Int': '0'}
def use(T, k): return USE[T].replace('K', k)
def ind(s, n=1): return ''.join('  ' * n + l + '\n' for l in s.split('\n') if l)
def subst(e, S):
    if S == '@': return re.sub(r'\bS\.', '@', e).replace('S', '@') if e != 'S' else '@'
    return re.sub(r'\bS\b', S, e)
# Keeps: id -> (applies to types, returns (decl, keep line, use after)). E is the kept expression.
def keep(kid, E, T, inblock):
    k = 'k'
    if kid == 'new': return '', f'k = {E}', use(T, 'k')
    if kid == 'asg' and T in DEF: return f'k: {T} = {DEF[T]}', f'k = {E}', use(T, 'k')
    if kid == 'opt' and T in ('?String', '?In', 'Int'): return f'k: ({T})? = none' if T != 'Int' else 'k: Int? = none', f'k = {E}', use('(' + T + ')?' if T != 'Int' else '(?String)?', 'k').replace('print(k ?? "z")', 'print(k ?? 0)' if T == 'Int' else 'print(k ?? "z")') if T != '?In' else 'if k as z\n  print(z.name)'
    if kid == 'fld' and T == '?String': return 'hh = H(hv: "none")', f'hh.hv = {E}', 'print(hh.hv)'
    if kid == 'ctr' and T == '?String': return 'hh = H(hv: "none")', f'hh = H(hv: {E})', 'print(hh.hv)'
    if kid == 'psh' and T in ('?String', '?In', 'Int'): return f'l = List[{T}]()', f'!l.push({E})', 'for z in l\n' + ind(use(T, 'z'))
    if kid == 'stf' and T == '?String': return 'l = List[?String]()', f'stash(!l, {E})', 'for z in l\n  print(z)'
    if kid == 'arr' and T in NUM: return '', f'aa = [{E}, {E}]', 'for z in aa\n' + ind(use(T, 'z'))
    if kid == 'gen' and T in USE: return '', f'k = idv({E})', use(T, 'k')
    if kid == 'tsk' and T in ('?String', '?In', 'Int'): return '', f'j = {dict(zip(("?String", "?In", "Int"), ("work", "worki", "workn")))[T]}({E})&', 'print(>j)'
    if kid == 'clo' and T in NUM: return '', f'k = {E}\nc = |?k| {NUM[T].replace("K", "k")}', 'print(c())'
    if kid == 'call' and T in ('?String', '?In'): return '', f'k = {"tail" if T == "?String" else "nm"}({E})', 'print(k)'
    if kid == 'val' and T in DEF: return '', f'k = {E} if yes() else {DEF[T]}', use(T, 'k')
    if kid == 'mval' and T == '?String': return '', f'k = match yes()\n  true => {E}\n  false => "z"', 'print(k)'
    if kid == 'use' and T in ('?String', 'Int'): return '', f'print({E})', ''
    # owner types expected: errors under both rules, offering `+E`, not `?`
    if kid == 'oasg' and T == '?String': return '', f's: String = {E}', 'print(s)'
    if kid == 'ofld' and T == '?String': return '', f'i = In(name: {E}, n: 1)', 'print(i.n)'
    if kid == 'opsh' and T == '?String': return 'l = List[String]()', f'!l.push({E})', 'print(l.len)'
    if kid == 'oeat' and T == '?String': return '', f'eat({E})', ''
    if kid == 'cln' and T == '?String': return '', f'cs: String = +({E})', 'print(cs)'  # E is the `?` form for the twin
    return None
KEEPS = ['new', 'asg', 'opt', 'fld', 'ctr', 'psh', 'stf', 'arr', 'gen', 'tsk', 'clo', 'call', 'val', 'mval', 'use', 'ret', 'last', 'oasg', 'oret', 'ofld', 'opsh', 'oeat', 'cln']
OWNERX = {'oasg', 'oret', 'ofld', 'opsh', 'oeat'}
NEXT = ['none', 'chg', 'late', 'rep', 'tch']

def program(sid, pid, kid, nxt, bare, hdr=None):
    """One program and its verdicts. hdr: a header step over the path (hdr.* families). Returns dict or None."""
    st = ST[sid]; S = st['S']; b, q, kind, T = PATH[pid]
    if hdr:
        htext, hkeep, hT, hkind = hdr
    if not bare and (q is None and not hdr): return None
    if kid == 'cln' and not bare: q = '+' + q if False else q
    e = subst(b if bare else q, S)
    fn = st.get('fn', 0); cls = st['cls']
    if pid == 'self' and cls not in ('view', 'write') and not hdr: return None
    if pid == 'self' and sid in ('wpar', 'wself', 'held', 'wfor', 'wpay') : return None  # a bare write view does not copy: today's rules
    if kind in ('qplain',) and not bare: return None
    if cls == 'temp' and nxt != 'none': return None
    if kid in ('ret', 'last', 'oret') and not fn: return None
    if fn and nxt not in ('none', 'chg', 'late', 'tch'): return None
    if fn and nxt != 'none' and kid not in ('ret', 'last'): return None
    if nxt == 'rep' and 'rep' not in st: return None
    if nxt != 'none' and (kid in OWNERX or kid in ('use', 'cln')): return None
    if kid in OWNERX and kind != 'own': return None
    if nxt == 'tch' and sid in ('ofld', 'hnd', 'box'): return None
    if cls in ('write', 'owner', 'ocall') and nxt != 'none': return None
    if pid in Q_OPT and kid not in ('new', 'ret', 'use', 'asg'): return None
    # The kept expression and its type
    inner_pre = ''
    if hdr:
        # the header reads the path; its name, or a part of it, is kept
        hopen = subst(htext.replace('P', b if bare else q).replace('Qv', 'v' if bare else '?v'), S)
        E = hkeep; KT = hT; kkind = hkind
    else:
        E = e; KT = T; kkind = kind
    if kid in ('ret', 'last', 'oret'):
        rt = 'String' if kid == 'oret' else KT
        if rt not in DEF and rt not in ('?In', '?List[String]', '[]String', '[]In', '(?String)?', '(?In)?', 'Pt', '?Int', '?Pt', 'H', '?R', 'String'): return None
        if (hdr or st.get('head')) and rt not in DEF and rt != 'String': return None
        decl, kl, after = '', (f'return {E}' if kid != 'last' else E), ''
        if kid == 'last' and (hdr or st.get('head')): return None
    else:
        r = keep(kid, E, KT, False)
        if r is None: return None
        decl, kl, after = r
    # Assemble the block: header of the start, header of the path, the keep
    body = kl + '\n'
    inblock_use = kid in ('new', 'gen', 'tsk', 'clo', 'call', 'val', 'mval', 'oasg', 'ofld', 'cln', 'arr', 'use', 'oeat')
    if inblock_use: body += after + '\n'
    if hdr: body = hdr_wrap(hopen, body)
    if st.get('head'):
        body = st['head'] + '\n' + ind(body, 2 if '=>' in st['head'] else 1) + (st.get('tailh', '') + '\n' if st.get('tailh') else '')
    tail_use = '' if inblock_use else after + '\n'
    # Where it lives
    twinned = q is not None or hdr
    if fn:
        rt = 'Int'
        if kid in ('ret', 'last', 'oret'): rt = 'String' if kid == 'oret' else KT
        fbody = decl + '\n' + body + tail_use
        if kid in ('ret', 'oret') and (hdr or st.get('head')): fbody += (DEF.get(rt, '"none"') if rt != 'String' else 'String("none")') + '\n'
        elif kid not in ('ret', 'last', 'oret'): fbody += '1\n'
        sig = st['sig']
        fdef = f'fun f({sig}) -> {rt}\n' + ind(fbody)
        mks = ''.join(MK[m] + '\n' for m in st['mk'].split())
        if kid in ('ret', 'last', 'oret'):
            callk = st['call'] if rt in DEF or rt in ('String', 'Pt', 'H') or not st['call'].startswith(('?', '!')) else st['call']
            if fn == 2 and rt in ('Int', 'String', 'Pt'): callk = st['call'].lstrip('?!') if st['cls'] == 'view' else st['call']
            ch = CHG[st['own']]
            m = mks + f'k = {callk}\n'
            if nxt == 'chg': m += ch + '\n' + use(rt if rt != 'String' else '?String', 'k') + '\n'
            elif nxt == 'late': m += use(rt if rt != 'String' else '?String', 'k') + '\n' + ch + '\n'
            elif nxt == 'tch': m += 'clr(!t)\n' + use(rt if rt != 'String' else '?String', 'k') + '\n'
            else: m += use(rt if rt != 'String' else '?String', 'k') + '\n'
        else:
            m = mks + f'print({st["call"].lstrip("?!") if fn == 2 and st["cls"] == "view" else st["call"]})\n'
        main = 'sub main()\n' + ind('t = mk()\n' + m)
        if fn == 2: src = PRE.replace('METHOD', '\n' + ind(fdef)) + main
        else: src = PRE.replace('METHOD', '') + fdef + '\n' + main
    else:
        mks = ''.join(MK[m] + '\n' for m in st['mk'].split())
        pre = st.get('pre', '')
        ch = CHG.get(st.get('own'), '')
        tu = tail_use
        if nxt == 'chg':
            if inblock_use: body = body.rstrip('\n') + '\n'; body = insert_before_use(body, after, ch)
            else: tu = ch + '\n' + tail_use
        elif nxt == 'late':
            if inblock_use: body = body + ''; tu = ch + '\n'
            else: tu = tail_use + ch + '\n'
        elif nxt == 'rep':
            if inblock_use: body = insert_before_use(body, after, st['rep'])
            else: tu = st['rep'] + '\n' + tail_use
        elif nxt == 'tch':
            if inblock_use: body = insert_before_use(body, after, 'clr(!t)')
            else: tu = 'clr(!t)\n' + tail_use
        if st.get('head') and nxt == 'chg' and inblock_use: return None  # changing what the loop reads, inside it: loops.py's matter
        main = 'sub main()\n' + ind('t = mk()\n' + mks + pre + '\n' + decl + '\n' + body + tu)
        src = PRE.replace('METHOD', '') + main
    # The verdicts
    wn, wp, why = verdict(sid, pid, kid, nxt, bare, kkind, hdr)
    line = None
    if 'MARK' in (wn, wp) or kid in OWNERX:
        for i, l in enumerate(src.split('\n'), 1):
            if kl.split('\n')[0].strip() == l.strip(): line = i
    return dict(src=src, want_now=wn, want_proj=wp, why=why, line=line, kl=kl)

def insert_before_use(body, after, act):
    a = after.split('\n')[0]
    if a and a in body:
        i = body.rindex(a); m = re.search(r'( *)$', body[:i]); pad = m[1]
        return body[:i] + act.replace('\n', '\n' + pad) + '\n' + pad + body[i:]
    return body + act + '\n'

def hdr_wrap(hopen, body):
    m = re.search(r'^( *)BODY$', hopen, re.M)
    r = hopen[:m.start()] + ind(body, len(m[1]) // 2) + hopen[m.end() + 1:]
    return r if r.endswith('\n') else r + '\n'

def verdict(sid, pid, kid, nxt, bare, kind, hdr):
    """(want_now, want_proj, why)"""
    st = ST[sid]; cls = st['cls']
    if kid == 'use': return 'OK', 'OK', 'a use: no keep'
    if kid == 'cln':
        if bare and '..]' in PATH[pid][0]: return 'MARK', 'OK' if cls == 'view' else 'MARK', 'a clone of a text slice: today the slice takes a `?` (`+?x[1..]`); under the rule a slice reached through a read view is one'
        return 'OK', 'OK', 'a clone: no keep'
    if kid in OWNERX: return 'ANY', 'ANY', 'an owner type is expected: an error under both rules, offering `+`, not `?` (spec item 6)'
    if cls == 'temp':
        if kind in ('plain',): return 'OK', 'OK', 'plain data copied out of a made value'
        if kind == 'qplain' and kid in ('gen', 'tsk', 'call') and T == '?Int': return 'OK', 'OK', 'a call\'s `?Int` result is copied out (CORE §4)'
        if kind == 'vw': return 'REF', 'REF', 'an existing view (of t) copied out of a made value: today rejected as a view of the made value (REPORT, side findings)'
        if kind == 'hcopy': return 'REF', 'REF', 'an object holding a view of t, copied out of a made value'
        return 'ANY', 'ANY', 'a view of a part of a made value, kept past its statement (spec item 5)'
    # what the loan check says of the `?` form (or of a copy)
    if kind == 'plain': loan = 'OK'; lwhy = 'plain data is copied: the copy limits nothing'
    elif kind == 'qplain': loan = 'OWN' if nxt == 'chg' and (kid not in ('ret', 'last', 'gen', 'tsk', 'call') or T != '?Int') else 'OK'; lwhy = '`?` on plain data makes a view (spec item 3); a call\'s `?Int` result is copied out, a `?Pt` one is not (v0.7.2; Q7)'
    elif kind == 'vw': loan = 'OWN' if nxt == 'tch' else 'REF' if nxt == 'chg' else 'OK'; lwhy = 'a read view field copied: it carries the loans of what it views (t), not of the holder'
    elif kind == 'hcopy': loan = 'OWN' if nxt == 'tch' else 'REF' if nxt == 'chg' else 'OK'; lwhy = 'an object holding a view is copied (plain data)'
    else:
        loan = {'none': 'OK', 'late': 'OK', 'rep': 'OK', 'chg': 'OWN', 'tch': 'REF'}[nxt]
        lwhy = {'none': 'kept and used', 'late': 'the owner changes after the last use', 'rep': 'the start is re-pointed: the view carries the owner\'s loans, not the name\'s',
                'chg': 'the owner changes while the view is used', 'tch': 'what the owner views changes while a view of the owner is used'}[nxt]
        if cls == 'write' and kind == 'sv': loan = 'REF'
    if nxt == 'tch' and kind != 'vw': loan = 'REF'  # what the owner views changes while the owner lives: the owner's drop may read it
    if kind == 'sv' and nxt == 'tch': loan = 'REF'
    if cls == 'ocall' and kind == 'sv': return 'MARK', 'MARK', 'the call keeps a view of the owner it was given bare: `first(?rs)` (Q1)'
    if cls == 'ocall' and kind in ('vw', 'hcopy', 'qplain'): return 'REF', 'REF', 'a view field copied out of a call given an owner bare: v0.7.2 asks `first(?rs)` for some keeps, not others (Q1)'
    if cls == 'ocall' and not bare: return 'REF', 'REF', 'Q1: the `?` written on the far end; v0.7.2 accepts some and rejects others'
    if not bare or kind in ('plain', 'qplain', 'vw', 'hcopy'):
        return loan, loan, lwhy
    if kind == 'sv':
        if cls == 'view' and not hdr and sid == 'idx': return 'MARK', loan, 'an element of a read view: an owned place today, a view under the rule'
        if cls == 'view' and not hdr: return loan, loan, 'an existing read view forwarded'
    # bare, an owned place
    if cls == 'view':
        if kind == 'sv' and hdr: return 'MARK', loan, 'a header over a place reached through a read view: its name is a view under the rule'
        return 'MARK', loan, 'a place reached through a read view is a read view (the rule); ' + lwhy
    if cls == 'ocall' and kind != 'plain': return 'MARK', 'MARK', 'a call given an owner bare: its result is not an existing read view of an owner (spec "What does not change" 1; Q1)'
    if cls == 'write': return 'MARK', 'MARK', 'from a write view a kept read view is new and takes a `?` (spec item 2)'
    return 'MARK', 'MARK', 'from an owner, keeping a view takes a `?` (spec item 1)'

def emit(fam, idb, prog, twin=None, equiv=False, q=None, fix=None, nofix=None):
    row(id=idb, fam=fam, src=prog['src'], want_now=prog['want_now'], want_proj=prog['want_proj'], why=prog['why'], line=prog['line'], twin=twin, equiv=equiv, q=q, fix=fix, nofix=nofix)

# path.* families
rnd = random.Random(73)
for sid, st in ST.items():
    for pid, (b, q, kind, T) in PATH.items():
        for kid in KEEPS:
            for nxt in NEXT:
                pb = program(sid, pid, kid, nxt, True)
                if not pb: continue
                fam = f'path.{sid}:{pid}:{kid}:{nxt}'
                pq = program(sid, pid, kid, nxt, False)
                qq = st.get('q') or ('Q4' if pid in Q_OPT else None) or ('Q6' if pid == 'h' else None)
                if pid in Q_OPT:
                    pb['want_proj'] = 'REF'; pb['why'] += '; no `?` form is legal today (Q4)'
                    if pq: pq['want_now'] = pq['want_proj'] = 'REF'
                fix = nofix = None
                if pb['want_now'] == 'MARK' or pb['want_proj'] == 'MARK': fix = subst(q, st['S']) if q else None
                if kid in OWNERX: fix = '+' + subst(b, st['S']); nofix = '`' + subst(q, st['S']) + '`' if q else None
                tw = f'{fam}:?' if pq else None
                equiv = bool(pq) and pb['want_proj'] == (pq['want_proj'] if pq else None) and pb['want_proj'] != 'REF' and st['cls'] in ('view', 'temp')
                emit(fam, f'{fam}:-', pb, twin=tw, equiv=equiv, q=qq, fix=fix, nofix=nofix)
                if pq: emit(fam, f'{fam}:?', pq, q=qq)

# hdr.* families: a header over a path from a read view. (header text with P = the path and BODY, the `?` form's header, name kept bare, kept marked, its type, kind)
HDR = {
 'ifo':   ('if P as v\n  BODY', 'o', 'v', 'v', '?String', 'sv'),
 'ifoi':  ('if P as v\n  BODY', 'oi', 'v.name', '?v.name', '?String', 'own'),
 'ifoiv': ('if P as v\n  BODY', 'oi', 'v', 'v', '?In', 'sv'),
 'forx':  ('for v in P\n  BODY', 'xs', 'v', 'v', '?String', 'sv'),
 'forxs': ('for v in P\n  BODY', 'xs', 'v[1..]', '?v[1..]', '?String', 'sv'),
 'fori':  ('for v in P\n  BODY', 'ins', 'v.name', '?v.name', '?String', 'own'),
 'foriv': ('for v in P\n  BODY', 'ins', 'v', 'v', '?In', 'sv'),
 'forix': ('for i, v in P\n  print(i)\n  BODY', 'ins', 'v.name', '?v.name', '?String', 'own'),
 'forsl': ('for v in P\n  BODY', 'xsl', 'v', 'v', '?String', 'sv'),
 'forxx': ('for v in P\n  BODY', 'xss0', 'v', 'v', '?String', 'sv'),
 'lines': ('for v in P.lines()\n  BODY', 'name', 'v', 'v', '?String', 'sv'),
 'split': ('for v in P.split(" ")\n  BODY', 'name', 'v', 'v', '?String', 'sv'),
 'once':  ('if P.split_once(" ") as a, v\n  print(a)\n  BODY', 'name', 'v', 'v', '?String', 'sv'),
 'mtk':   ('match P\n  .who(v) =>\n    BODY\n  _ => print("o")', 'tk', 'v.name', '?v.name', '?String', 'own'),
 'mtkv':  ('match P\n  .who(v) =>\n    BODY\n  _ => print("o")', 'tk', 'v', 'v', '?In', 'sv'),
 'mnest': ('match P\n  .who(v) =>\n    match Qv.name\n      "" => print("e")\n      u =>\n        BODY\n  _ => print("o")', 'tk', 'u', 'u', '?String', 'sv'),
 'mstr':  ('match P\n  "" => print("e")\n  v =>\n    BODY', 'name', 'v', 'v', '?String', 'sv'),
 'marr':  ('match P\n  [v, ..] =>\n    BODY\n  _ => print("o")', 'xs', 'v', 'v', '?String', 'sv'),
 'mrest': ('match P\n  [_, ..v] =>\n    BODY\n  _ => print("o")', 'xs', 'v', 'v', '[]String', 'sv'),
 'mpi':   ('match P\n  [v, ..] =>\n    BODY\n  _ => print("o")', 'ins', 'v.name', '?v.name', '?String', 'own'),
 'fnd':   ('if P.find(|q| q.len > 2) as v\n  BODY', 'xs', 'v', 'v', '?String', 'sv'),
 'mget':  ('if P.get(1) as v\n  BODY', 'm', 'v', 'v', '?String', 'sv'),
 'wbx':   ('match P\n  "" => print("e")\n  v =>\n    BODY', 'bxn', 'v', 'v', '?String', 'sv'),
}
PATH['xss0'] = ('S.xss[0]', '?S.xss[0]', 'own', '?List[String]')
PATH['m'] = ('S.m', '?S.m', 'own', '?Map')
PATH['ins'] = ('S.ins', '?S.ins', 'own', '?List[In]'); PATH['tk'] = ('S.tk', '?S.tk', 'own', '?Tok')
HKEEPS = ['new', 'asg', 'psh', 'opt', 'ret', 'tsk', 'arr', 'gen', 'call', 'val']
for sid in ('par', 'self', 'forv', 'ifas', 'pay', 'res', 'idx', 'loc', 'forq', 'vfld', 'velt', 'wpar', 'wself', 'wfor', 'held', 'own', 'obind', 'ocall', 'made', 'mres'):
    st = ST[sid]
    for hid, (ht, hp, hk, hq, hT, hkind) in HDR.items():
        for kid in HKEEPS:
            for nxt in ('none', 'chg', 'late'):
                if nxt != 'none' and sid not in ('par', 'loc', 'forq', 'vfld', 'res'): continue
                pb = program(sid, hp, kid, nxt, True, hdr=(ht, hk, hT, hkind))
                if not pb: continue
                pq = program(sid, hp, kid, nxt, False, hdr=(ht, hq, hT, hkind))
                fam = f'hdr.{sid}:{hid}:{kid}:{nxt}'
                # verdicts: the header reads an owned place through the start. Today: its names are for use (B+), so a keep is MARK
                # (and a part of one is MARK even with a `?` header); under the rule, its names are views when the start is one.
                cls = st['cls']; loan = {'none': 'OK', 'late': 'OK', 'chg': 'OWN'}[nxt]
                INB = kid in ('new', 'tsk', 'arr', 'gen', 'call', 'val')
                if cls == 'temp' and INB: wn = wp = 'MARK'; why = 'a header over a part of a made value: its names are for use; kept inside the block, the `?` form is the loan check\'s'
                elif cls == 'temp': wn = wp = 'ANY'; why = 'a header over a part of a made value: its names die with it'
                elif cls == 'view': wn, wp = 'MARK', loan; why = 'the header reads a place reached through a read view: a view under the rule, so its names are views'
                else: wn = wp = 'MARK'; why = 'the header reads an owner or a write view bare: its names are for use (B+), unchanged'
                pb['want_now'], pb['want_proj'], pb['why'] = wn, wp, why
                pq['want_now'] = pq['want_proj'] = loan if cls not in ('temp', 'write', 'ocall') else 'REF' if INB or cls in ('write', 'ocall') else 'ANY'; pq['why'] = 'every `?` written'
                emit(fam, f'{fam}:-', pb, twin=f'{fam}:?', equiv=cls == 'view' or cls == 'temp' and not INB, q=st.get('q'), fix=hq if hq != hk else None)
                emit(fam, f'{fam}:?', pq, q=st.get('q'))

# gen.* families: generic bodies. Each body is checked once; at every T the verdict is one (spec, "Generics").
GPRE = PRE.replace('METHOD', '') + '''obj Box[T]
  value: T
  vs: List[T]

fun bstr() -> Box[String]
  vs = List[String]()
  !vs.push(mk())
  Box(value: mk(), vs: <vs)

fun bint() -> Box[Int]
  vs = List[Int]()
  !vs.push(4)
  Box(value: 7, vs: <vs)

fun bxs() -> Box[List[String]]
  vs = List[List[String]]()
  !vs.push(mkxs())
  Box(value: mkxs(), vs: <vs)

fun bpt() -> Box[Pt]
  vs = List[Pt]()
  !vs.push(Pt(x: 5, y: 6))
  Box(value: Pt(x: 3, y: 4), vs: <vs)

fun bin() -> Box[In]
  vs = List[In]()
  !vs.push(mki())
  Box(value: mki(), vs: <vs)

'''
GT = {'Int': ('bint()', 'print(K)'), 'String': ('bstr()', 'print(K)'), 'List[String]': ('bxs()', 'print(K.len)'), 'Pt': ('bpt()', 'print(K.x)'), 'In': ('bin()', 'print(K.name)')}
GB = {  # body id -> (generic function, bare body, `?` body, want_now of bare, want_proj of bare, why)
 'ret':   ('fun get[T](b: ?Box[T]) -> ?T', 'b.value', '?b.value', 'MARK', 'OK', 'a field of a `?Box[T]` is a view at every T, `?Int` included'),
 'bind':  ('fun get[T](b: ?Box[T]) -> ?T', 'x = b.value\nx', 'x = ?b.value\nx', 'MARK', 'OK', '`x = b.value` binds `x: ?T`'),
 'elem':  ('fun get[T](b: ?Box[T]) -> ?T', 'b.vs[0]', '?b.vs[0]', 'MARK', 'OK', 'an element of a List field, through a view'),
 'for':   ('fun get[T](b: ?Box[T]) -> ?T', 'for x in b.vs\n  return x\npanic("none")', 'for x in ?b.vs\n  return x\npanic("none")', 'MARK', 'OK', 'a header over a field of a view: its names are views'),
 'match': ('fun get[T](b: ?Box[T]) -> ?T', 'match b.vs\n  [x, ..] => return x\n  _ => panic("none")', 'match ?b.vs\n  [x, ..] => return x\n  _ => panic("none")', 'MARK', 'OK', 'a list pattern over a field of a view'),
 'slice': ('fun get[T](b: ?Box[T]) -> []T', 'b.vs[0..]', '?b.vs[0..]', 'MARK', 'OK', 'a slice of a List field, through a view'),
 'copyT': ('fun get[T](b: ?Box[T]) -> T', 'b.value', None, 'ANY', 'ANY', 'a plain `T` expected of an unbounded T: today "copies a `T`: write `[T: Copy]`"; the rule adds nothing'),
 'copyC': ('fun get[T: Copy](b: ?Box[T]) -> T', 'b.value', None, 'OK', 'OK', 'a view of plain data copies out where a plain T is expected'),
 'bindC': ('fun get[T: Copy](b: ?Box[T]) -> T', 'x = b.value\nx', None, 'OK', 'OK', '`x: ?T` copies out at the return, `T: Copy`'),
 'own':   ('fun get[T](b: ?Box[T]) -> T', 'x = b.value\n<x', None, 'ANY', 'ANY', 'a view never gives up what it views'),
}
COPYONLY = {'copyC', 'bindC'}
for gid, (sig, bb, qb, wn, wp, why) in GB.items():
    for T, (mkb, u) in GT.items():
        if gid in COPYONLY and T not in ('Int', 'Pt'): continue
        for nxt in ('none', 'chg', 'copy'):
            if nxt != 'none' and gid in ('copyT', 'own'): continue
            if nxt == 'copy' and (gid in COPYONLY or T not in ('Int', 'Pt')): continue
            def prog(body, wn_, wp_, u=u):
                if gid == 'slice': u = 'print(K.len)'
                f = sig + '\n' + ind(body)
                if gid in COPYONLY: m = f'b = {mkb}\nk = get(?b)\n' + ('b = ' + mkb + '\n' if nxt == 'chg' else '') + u.replace('K', 'k')
                elif nxt == 'copy': m = f'b = {mkb}\nk: {T} = get(?b)\nb = {mkb}\n' + u.replace('K', 'k')
                else: m = f'b = {mkb}\nk = get(?b)\n' + ('b = ' + mkb + '\n' if nxt == 'chg' else '') + u.replace('K', 'k')
                return GPRE + f + '\n' + 'sub main()\n' + ind(m)
            loan = 'OWN' if nxt == 'chg' and gid not in COPYONLY and T != 'Int' else 'OK'  # a call's `?Int` result is copied out; a `?Pt` one is not (v0.7.2; Q7)
            fam = f'gen.{gid}:{T}:{nxt}'
            w0 = wn if wn != 'OK' or loan == 'OK' else loan
            w1 = wp if wp != 'OK' else loan
            if wn == 'MARK': w0 = 'MARK'
            row(id=fam + ':-', fam=fam, src=prog(bb, w0, w1), want_now=w0, want_proj=w1, why=why + ('' if nxt == 'none' else '; the caller ' + {'chg': 'changes the Box while the result is used (a `?Int` is a view: OWN at Int too)', 'copy': 'copies the result out (`k: Int`), then changes the Box'}[nxt]),
                twin=fam + ':?' if qb else None, equiv=bool(qb), fix=None)
            if qb: row(id=fam + ':?', fam=fam, src=prog(qb, w1, w1), want_now=w1, want_proj=w1, why='every `?` written')
# generic calls: `idv(p.name)` infers T = ?String, as `idv(?p.name)` does; T = Int for `p.n`
for e, q_, T, wn in (('r.name', '?r.name', '?String', 'MARK'), ('r.inn', '?r.inn', '?In', 'MARK'), ('r.xs[0]', '?r.xs[0]', '?String', 'MARK'), ('r.n', None, 'Int', 'OK'), ('r.pt', None, 'Pt', 'OK')):
    for nxt in ('none', 'chg', 'own'):
        if nxt == 'own' and T != '?String': continue
        def prog(x):
            k = f'k = idv({x})' if nxt != 'own' else f'k: String = idv({x})'
            return PRE.replace('METHOD', '') + 'sub main()\n' + ind(f't = mk()\nrr = mkr(?t)\nr = ?rr\n{k}\n' + ('rr = mkr(?t)\n' if nxt == 'chg' else '') + use(T if nxt != 'own' else '?String', 'k'))
        loan = 'OWN' if nxt == 'chg' and T[0] == '?' else 'ANY' if nxt == 'own' else 'OK'
        fam = f'gen.call:{e}:{nxt}'
        w0 = 'ANY' if nxt == 'own' else wn if wn == 'MARK' else loan
        row(id=fam + ':-', fam=fam, src=prog(e), want_now=w0, want_proj=loan, why=f'a generic call infers T = {T} from `{e}`' + (', and an owner type expected is an error offering `+`' if nxt == 'own' else ''),
            twin=fam + ':?' if q_ else None, equiv=bool(q_), fix=('+' + e) if nxt == 'own' else None, nofix=('`' + q_ + '`') if nxt == 'own' and q_ else None)
        if q_: row(id=fam + ':?', fam=fam, src=prog(q_), want_now=loan, want_proj=loan, why='every `?` written')

# flip.*: a body that compiled with `?@` (or `r: ?R`) and now has `!@` (`r: !R`): each keep reports, once, offering `?x`
FL = [('a = @name', '?@name'), ('b = @inn.name', '?@inn.name'), ('c = @xs[0]', '?@xs[0]'), ('d = @ins[0].name', '?@ins[0].name'), ('e = @name[1..]', '?@name[1..]')]
for n in (1, 2, 3, 5):
    for sig, call in (('?@', 'rr.f()'), ('!@', '!rr.f()')):
        for spell in ('-', '?'):
            ks = FL[:n]
            lines = [(k if spell == '-' else k.split(' = ')[0] + ' = ' + fx) for k, fx in ks]
            body = '\n'.join(lines) + '\nprint(' + ', '.join(k.split(' = ')[0] for k, _ in ks) + ')\n1'
            src = PRE.replace('METHOD', '\n' + ind(f'fun f({sig}) -> Int\n' + ind(body))) + 'sub main()\n' + ind(f't = mk()\nrr = mkr(?t)\nprint({call})')
            fam = f'flip.self{n}:{sig}'
            bad = sig == '!@' and spell == '-'
            wn = 'MARK' if spell == '-' else 'OK'; wp = 'MARK' if bad else 'OK'
            lns = [i for i, l in enumerate(src.split('\n'), 1) if l.strip() in lines] if bad else None
            row(id=f'{fam}:{spell}', fam=fam, src=src, want_now=wn, want_proj=wp, why=('a write view: each keep reports once, at the keep, offering `?x` (spec "Errors")' if bad else 'a `?@` method: `@` is a read view' if spell == '-' else 'every `?` written'),
                line=lns[0] if lns else None, nrep=n if bad else None, fixes=[fx for _, fx in ks] if bad else None, twin=f'{fam}:?' if spell == '-' else None, equiv=spell == '-' and sig == '?@')
    for sig, arg in (('r: ?R', '?rr'), ('r: !R', '!rr')):
        for spell in ('-', '?'):
            ks = [(k.replace('@', 'r.').replace('r.name[1..]', 'r.name[1..]'), fx.replace('@', 'r.')) for k, fx in FL[:n]]
            lines = [(k if spell == '-' else k.split(' = ')[0] + ' = ' + fx) for k, fx in ks]
            body = '\n'.join(lines) + '\nprint(' + ', '.join(k.split(' = ')[0] for k, _ in ks) + ')\n1'
            src = PRE.replace('METHOD', '') + f'fun f({sig}) -> Int\n' + ind(body) + '\nsub main()\n' + ind(f't = mk()\nrr = mkr(?t)\nprint(f({arg}))')
            fam = f'flip.par{n}:{sig[3]}'
            bad = sig[3] == '!' and spell == '-'
            lns = [i for i, l in enumerate(src.split('\n'), 1) if l.strip() in lines] if bad else None
            row(id=f'{fam}:{spell}', fam=fam, src=src, want_now='MARK' if spell == '-' else 'OK', want_proj='MARK' if bad else 'OK', why='`?R` -> `!R`: each keep reports once' if bad else 'a read view parameter',
                line=lns[0] if lns else None, nrep=n if bad else None, fixes=[fx for _, fx in ks] if bad else None, twin=f'{fam}:?' if spell == '-' else None, equiv=spell == '-' and sig[3] == '?')

# bp.*: the B+ corpus, both ways (bplus/gen.py, patched), joined by id
def bplus():
    import tempfile
    d = tempfile.mkdtemp(); env = dict(os.environ)
    for p in ('0', '1'):
        env['PROJ'] = p
        subprocess.run([sys.executable, 'gen.py', f'{d}/bp{p}.jsonl', '1'], cwd=HERE + '/bplus', env=env, check=True, capture_output=True)
    a = [json.loads(l) for l in open(f'{d}/bp0.jsonl')]; b = [json.loads(l) for l in open(f'{d}/bp1.jsonl')]
    assert [x['id'] for x in a] == [x['id'] for x in b]
    fams = collections.defaultdict(dict)
    for x, y in zip(a, b): fams[x['fam']][x['mark']] = (x, y)
    rr = random.Random(1214); keep = []
    for f, ms in fams.items():
        changed = any(x['want'] != y['want'] for x, y in ms.values())
        if changed or rr.random() < BPS / 60000: keep.append(f)
    out = []
    for f in keep:
        ms = fams[f]
        full = max(ms, key=lambda m: m.count('?'))  # the row with every `?` the family writes
        for m, (x, y) in ms.items():
            tw = None if m == full else f'bp.{f}:{full}'
            if x['fam'].startswith('part.') and y.get('twin') is None and x.get('twin'): tw = None
            eq = tw is not None and y['want'] == ms[full][1]['want'] and y['want'] not in ('REF', 'ANY')
            out.append(dict(id=f'bp.{f}:{m}', fam='bp.' + f, src=x['src'], want_now=x['want'], want_proj=y['want'], twin=tw, equiv=eq, line=x['line'], fix=(x['fixes'] or [None])[0],
                            nofix=None, q=None, why='B+ corpus' + (': the rule changes it' if x['want'] != y['want'] else ''), nrep=x.get('nrep')))
        # twins.py's own pairs (a header's name and a `?R` parameter)
    import shutil; shutil.rmtree(d)
    return out
ROWS += bplus()
# bptrap.*: the B+ traps, with the verdicts the rule changes
def bptraps():
    import tempfile
    d = tempfile.mkdtemp()
    subprocess.run([sys.executable, 'traps.py', f'{d}/t.jsonl'], cwd=HERE + '/bplus', check=True, capture_output=True)
    PROJ_OK = {'tw_view_fld_b', 'tw_view_fsl_b', 'tw_view_idx_b', 'tw_view_lidx_b', 'tw_view_lsub_b', 'self_fld#--', 'self_for#--', 'self_lines'}
    out = []
    for l in open(f'{d}/t.jsonl'):
        r = json.loads(l); i = r['id'][5:]
        wp = 'OK' if i in PROJ_OK else r['want']
        out.append(dict(id='bptrap.' + i, fam='bptrap.' + r['fam'][5:], src=r['src'], want_now=r['want'], want_proj=wp, twin=None, equiv=False, line=r['line'], fix=None, nofix=None, q=None,
                        why='B+ trap' + (': a place reached through a read view (`p: ?P`, `l: []String`, `?@`) is a view under the rule' if wp != r['want'] else ''), nrep=r.get('nrep')))
    return out
ROWS += bptraps()
seen = set()
with open(OUT, 'w') as fo:
    for r in ROWS:
        assert r['id'] not in seen, r['id']; seen.add(r['id'])
        fo.write(json.dumps(r) + '\n')
c = collections.Counter((r['fam'].split('.')[0], r['want_now'] + '>' + r['want_proj']) for r in ROWS)
print(len(ROWS), 'rows'); [print(' ', k, v) for k, v in sorted(c.items())]
