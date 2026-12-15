#!/usr/bin/env python3
"""The generated ownership tests' programs: each keeps a view through a name a header binds (`match`, `if … as`, `while … as`, `for`,
`matches`), and each carries the verdict the header-names rule gives it (docs/CORE.md §2, "When a header reads an owned value with no `?`").

    test/views/gen.py OUT.jsonl [SCALE]      # write every program, one JSON object a line; SCALE thins the sample of families

A program is one family (the same program in every placement of the mark) in one placement. Its fields:
  id     the family and the placement: `mw:own:self:new:none:-?`
  fam    the header (the outer header first, then each inner one, `/` between), how it reaches the owner, the part of
         the name kept, how it is kept, and what the program does next
  mark   one letter a header, outermost first, then the keep: `-` bare, `?` marked
  want   OK; MARK, rejected by the spelling rule, at line `line`, offering `fixes[0]`; OWN, rejected by the loan check;
         ANY, rejected somehow (a value made in the header); REF, today's rule stands, so either verdict is right
         unless test/views/filter.txt settles it
  line   the keep's line; fixes: the keep's fix, then each header's; cls: the class of the kept value; src: the program
A program that breaks both rules wants MARK. `programs()` also returns twins.py's and loops.py's programs. Every
choice is seeded, so the output is the same on every run: test/views/views.py reads it, and a change to this file
changes the programs every run checks."""
import itertools, json, random, re, sys
HELP = {}
def h(name, src): HELP[name] = src.strip('\n') + '\n'
h('mk', 'fun mk() -> String\n  String("alpha beta", " gamma delta epsilon")')
h('yes', 'fun yes() -> Bool\n  mk().len > 2')
h('P', 'obj P\n  name: String\n  n: Int')
h('mkp', 'fun mkp() -> P\n  P(name: mk(), n: 7)')
h('Tok', 'enum Tok\n  name(s: String)\n  pair(a: String, b: String)\n  who(p: P)\n  num(n: Int)\n  eof')
h('VTok', 'enum VTok\n  name(s: ?String)\n  eof')
h('G', 'enum G[T]\n  some(v: T)\n  nil_')
h('Item', 'enum Item\n  named(n: String)\n  anon')
h('Nb', 'enum Nb\n  open(item: Item)\n  shut')
TY = {  # key: (type, body of mkKEY)
 't': ('String', 'mk()'), 'xs': ('List[String]', None), 'ps': ('List[P]', None), 'o': ('String?', 'mk()'), 'op': ('P?', 'mkp()'),
 'tok': ('Tok', 'Tok.name(s: mk())'), 'tp': ('Tok', 'Tok.who(p: mkp())'), 't2': ('Tok', 'Tok.pair(a: mk(), b: mk())'), 'm': ('Map[Int, String]', None),
 'g': ('G[String]', 'G.some(v: mk())'), 'xss': ('List[List[String]]', None), 'tks': ('List[Tok]', None), 'nb': ('Nb', 'Nb.open(item: Item.named(n: mk()))'),
 'os': ('List[P]', None), 'ns': ('List[Int]', 'List([3, 4, 5])'), 'no': ('Int?', '7'), 'tn': ('Tok', 'Tok.num(n: 7)')}
EL = {'xs': 'mk()', 'ps': 'mkp()', 'xss': 'mkxs()', 'tks': 'Tok.name(s: mk())', 'os': 'mkp()'}
for k, (ty, e) in TY.items():
    if k == 'm': h('mkm', f'fun mkm() -> {ty}\n  x = {ty}()\n  !x.put(1, mk())\n  !x.put(2, mk())\n  <x')
    elif k in EL: h('mk' + k, f'fun mk{k}() -> {ty}\n  x = {ty}()\n  !x.push({EL[k]})\n  !x.push({EL[k]})\n  <x')
    else: h('mk' + k, f'fun mk{k}() -> {ty}\n  {e}')
    h('chg_' + k, f'sub chg_{k}(x: !{ty})\n  x = mk{k}()')
    h('eat_' + k, f'sub eat_{k}(x: {ty})\n  _ = <x')
    h('pass_' + k, f'fun pass_{k}(x: ?{"(" + ty + ")" if ty[-1] == "?" else ty}) -> ?{"(" + ty + ")" if ty[-1] == "?" else ty}\n  x')
