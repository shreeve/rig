"""Ways to lose a running write loan (L) x ways to leave the function (E). 2026-12-24. All must be refused by the rule by the loan.
Only those that 0.7.10 accepts test the rule; the others are refused for something else."""
import json
src=open('klass.py').read(); ns={}
exec(src[:src.index("# name: (param type")],ns)
H=ns['H']+'''fun num() -> Int
  1

obj H
  t: Task[Int]

obj HO
  t: Task[Int]?

enum V
  one(t: Task[Int])
  two

fun id[T](x: T) -> T from x
  <x

fun wrap(t: Task[Int]) -> H from t
  H(t: <t)

fun unwrap(h: H) -> Task[Int] from h
  <h.t

sub into(l: !List[Task[Int]], t: Task[Int])
  !l.push(<t)

'''

L={ # leaves the running task in `t`
 'bind':'t = {C}',
 'join':'t = {C} if yes() else num()&',
 'join2':'t = num()& if yes() else {C}',
 'ifblock':'t = if yes()\n  {C}\nelse\n  num()&',
 'orelse':'o: Task[Int]? = none\nt = <o ?? {C}',
 'orelse2':'o: Task[Int]? = {C}\nt = <o ?? num()&',
 'optpat':'o: Task[Int]? = {C}\nt = num()&\nif <o as u\n  t = <u',
 'optouter':'o: Task[Int]? = none\nif yes()\n  o = {C}\nt = <o ?? num()&',
 'reassign':'t = num()&\nt = {C}',
 'twice':'t = {C}\nt = num()& if not yes()',
 'loop':'t = num()&\nfor i in 0..2\n  _ = i\n  if yes()\n    t = {C}\n    break',
 'loopcarry':'o: Task[Int]? = none\nfor i in 0..2\n  o = {C} if i == 1',
 'swap':'t = num()&\nu = {C}\nswap(!t, !u)\n<u',
 'swapval':'t = num()&\n_ = swap(!t, {C})',
 'field':'h = H(t: {C})\nt = <h.t',
 'fieldset':'h = H(t: num()&)\nh.t = {C}\nt = <h.t',
 'fieldopt':'h = HO(t: none)\nh.t = {C}\nt = <h.t ?? num()&',
 'list':'l: List[Task[Int]] = List()\n!l.push({C})\nt = !l.pop() ?? num()&',
 'listfn':'l: List[Task[Int]] = List()\ninto(!l, {C})\nt = !l.pop() ?? num()&',
 'listset':'l: List[Task[Int]] = List()\n!l.push(num()&)\nl[0] = {C}\nt = !l.pop() ?? num()&',
 'map':'m = Map[Int, Task[Int]]()\n_ = !m.put(1, {C})\nt = !m.remove(1) ?? num()&',
 'forlist':'l: List[Task[Int]] = List()\n!l.push({C})\nt = num()&\nfor u in <l\n  t = <u',
 'enum':'v = V.one({C})\nt = num()&\nmatch <v\n  .two => print(0)\n  .one(u) =>\n    t = <u',
 'id':'t = id({C})',
 'idopt':'o: Task[Int]? = {C}\nt = id(<o) ?? num()&',
 'wrap':'t = unwrap(wrap({C}))',
 'move3':'u = {C}\nw = <u\nt = <w',
 'new':'t = num()&\n<t\nnew t = {C}',
 'box':'b = ^{C}\nt = <b',
 'boxobj':'b = ^H(t: {C})\nh = <*b\nt = <h.t',
 'viewset':'t = num()&\nif true\n  w = !t\n  w = {C}',
 'viewlist':'l: List[Task[Int]] = List()\nif true\n  w = !l\n  !w.push({C})\nt = !l.pop() ?? num()&',
 'closset':'t = num()&\nk = |!t, !p|\n  t = {C}\nk()',
 'clospush':'l: List[Task[Int]] = List()\nk = |!l, !p| !l.push({C})\nk()\nt = !l.pop() ?? num()&',
 'closret':'k = |!p| {C}\nt = k()',
 'closoncemove':'u = {C}\nt = call(|<u| <u)',
 'deferset':'t = num()&\nif true\n  defer t = {C}\n  print("x")',
 'optview':'o: (!X)? = some(!p)\nt = opt(<o)&',
 'two':'u = {C}\nprint(>u)\nt = {C}',
}
E={ # (result, body end)
 'ret':('Task[Int]','return <t','print(>t)','t = start(!a)'),
 'last':('Task[Int]','<t','print(>t)','t = start(!a)'),
 'opt':('Task[Int]?','return <t','if <t as u\n  print(>u)','t = start(!a)'),
 'obj':('H','H(t: <t)','q = <h.t\nprint(>q)','h = start(!a)'),
 'enum':('V','V.one(<t)','match <v\n  .two => print(0)\n  .one(u) => print(>u)','v = start(!a)'),
 'listr':('List[Task[Int]]','r: List[Task[Int]] = List()\n!r.push(<t)\nr','print(l.len)','l = start(!a)'),
 'set':('Tasks[Int]','s = Tasks[Int]()\n!s.add(<t)\ns','q = >s\nprint(q.len)','s = start(!a)'),
 'multi':('(Int, Task[Int])','return 1, <t','print(>t)','_, t = start(!a)'),
 'nested':('Task[Int]','for i in 0..3\n  if i == 1\n    return <t\nnum()&','print(>t)','t = start(!a)'),
 'viaid':('Task[Int]','id(<t)','print(>t)','t = start(!a)'),
 'viatask':('Task[Int]','aw(<t)&','print(>t)','t = start(!a)'),
 'viawrap':('H','wrap(<t)','q = <h.t\nprint(>q)','h = start(!a)'),
}

