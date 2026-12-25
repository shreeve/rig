"""Every way to give a task a write view (G) x every way for the task to leave its binding (E). 2026-12-24.
Rule (CORE 5, 6; concurrency.md "Where a task may go"): a task keeps its call's write loan while it runs, so
the owner is unusable until the wait. Every program reads the owner while the task runs: all must be refused.
`ctl/` is the same without that read and with the wait at once: shows that the refusal is for the read or the pin."""
import json,re
H='''use std.time

obj X
  s: String
  n: Int
  l: List[String]

  fun bump(!@) -> Int
    nap()
    !@s.append("+more text, long enough to grow the buffer")
    @n

api Mk
  type Item

  fun make(!@) -> Item from @

obj Z: Mk
  x: X

  fun make(!@) -> !X from @
    !@x

obj Q: Mk
  x: X

  fun make(!@) -> (!X)? from @
    !@x

sub nap()
  time.sleep(ms: 5) catch return

fun wr(x: !X) -> Int
  nap()
  !x.s.append("+more text, long enough to grow the buffer")
  x.n

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  nap()
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")
    return w.n
  0

fun optl(k: Int, x: (!X)? = none) -> Int
  nap()
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")
    return w.n + k
  0

fun gen[M: Mk](x: M.Item, f: sub(M.Item)) -> Int
  nap()
  f(<x)
  $size(M)

sub wz(x: !X)
  !x.s.append("+more text, long enough to grow the buffer")

sub wq(x: (!X)?)
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")

fun sl(x: (![]String)?) -> Int
  nap()
  if <x as w
    w[0] = String("other text for the element, long enough for the heap")
  1

fun somes(a: !X) -> (![]String)? from a
  !a.l[..]

fun yes() -> Bool
  true

'''
# name: (param type of a starter, how the starter calls the task from `p`, how main gives p from `a`)
G={
 'plain':('!X','wr(!p)&','!a'),
 'self':('!X','!p.bump()&','!a'),
 'opt':('(!X)?','opt(<p)&','some(!a)'),
 'optnamed':('(!X)?','optl(1, x: <p)&','some(!a)'),
 'optcall':('!X','opt(some(!p))&','!a'),
 'optwrap':('!X','opt(!p)&','!a'),
 'optjoin':('!X','opt(!p if yes() else none)&','!a'),
 'optif':('(!X)?','opt(<p if yes() else none)&','some(!a)'),
 'join':('!X','wr(!p if yes() else !p)&','!a'),
 'item':('!X','gen[Z](!p, wz)&','!a'),
 'itemopt':('(!X)?','gen[Q](<p, wq)&','some(!a)'),
 'gitem':('M.Item','gen[M](<p, f)&','!a','[M: Mk]',', f: sub(M.Item)','[Z]',', wz'),
 'gitemopt':('M.Item','gen[M](<p, f)&','some(!a)','[M: Mk]',', f: sub(M.Item)','[Q]',', wq'),
 'dflt':('(!X)?','optl(1, <p)&','some(!a)'),
 'slice':('(![]String)?','sl(<p)&','somes(!a)'),
 'boxed':('!*Box','!p.bump()&','!b'),
}
# name: (top declarations, statements that leave the running task in `t`), {P} type, {C} call, {A} given
E={
 'bound':('','p = {A}\nt = {C}'),
 'ret':('fun start(p: {P}) -> Task[Int] from p\n  {C}\n\n','t = start({A})'),
 'retkw':('fun start(p: {P}) -> Task[Int] from p\n  return {C}\n\n','t = start({A})'),
 'retbound':('fun start(p: {P}) -> Task[Int] from p\n  u = {C}\n  <u\n\n','t = start({A})'),
 'retif':('fun start(p: {P}) -> Task[Int] from p\n  if yes()\n    return {C}\n  num()&\n\nfun num() -> Int\n  1\n\n','t = start({A})'),
 'retopt':('fun start(p: {P}) -> Task[Int]? from p\n  {C}\n\n','if start({A}) as t'),
 'retobj':('obj H\n  t: Task[Int]\n\nfun start(p: {P}) -> H from p\n  H(t: {C})\n\n','h = start({A})\nt = <h.t'),
 'retlist':('fun start(p: {P}) -> List[Task[Int]] from p\n  l: List[Task[Int]] = List()\n  !l.push({C})\n  l\n\n','l = start({A})\nif !l.pop() as t'),
 'retset':('fun start(p: {P}) -> Tasks[Int] from p\n  l = Tasks[Int]()\n  !l.add({C})\n  l\n\n','t = start({A})'),
 'keepset':('sub start(l: !Tasks[Int], p: {P}) keeps p\n  !l.add({C})\n\n','t = Tasks[Int]()\nstart(!t, {A})'),
 'keeplist':('sub start(l: !List[Task[Int]], p: {P}) keeps p\n  !l.push({C})\n\n','l: List[Task[Int]] = List()\nstart(!l, {A})\nif !l.pop() as t'),
 'keepplace':('sub start(l: !Task[Int], p: {P}) keeps p\n  l = {C}\n\nfun num() -> Int\n  1\n\n','t = num()&\nstart(!t, {A})'),
 'keepopt':('sub start(l: !(Task[Int]?), p: {P}) keeps p\n  l = {C}\n\n','o: Task[Int]? = none\nstart(!o, {A})\nif <o as t'),
 'set':('','p = {A}\nt = Tasks[Int]()\n!t.add({C})'),
 'obj':('obj H\n  t: Task[Int]\n\n','p = {A}\nh = H(t: {C})\nt = <h.t'),
 'list':('','p = {A}\nl = List([{C}])\nif !l.pop() as t'),
 'enum':('enum V\n  one(t: Task[Int])\n  two\n\n','p = {A}\nv = V.one({C})\nmatch <v\n  .two => print(0)\n  .one(t) =>'),
 'through':('fun keep(t: Task[Int]) -> Task[Int] from t\n  <t\n\n','p = {A}\nt = keep({C})'),
 'throughT':('fun keep[T](t: T) -> T from t\n  <t\n\n','p = {A}\nt = keep({C})'),
 'nested':('fun wait(t: Task[Int]) -> Int\n  >t\n\n','p = {A}\nt = wait({C})&'),
 'join':('fun num() -> Int\n  1\n\n','p = {A}\nt = {C} if yes() else num()&'),
 'moved':('','p = {A}\nu = {C}\nt = <u'),
 'optional':('','p = {A}\no: Task[Int]? = {C}\nif <o as t'),
 'closure':('','p = {A}\nu = {C}\nt = later(|<u| >u)&\n'.replace('t = later(|<u| >u)&\n','f = |<u|\n  >u\nt = num()&')),
 'chan':('use std.task\n','c = ^Chan[Task[Int]](1)\np = {A}\n!c.send({C}) catch return\nif !c.recv() as t'),
 'cell':('','p = {A}\nc = Cell({C})\nt = c.replace(num()&)'),
}
LOOKS='r = ?a.l[0]\nprint(r)\ntime.sleep(ms: 60) catch return\nprint(r)\n'
LOOK='r = ?a.s\nprint(r)\ntime.sleep(ms: 60) catch return\nprint(r)\n'
P={}
def ind(s,n): return ''.join(' '*n+l+'\n' if l else '\n' for l in s.rstrip('\n').split('\n'))
for g,gg in G.items():
    pt,c,a=gg[:3]; gs,fp,gi,fa=gg[3:] if len(gg)>3 else ('','','','')
    if g=='boxed': continue
    for e,(top,st) in E.items():
        if g.startswith('gitem') and ('{C}' in st): continue
        f=lambda s: re.sub(r'start\((!\w+, )?\{A\}\)',lambda m:'start'+gi+'('+(m[1] or '')+'{A}'+fa+')',s).replace('fun start(','fun start'+gs+'(').replace('sub start(','sub start'+gs+'(').replace('p: {P})','p: {P}'+fp+')').replace('{P}',pt).replace('{C}',c).replace('{A}',a)
        wait='l_q = >t\nprint(l_q.len)' if e in('retset','keepset','set') else 'print(>t)'
        for kind in('use','ctl'):
            tail=((LOOKS if g=='slice' else LOOK) if kind=='use' else '')+wait
            last=st.split('\n')[-1]
            inner=ind(tail,4 if '.one' in last else 2) if last.startswith('if ') or last.startswith('  .one') else tail
            body='a = X(s: String("text ", 1, ", long enough for the heap"), n: 1, l: List())\n!a.l.push(String("elem ", 1, ", long enough for the heap"))\n'+f(st)+'\n'+inner
            t=f(top); h=H
            if t.startswith('use '): h=t.split('\n')[0]+'\n'+h; t=''
            if 'num()' in body and 'fun num()' not in t: t+='fun num() -> Int\n  1\n\n'
            P[f'{kind}/{g}/{e}']=('no' if kind=='use' else 'any',h+t+'sub main()\n'+ind(body,2))
json.dump(P,open('klass.json','w')); print(len(P))