h('tail', 'fun tail(t: ?String) -> ?String\n  ?t[1..]')
h('topt', 'fun topt(t: ?String) -> (?String)?\n  return none if t.len == 0\n  ?t[1..]')
h('nm', 'fun nm(p: ?P) -> ?String\n  ?p.name')
h('hd', 'fun hd(l: []String) -> ?String\n  ?l[0]')
h('hdl', 'fun hdl(l: ?List[String]) -> ?String\n  ?l[0]')
VT = {'text': '?String', 'P': '?P', 'sl': '[]String', 'L': '?List[String]', 'int': 'Int'}
LT = {**VT, 'sl': 'SL'}
h('SL', 'type SL = []String')
DF = {'text': '"none"', 'P': '?dp', 'sl': '?dx[0..]', 'L': '?dx', 'int': '0'}
for c, v in VT.items():
    if c == 'int': h('H_int', 'obj H_int\n  hv: Int')
    else:
        h('H_' + c, f'obj H_{c}\n  hv: {v}')
    u = {'text': 'print(v)', 'P': 'print(v.name, v.n)', 'sl': 'print(v.len)\n  for q in v\n    print(q)', 'L': 'print(v.len, v[0])', 'int': 'print(v)'}[c]
    h('use_' + c, f'sub use_{c}(v: {v})\n  {u}')
    h('stash_' + c, f'sub stash_{c}(l: !List[{LT[c]}], v: {v})' + (' keeps v' if c != 'int' else '') + '\n  !l.push(v)')
    h('work_' + c, f'fun work_{c}(v: {v}) -> Int\n  use_{c}(v)\n  1')
for k, (ty, _) in TY.items():
    h('mkL' + k, f'fun mkL{k}() -> List[{ty}]\n  x = List[{ty}]()\n  !x.push(mk{k}())\n  !x.push(mk{k}())\n  <x')
    if ty[-1] != '?': h('mkn' + k, f'fun mkn{k}() -> {ty}?\n  mk{k}()')
h('M', 'obj M\n  name: String\n  hv: ?String')
h('mkh', 'fun mkh(t: ?String) -> H_text\n  H_text(hv: t)')
TEMPS = ['temp', 'tfld', 'tel', 'tch', 'tce', 'tcl', 'tme', 'tsl', 'tfs', 'tnn']  # a value made in the header, then parts of one: field, element, chains, a call's or a method's view, slices, `??`
BOX = 'obj Box\n' + ''.join(f'  {k}: {ty}\n' for k, (ty, _) in TY.items()) + '  z: Int\n'

WORD = re.compile(r'(?<![\w.])[A-Za-z_]\w*\b(?!:)')
def words(t): return {w for w in WORD.findall(t) if w in HELP}
DEPS = {a: words(b) - {a} for a, b in HELP.items()}