def ind(s,n): return ''.join(' '*n+l+'\n' if l else '\n' for l in s.split('\n'))
X='fun aw(t: Task[Int]) -> Int\n  >t\n\nfun call(f: once ?fun() -> Task[Int]) -> Task[Int] from f\n  f()\n\n'
X+='''obj N: Mk
  x: X

  fun make(!@) -> Int
    @x.n

obj R: Mk
  x: X

  fun make(!@) -> ?X from @
    ?@x

sub ni(x: Int)
  print(x)

sub nr(x: ?X)
  print(x.n)

'''
I={'Z':('!X','wz','no'),'Q':('(!X)?','wq','no'),'N':('Int','ni','ctl'),'R':('?X','nr','ctl')}
F={'item':('p: M.Item','p','gen[M](<p, f)&'),'src':('p: !M','p','gen[M](!p.make(), f)&')}
P={}
for fk,(par,_,C) in F.items():
  for ik,(it,fn,want) in I.items():
    for l,b in L.items():
      if l=='optview': continue
      for e,(r,end,wait,st) in E.items():
        if l=='loopcarry':
            if e!='opt': continue
            end='o'
        given='m.make()' if fk=='item' else 'm'
        st2=st.replace('start(!a)',f'start[{ik}](!{given}, {fn})')
        look='print(m.x.n)\n' if want=='ctl' else 'r = ?m.x.s\nprint(r)\ntime.sleep(ms: 60) catch return\nprint(r)\n'
        P[f'{fk}-{ik}-{l}/{e}']=(want,H+X+f'fun start[M: Mk]({par}, f: sub(M.Item)) -> {r} from p\n'+ind(b.replace('{C}',C).replace('|!p','|<p' if fk=='item' else '|!p').replace(', !p|',', <p|' if fk=='item' else ', !p|')+'\n'+end,2)+f'\nsub main()\n  m = {ik}(x: X(s: String("text ", 1, ", long enough for the heap"), n: 1, l: List()))\n'+ind(st2+'\n'+look+wait,2))
json.dump(P,open('lossi.json','w')); print(len(P))