# The headers over each type: id -> (type, lines opening the block, name, class, lines after it, value-capable)
# S is the subject. A block's body goes where BODY stands.
F = {}
def f(id, ty, text, cls, val=False, takes=False, loop=False): F[id] = dict(ty=ty, text=text, cls=cls, val=val, takes=takes, loop=loop)
E = '  _ => print("other")\n'
f('mw', 't', 'match S\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True, True)
f('mc', 't', 'match tail(S)\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
f('ln', 't', 'for v in S.lines()\n  BODY\n', 'text', loop=True)
f('sp', 't', 'for v in S.split(" ")\n  BODY\n', 'text', loop=True)
f('spi', 't', 'for i, v in S.split(" ")\n  print(i)\n  BODY\n', 'text', loop=True)
f('spf', 't', 'for v in S.split(" ").filter(|q| q.len > 1)\n  BODY\n', 'text', loop=True)
f('so', 't', 'if S.split_once(" ") as v, w\n  print(w.len)\n  BODY\n', 'text', True)
f('ic', 't', 'if topt(S) as v\n  BODY\n', 'text', True)
f('wc', 't', 'while topt(S) as v\n  BODY\n  break\n', 'text', loop=True)
f('fr', 'xs', 'for v in S\n  BODY\n', 'text', loop=True)
f('fi', 'xs', 'for i, v in S\n  print(i)\n  BODY\n', 'text', loop=True)
f('fl', 'xs', 'for v in S.filter(|q| q.len > 1)\n  BODY\n', 'text', loop=True)
f('rv', 'xs', 'for v in S.reverse()\n  BODY\n', 'text', loop=True)
f('fz', 'xs', 'for v, w in S.zip(S0)\n  print(w.len)\n  BODY\n', 'text', loop=True)
f('p1', 'xs', 'match S\n  [v, ..] =>\n    BODY\n' + E, 'text', True, True)
f('p2', 'xs', 'match S\n  [_, v] =>\n    BODY\n' + E, 'text', True, True)
f('rs', 'xs', 'match S\n  [_, ..v] =>\n    BODY\n' + E, 'sl', True, True)
f('fd', 'xs', 'if S.find(|q| q.len > 2) as v\n  BODY\n', 'text', True)
f('mx', 'xs', 'match S[0]\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
f('pf', 'ps', 'for v in S\n  BODY\n', 'P', loop=True)
f('pp', 'ps', 'match S\n  [v, ..] =>\n    BODY\n' + E, 'P', True, True)
f('pd', 'ps', 'if S.find(|q| q.n > 2) as v\n  BODY\n', 'P', True)
f('pn', 'ps', 'match S[0].name\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
f('io', 'o', 'if S as v\n  BODY\n', 'text', True, True)
f('wo', 'o', 'while S as v\n  BODY\n  break\n', 'text', False, True, True)
f('ip', 'op', 'if S as v\n  BODY\n', 'P', True, True)
f('tm', 'tok', 'match S\n  .name(v) =>\n    BODY\n' + E, 'text', True, True)
f('tx', 'tok', 'if S matches .name(v)\n  BODY\n', 'text', True, True)
f('tw', 'tok', 'while S matches .name(v)\n  BODY\n  break\n', 'text', False, True, True)
f('tg', 'tok', 'match S\n  .name(v) if v.len > 2 =>\n    BODY\n' + E, 'text', True, True)
f('tp', 'tp', 'match S\n  .who(v) =>\n    BODY\n' + E, 'P', True, True)
f('t2', 't2', 'match S\n  .pair(a: w, b: v) =>\n    print(w.len)\n    BODY\n' + E, 'text', True, True)
f('gm', 'g', 'match S\n  .some(v) =>\n    BODY\n' + E, 'text', True, True)
f('mi', 'm', 'for v in S\n  BODY\n', 'E', loop=True)
f('mv', 'm', 'for v in S.values()\n  BODY\n', 'text', loop=True)
f('mg', 'm', 'if S.get(1) as v\n  BODY\n', 'text', True)
f('lf', 'xss', 'for v in S\n  BODY\n', 'L', loop=True)
f('lp', 'xss', 'match S\n  [v, ..] =>\n    BODY\n' + E, 'L', True, True)
f('nf', 'ns', 'for v in S\n  BODY\n', 'int', loop=True)
f('ni', 'no', 'if S as v\n  BODY\n', 'int', True, True)
f('nm', 'tn', 'match S\n  .num(v) =>\n    BODY\n' + E, 'int', True, True)
# Only inner or outer headers of a nest.
f('kf', 'tks', 'for v in S\n  BODY\n', 'Tok', loop=True)
f('kp', 'tks', 'match S\n  [v, ..] =>\n    BODY\n' + E, 'Tok', True, True)
f('no', 'nb', 'match S\n  .open(v) =>\n    BODY\n' + E, 'Item', True, True)
f('im', 'Item', 'match S\n  .named(v) =>\n    BODY\n' + E, 'text', True)
HOLD = {  # holders of existing views of `t`
 'vs': ('List[?String]', 'vs = List[?String]()\n!vs.push(?t)\n!vs.push(?t[2..])\n', 'vs = List[?String]()\n'),
 'ov': ('(?String)?', 'ov: (?String)? = ?t\n', 'ov = none\n'), 'vt': ('VTok', 'vt = VTok.name(s: ?t)\n', 'vt = VTok.eof\n'),
 'hh': ('H_text', 'hh = H_text(hv: ?t)\n', 'hh = H_text(hv: "q")\n')}
HOLD['hs'] = ('List[H_text]', 'hs = List[H_text]()\n!hs.push(H_text(hv: ?t))\n', 'hs = List[H_text]()\n')
HOLD['ms'] = ('List[M]', 'ms = List[M]()\n!ms.push(M(name: mk(), hv: ?t))\n', 'ms = List[M]()\n')
for k, c in (('hs', 'Hv'), ('ms', 'M')):
    for b in ('fr', 'p1'): f(f'{b}_{k}', k, F[b]['text'], c, F[b]['val'], loop=F[b]['loop'])
# A value made in the header that holds only existing views
HOLD['mh'] = ('H_text', '', '')
f('mh_fld', 'mh', 'match H_text(hv: ?t).hv\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
f('mh_call', 'mh', 'match mkh(?t).hv\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
f('mh_pay', 'mh', 'if VTok.name(s: ?t) matches .name(v)\n  BODY\n', 'text', True)
f('mh_arr', 'mh', 'for v in [?t[0..], ?t[2..]]\n  BODY\n', 'text', loop=True)
f('mh_el', 'mh', 'match [?t[0..], ?t[2..]][0]\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)
for k, b in (('vs', 'fr'), ('vs', 'p1'), ('ov', 'io'), ('vt', 'tm')): f(b + '_' + k, k, F[b]['text'], 'text', F[b]['val'], loop=F[b]['loop'])
f('mw_hh', 'hh', 'match S.hv\n  "" => print("e")\n  v =>\n    BODY\n', 'text', True)

# Parts of a name: part -> (text, marked text, class of the result, 1: an owned place, so a view of it takes its own `?` even where the name is a view; 2: an existing view, forwarded bare)
PART = {
 'text': {'self': ('v', '?v', 'text', 0), 'sl': ('v[1..]', '?v[1..]', 'text', 0), 'call': ('tail(v)', 'tail(?v)', 'text', 0), 'trim': ('v.trim()', '?v.trim()', 'text', 0)},
 'P': {'self': ('v', '?v', 'P', 0), 'fld': ('v.name', '?v.name', 'text', 1), 'fsl': ('v.name[1..]', '?v.name[1..]', 'text', 1), 'call': ('nm(v)', 'nm(?v)', 'text', 0)},
 'sl': {'self': ('v', '?v', 'sl', 0), 'idx': ('v[0]', '?v[0]', 'text', 1), 'sub': ('v[0..]', '?v[0..]', 'sl', 0), 'call': ('hd(v)', 'hd(?v)', 'text', 0)},
 'L': {'self': ('v', '?v', 'L', 0), 'idx': ('v[0]', '?v[0]', 'text', 1), 'sub': ('v[0..]', '?v[0..]', 'sl', 1), 'call': ('hdl(v)', 'hdl(?v)', 'text', 0)},
 'E': {'val': ('v.value', '?v.value', 'text', 0), 'vsl': ('v.value[1..]', '?v.value[1..]', 'text', 0)},
 'Hv': {'hv': ('v.hv', '?v.hv', 'text', 2), 'hsl': ('v.hv[1..]', '?v.hv[1..]', 'text', 2), 'hcl': ('tail(v.hv)', 'tail(?v.hv)', 'text', 2)},
 'M': {'hv': ('v.hv', '?v.hv', 'text', 2), 'hsl': ('v.hv[1..]', '?v.hv[1..]', 'text', 2), 'hcl': ('tail(v.hv)', 'tail(?v.hv)', 'text', 2), 'fld': ('v.name', '?v.name', 'text', 1)},
 'int': {'self': ('v', '?v', 'int', 0)}, 'Tok': {}, 'Item': {}}
KEEP = ['new', 'asg', 'fld', 'ctr', 'ret', 'val', 'psh', 'stf', 'opt', 'tsk', 'clo', 'use']
INB = ('new', 'tsk', 'clo', 'use')
# Sources: how the header reaches the owner. (decl after the owner, subject with no mark, marked, status)
def source(s, k):
    X = {'own': k, 'fld': 'b.' + k, 'self': '@' + k, 'qpar': 'qb.' + k}.get(s)
    if X: return '', X, '?' + X, 'PLACE'
    P = {'tfld': f'mkbox().{k}', 'tel': f'mkL{k}()[0]', 'tch': f'mkbb().b.{k}', 'tce': f'mkbl()[0].{k}', 'tme': f'mkbox().g_{k}()', 'tsl': f'mk{k}()[0..]', 'tfs': f'mkbox().{k}[0..]', 'tnn': f'(mkn{k}() ?? mk{k}())'}.get(s)
    if P: return '', P, '?' + P, 'TEMP'
    if s == 'tcl': return '', f'pass_{k}(mkbox().{k})', f'pass_{k}(?mkbox().{k})', 'TEMP'
    if s == 'bang': return '', '!' + k, None, 'PLACE'  # `!` headers: today's rules
    return {'view': (f'vw = ?{k}\n', 'vw', '?vw', 'VIEW'), 'fview': (f'vw = ?b.{k}\n', 'vw', '?vw', 'VIEW'), 'par': ('', 'vw', '?vw', 'VIEW'), 'held': (f'hw = !{k}\n', 'hw', '?hw', 'PLACE'),
     'call': ('', f'pass_{k}({k})', f'pass_{k}(?{k})', 'PLACE'), 'cview': (f'vw = ?{k}\n', f'pass_{k}(vw)', f'pass_{k}(?vw)', 'VIEW'),
     'slc': ('', f'{k}[0..]', f'?{k}[0..]', 'PLACE'), 'sview': (f'vw = ?{k}\n', 'vw[0..]', '?vw[0..]', 'VIEW'), 'temp': ('', f'mk{k}()', f'?mk{k}()', 'TEMP')}[s]
VWS = ('view', 'par', 'cview')  # sources that are a view held in a name
SRC = ['own', 'fld', 'self', 'qpar', 'view', 'fview', 'par', 'held', 'call', 'cview', 'slc', 'sview', 'bang'] + TEMPS
ind = lambda s, n: ''.join('  ' * n + l + '\n' for l in s.split('\n') if l)
def put(text, body):
    m = re.search(r'^( *)BODY\n', text, re.M); return text[:m.start()] + ind(body, len(m[1]) // 2) + text[m.end():]

def program(levels, src, part, keep, nxt, marks):
    """levels: [(form, part of the outer name it reads)], outermost first. Returns the program and its verdict, or None."""
    f0 = F[levels[0][0]]; k = f0['ty']; hold = k in HOLD; why = []
    if hold:
        decl0, bare, marked, st = '', k, '?' + k, 'PLACE' if k == 'ms' else 'VIEW'
        if k == 'mh' and marks[0] == '?': return
        if src != 'own': return
    else: decl0, bare, marked, st = source(src, k)
    if src == 'bang' and (marks[0] == '?' or not re.search(r'\bS( as|\n| matches)', f0['text'])): return
    if src == 'tnn' and TY[k][0][-1] == '?': return
    if src in ('slc', 'sview', 'tsl', 'tfs') and k not in ('t', 'xs', 'ps', 'ns', 'xss', 'tks'): return
    fnsrc = src in ('self', 'qpar', 'par')
    # The headers
    texts, vals, fixes = [], True, []
    if src in ('slc', 'sview', 'tsl', 'tfs') and levels[0][0] in ('mx', 'pn'): return
    # `match S[0]` and `match S[0].name` of a call: the header's `?` goes on the subject, `?pass_xs(xs)[0]`; on the
    # argument, `pass_xs(?xs)`, it changes nothing, as the parameter is a view already.
    if levels[0][0] in ('mx', 'pn') and src in ('call', 'cview'): marked = '?' + bare
    subj = marked if marks[0] == '?' else bare; fixes.append(marked)
    if marks[0] == '?' and st != 'TEMP': st = 'VIEW'
    # An element of what a view views is an owned part (CORE §2, clarification 1): with no `?` on the header, the
    # name `match vw[0]` binds is for use, as it is over an owner's element.
    elif levels[0][0] in ('mx', 'pn') and src in VWS: st = 'PLACE'
    top = st
    for i, (fm, via) in enumerate(levels):
        fo = F[fm]
        if i:
            p = PART.get(cls, {}).get(via) if via != 'self' else ('v', '?v', cls, 0)
            if p is None: return
            nt = 'v%d' % i; texts[-1] = re.sub(r'\bv\b(?!\()', nt, texts[-1]) if 0 else texts[-1]
            if marks[i] == '?': subj = p[1]; st = 'VIEW'
            else:
                subj = p[0]
                if p[3] == 1 and st == 'VIEW': st = 'PLACE'
            fixes.append(re.sub(r'\bv\b', 'v%d' % (i - 1), p[1])); subj = re.sub(r'\bv\b', 'v%d' % (i - 1), subj)
        t = fo['text'].replace('S0', k if src in ('own', 'slc', 'call') else 'mk()').replace('S', subj) if 'S0' not in fo['text'] else fo['text'].replace('S0', 'zz').replace('S', subj)
        t = re.sub(r'\bv\b', 'v%d' % i, t); t = re.sub(r'\bw\b', 'w%d' % i, t); t = re.sub(r'\bi\b', 'i%d' % i, t)
        texts.append(t); cls = fo['cls']; vals = vals and fo['val']
    n = len(levels) - 1; loop = any(F[a]['loop'] for a, _ in levels)
    p = PART[cls].get(part)
    if p is None: return
    e = re.sub(r'\bv\b', f'v{n}', p[1] if marks[-1] == '?' else p[0]); R = p[2]; ebare = re.sub(r'\bv\b', f'v{n}', p[0])
    fixes.insert(0, re.sub(r'\bv\b', f'v{n}', p[1]))
    if src == 'held' and marks[0] == '-' and k in ('o', 'op', 'no'): return  # `if w as v` passes a held write view on: not this rule's
    if R == 'int' and marks[-1] == '?': return  # `?` on plain data is a view, not a placement of the mark: traps.py
    # The keep
    u, D = f'use_{R}', DF[R]; pre = {}; T = VT[R]; Tp = f'({T})' if R != 'int' else T
    if keep == 'new': body, use = f'k = {e}\n@IN{u}(k)\n', ''
    elif keep == 'use':
        if marks[-1] == '?' or nxt not in ('none', 'late'): return
        body, use = f'{u}({e})\n', ''
    elif keep == 'tsk': body, use = f'j = work_{R}({e})&\n@INprint(>j)\n', ''
    elif keep == 'clo':
        if part != 'self' or marks[-1] != '?' or R == 'int': return
        body, use = f'c = |?v{n}| {u}(v{n})\n@INc()\n', ''
    elif keep == 'asg': dec, body, use = f'keep: {T} = {D}\n', f'keep = {e}\n', f'{u}(keep)\n'
    elif keep == 'fld': dec, body, use = f'hh = H_{R}(hv: {D})\n', f'hh.hv = {e}\n', f'{u}(hh.hv)\n'
    elif keep == 'ctr': dec, body, use = f'hh = H_{R}(hv: {D})\n', f'hh = H_{R}(hv: {e})\n', f'{u}(hh.hv)\n'
    elif keep == 'psh': dec, body, use = f'l = List[{LT[R]}]()\n', f'!l.push({e})\n', f'for q in l\n  {u}(q)\n'
    elif keep == 'stf': dec, body, use = f'l = List[{LT[R]}]()\n', f'stash_{R}(!l, {e})\n', f'for q in l\n  {u}(q)\n'
    elif keep == 'opt': dec, body, use = f'ko: {Tp}? = none\n', f'ko = {e}\n', f'{u}(ko ?? {D})\n'
    elif keep == 'val':
        if not vals: return
        dec, body, use = '', f'{e}\n', f'{u}(keep)\n'
    elif keep == 'ret': dec, body, use = '', f'return {e}\n', ''
    if keep in INB: dec = ''
    if hold and keep in ('fld', 'ctr') and k == 'hh': return
    inner = body
    if keep == 'ret': texts = [re.sub(r'^break\n', '', re.sub(r'^  break\n', '', t, flags=re.M), flags=re.M) for t in texts]
    if keep == 'val':
        for t in reversed(texts):
            t = t.replace('print("e")', D).replace('print("other")', D)
            if t.startswith('if '): t = t + f'else\n  {D}\n'
            inner = put(t, inner)
        inner = 'keep = ' + inner
    else:
        for t in reversed(texts): inner = put(t, inner)
    # What happens next
    X = k if src not in ('fld', 'fview') else 'b.' + k; root = 'b' if src in ('fld', 'fview') else k
    owner = (f'b = mkbox()\n' if src in ('fld', 'fview') else f't = mk()\n{HOLD[k][1]}' if hold else '' if src in TEMPS else f'{k} = mk{k}()\n') + decl0
    if any('zz' in t for t in texts): owner = 'zz = mkxs()\n' + owner
    ACT = {'chg': f'chg_{k}(!{X})\n', 'mv': f'eat_{k}(<{k})\n' if root != 'b' else 'eatb(<b)\n', 're': f'{X} = mk{k}()\n', 'sib': 'b.z += 1\n', 'chgh': HOLD[k][2] if hold else '', 'chgt': 'chg_t(!t)\n'}
    if nxt in ('chg', 'mv', 're') and hold or nxt in ('chgh', 'chgt') and not hold: return
    if nxt == 'sib' and root != 'b' or src in TEMPS and nxt not in ('none', 'loop'): return
    if fnsrc and nxt not in ('none',) and not (keep == 'ret' and nxt in ('chg', 'mv', 'late')): return
    outer = keep not in INB and keep != 'ret'
    if nxt in ('loop', 'drop') and not outer: return
    if keep == 'ret' and not fnsrc and nxt != 'none': return
    dp = ('dp = mkp()\n' if 'dp' in dec + inner + use else '') + ('dx = mkxs()\n' if re.search(r'\bdx\b', dec + inner + use) else '')
    act = ACT.get(nxt, '')
    inb = act if keep in INB and nxt not in ('late', 'none') else ''
    inner = re.sub(r'^( *)@IN', lambda m: ind(inb, len(m[1]) // 2) + m[1], inner, flags=re.M)
    if nxt == 'late': tailact = ACT['chg'] if not hold else ACT['chgt']
    else: tailact = ''
    if keep == 'ret':
        par = {'self': '?@', 'qpar': 'qb: ?Box', 'par': f'vw: {"?" + TY[k][0] if TY[k][0][-1] != "?" else "?(" + TY[k][0] + ")"}' if not hold else ''}.get(src, '')
        need = ('dp' in D) * 'dp: ?P' + ('dx' in D) * 'dx: ?List[String]'
        sig = ', '.join(x for x in (par, need) if x); D2 = D.replace('?dp', 'dp').replace('?dx', 'dx') if D != '?dx[0..]' else '?dx[0..]'
        fn = f'fun f({sig}) -> {T}\n' + ind((owner if not fnsrc else 'zz = mkxs()\n' if 'zz' in inner else '') + inner + f'{D2}\n', 1)
        mainp = ('dp = mkp()\n' if need.startswith('dp') else 'dx = mkxs()\n' if need else '')
        a = need and '?' + need[:2]
        if src == 'par': mainp += f'{k} = mk{k}()\n'; call = f'f(?{k}' + (f', {a}' if a else '') + ')'; ch = f'chg_{k}(!{k})\n'; mvv = f'eat_{k}(<{k})\n'
        elif src == 'qpar': mainp += 'b = mkbox()\n'; call = 'f(?b' + (f', {a}' if a else '') + ')'; ch = f'chg_{k}(!b.{k})\n'; mvv = 'eatb(<b)\n'
        elif src == 'self': mainp += 'b = mkbox()\n'; call = f'?b.f({a})'; ch = f'chg_{k}(!b.{k})\n'; mvv = 'eatb(<b)\n'
        else: call = f'f({a})'; ch = mvv = ''
        mainp += f'r = {call}\n' if R != 'int' else f'r = {call.lstrip("?")}\n'
        mainp += {'chg': ch, 'mv': mvv}.get(nxt, '') + f'{u}(r)\n' + (ch if nxt == 'late' else '')
        if src == 'self': box = BOX + '\n' + ind(fn, 1); prog = ''
        else: box = BOX; prog = fn + '\n'
    else:
        if nxt == 'loop':
            if keep == 'val': return
            mid = owner + dp + dec + 'for _ in 0..2\n' + ind(use + (act or ACT['chgt' if hold else 'chg'] if src not in TEMPS else '') + inner, 1) + use
        elif nxt == 'drop':
            if keep == 'val': mid = dp + f'keep: {T} = {D}\nif yes()\n' + ind(owner + inner, 1) + use
            else: mid = dp + dec + 'if yes()\n' + ind(owner + inner, 1) + use
        else: mid = owner + dp + dec + inner + (act if outer else '') + use + tailact
        box = BOX
        if fnsrc:
            par = {'self': '?@', 'qpar': 'qb: ?Box', 'par': 'vw: ' + (f'?{TY[k][0]}' if TY[k][0][-1] != '?' else f'?({TY[k][0]})')}[src]
            mid = mid.replace(f'{k} = mk{k}()\n', '', 1) if mid.startswith(f'{k} = mk{k}()\n') else mid.replace(f'zz = mkxs()\n{k} = mk{k}()\n', 'zz = mkxs()\n', 1)
            fn = f'sub f({par})\n' + ind(mid, 1)
            mainp = {'self': 'b = mkbox()\nb.f()\n', 'qpar': 'b = mkbox()\nf(?b)\n', 'par': f'{k} = mk{k}()\nf(?{k})\n'}[src]
            if src == 'self': box = BOX + '\n' + ind(fn, 1); prog = ''
            else: prog = fn + '\n'
        else: prog, mainp = '', mid
    body = prog + 'sub main()\n' + ind(mainp, 1)
    if re.search(r'\b(Box|mkbox|eatb|mkbb|mkbl)\b', body) or src == 'self':
        if src == 'tme': box += '\n' + ind(f'fun g_{k}(?@) -> ?{"(" + TY[k][0] + ")" if TY[k][0][-1] == "?" else TY[k][0]}\n  ?@{k}\n', 1)
        need = box + '\nfun mkbox() -> Box\n  Box(' + ', '.join(f'{a}: mk{a}()' for a in TY) + ', z: 0)\n\n' + ('sub eatb(x: Box)\n  _ = <x\n\n' if 'eatb' in body else '') + ('obj BB\n  b: Box\n\nfun mkbb() -> BB\n  BB(b: mkbox())\n\n' if 'mkbb' in body else '') + ('fun mkbl() -> List[Box]\n  x = List[Box]()\n  !x.push(mkbox())\n  <x\n\n' if 'mkbl' in body else '')
    else: need = ''
    seen = set(); todo = words(need + body)
    while todo:
        seen |= todo; todo = {b for a in todo for b in DEPS[a]} - seen
    order = [a for a in HELP if a in seen]
    srctext = '\n'.join(HELP[a] for a in order) + ('\n' if order else '') + need + body
    # The verdict
    keepline = None
    for i, l in enumerate(srctext.split('\n'), 1):
        if l.strip() == body_key(keep, e, R, n): keepline = i
    if R == 'int' or marks[-1] == '?' or keep == 'use' or p[3] == 2: mark = False
    elif st == 'PLACE' or p[3] == 1: mark = True
    else: mark = False
    # Does the loan check reject it, whatever the marks?
    own = False
    if top == 'TEMP':
        if R == 'int' or keep == 'use': want = 'REF'
        elif keep not in INB: want = 'ANY'
        else: want = 'REF' if '?' in marks else 'MARK'
        return srctext, want, keepline, fixes, R, st
    if keep == 'use': return srctext, 'OK', None, fixes, R, st
    if R != 'int':
        if hold: own = nxt in ('chgt', 'drop') or nxt == 'loop' or keep == 'ret' or nxt == 'chgh' and k == 'ms' and p[3] == 1
        elif keep == 'ret': own = not fnsrc or nxt in ('chg', 'mv')
        else: own = nxt in ('chg', 'mv', 're', 'loop', 'drop')
    if nxt == 'loop' and src in ('view', 'fview', 'held', 'cview', 'sview'): own = True  # the held view is read again on the next pass
    if keep in INB and nxt in ('chg', 'mv', 're', 'chgh', 'chgt') and (R == 'int' or hold):
        want = 'REF'
        if hold and nxt == 'chgt': want = 'OWN'
    elif mark is True: want = 'MARK'
    else: want = 'OWN' if own else 'OK'
    return srctext, want, keepline, fixes, R, st
def body_key(keep, e, R, n):
    return {'use': f'use_{R}({e})', 'new': f'k = {e}', 'tsk': f'j = work_{R}({e})&', 'clo': f'c = |?v{n}| use_{R}(v{n})', 'asg': f'keep = {e}', 'fld': f'hh.hv = {e}', 'ctr': f'hh = H_{R}(hv: {e})',
            'psh': f'!l.push({e})', 'stf': f'stash_{R}(!l, {e})', 'opt': f'ko = {e}', 'val': e, 'ret': f'return {e}'}[keep]

NEXT = ['none', 'chg', 'mv', 're', 'loop', 'drop', 'late', 'sib', 'chgh', 'chgt']
# Nests: an inner header reads the outer name, or a part of it.
TAKE = {'text': [('mw', 'self'), ('mc', 'self'), ('sp', 'self'), ('so', 'self'), ('ic', 'self'), ('mw', 'sl')], 'P': [('mw', 'fld'), ('so', 'fld'), ('ic', 'fld'), ('sp', 'fld')],
        'L': [('fr', 'self'), ('p1', 'self'), ('rs', 'self'), ('fd', 'self'), ('mw', 'idx')], 'sl': [('fr', 'self'), ('p1', 'self'), ('mw', 'idx')], 'E': [('mw', 'val'), ('so', 'val')],
        'Tok': [('tm', 'self'), ('tx', 'self')], 'Item': [('im', 'self')]}
ONE = [a for a in F if a not in ('kf', 'kp', 'no', 'im')]
def nests(depth):
    r = [((a, None),) for a in F if a != 'im' and F[a]['cls'] != 'int' and F[a]['ty'] not in HOLD]
    for _ in range(depth - 1): r = [c + (i,) for c in r for i in TAKE[F[c[-1][0]]['cls']]]
    return r
def programs(SCALE=1.0):
    """Every program: the families of one header and of nests, sampled with a fixed seed, then twins.py's and loops.py's."""
    rnd = random.Random(1214); rows = []; fams = set()
    def family(levels, src, part, keep, nxt):
        fam = '/'.join(f'{a}{"." + v if v and v != "self" else ""}' for a, v in levels) + f':{src}:{part}:{keep}:{nxt}'
        if fam in fams: return 0
        fams.add(fam); c = 0
        if nxt != 'none' and not family(levels, src, part, keep, 'none') and fam.rsplit(':', 1)[0] + ':none' not in fams: return 0
        for marks in itertools.product('-?', repeat=len(levels) + 1):
            r = program(levels, src, part, keep, nxt, marks)
            if not r: continue
            s, want, line, fixes, R, st = r
            rows.append(dict(id=f'{fam}:{"".join(marks)}', fam=fam, mark=''.join(marks), want=want, line=line, fixes=fixes, cls=R, src=s)); c += 1
        return c
    for a in ONE:
        for src in SRC:
            for part in PART[F[a]['cls']]:
                for keep in KEEP:
                    for nxt in NEXT:
                        main = part in ('self', 'val', 'hv') and nxt in ('none', 'chg', 'chgh', 'chgt')
                        rate = (0.3 if main else 0.04) if src in TEMPS[1:] else 1 if main else 0.12
                        if rnd.random() < rate * SCALE: family(((a, None),), src, part, keep, nxt)
    for depth, count, srcs in ((2, 2000, SRC[:12]), (3, 800, SRC[:12]), (2, 1500, TEMPS), (3, 500, TEMPS)):
        N = nests(depth); got = 0; tries = 0
        while got < count * SCALE and tries < 200000:
            tries += 1; c = rnd.choice(N); cls = F[c[-1][0]]['cls']
            if not PART[cls]: continue
            got += family(c, rnd.choice(srcs), rnd.choice(list(PART[cls])), rnd.choice(KEEP), rnd.choice(NEXT[:8])) > 0
    rows += twins.rows()
    # The header reads a part or a slice of a held view and the body changes the owner (LEN: safe by its paths, or only once; today's rules may reject it)
    rows += [dict(r, want='REF' if r['want'] == 'LEN' else r['want']) for r in loops.rows()]
    return rows
import twins, loops
if __name__ == '__main__':
    import collections
    rows = programs(float(sys.argv[2]) if len(sys.argv) > 2 else 1.0)
    with open(sys.argv[1], 'w') as fo:
        for r in rows: fo.write(json.dumps(r) + '\n')
    print(len(rows), 'programs,', len({r['fam'] for r in rows}), 'families', collections.Counter(r['want'] for r in rows), 'no line:', sum(r['line'] is None for r in rows))
