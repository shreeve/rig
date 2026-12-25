# genread.py OUT [PART OF]: a part read out of a place through a view the place holds (`m[0].r[0]`, `k.r.len`), while a task, a write view, a closure or
# the call itself may change the place. PLACE x READ x CHANGER x SPOT. Every program says what CORE wants:
#   in      the read stands between the start of the change and its last use: refused. To read `m[0].r[0]` reads `r` out of `m` first (sentence 6: a place
#           with a write view in use is unusable; sentence 7: a task keeps its views until the wait)
#   after   the same read after the last use: accepted. This is the control of `in`
#   before  the same read before the change starts, its value or view kept or used up: accepted
#   kept    a view taken out before the change, used after it: accepted, as it views what the place's view viewed (sentence 7)
#   other   the read is of another place of the same type: accepted
#   sib     (objects) the change is of one field, the read of another: accepted
# Names: PLACE.READ.CHANGER.SPOT[.hot]; `hot`, with a task, reads 300,000 times while the task gives the place new values without end: what a compiler
# that lets it through turns into a read of freed memory. `list` prints the counts.
import sys,os,itertools,collections
PRE='''obj Kp
  r: []Int
  n: Int

obj Kk
  a: Kp
  k: Kp

obj Kt
  s: ?String

obj Kl
  l: ?List[Int]

obj Ko
  o: ([]Int)?

obj Kg[T: Copy]
  v: T

obj Kc
  l: List[Kp]

fun mk(x: ?List[Int]) -> Kp from x
  Kp(r: ?x[0..], n: x.len)

fun two(x: ?List[Int]) -> List[Kp] from x
  l: List[Kp] = List()
  !l.push(mk(x))
  !l.push(mk(x))
  l

fun plus(a: Int, b: Int) -> Int
  a + b

fun sum(x: []Int) -> Int
  n = 0
  for i in x
    n += i
  n

fun size(x: ?String) -> Int
  x.len

'''
# place: (type, a value of it viewing X, the path read, its view's kind)
P={'elem':('List[Kp]','two(?X)','{p}[0].r','s'),'elem_i':('List[Kp]','two(?X)','{p}[us.len - us.len].r','s'),'field':('Kp','mk(?X)','{p}.r','s'),'deep':('Kk','Kk(a: mk(?X), k: mk(?X))','{p}.k.r','s'),
 'inner':('Kc','Kc(l: two(?X))','{p}.l[0].r','s'),'gen':('Kg[Lend]','Kg(v: ?X[0..])','{p}.v','s'),'views':('List[Lend]','views(?X)','{p}[0]','s'),'arr':('[2]Kp','[mk(?X), mk(?X)]','{p}[0].r','s'),
 'list':('Kl','Kl(l: ?X)','{p}.l','l'),'text':('Kt','Kt(s: ?tX)','{p}.s','t'),'texts':('List[Kt]','kts(?tX)','{p}[0].s','t'),'opt':('Ko','Ko(o: ?X[0..])','{p}.o','o'),'opts':('List[Ko]','kos(?X)','{p}[0].o','o'),'map':('Map[Int, Kp]','maps(?X)','({p}.get(0) ?? return).r','s')}
MORE='''type Lend = []Int

fun views(x: ?List[Int]) -> List[Lend] from x
  l: List[Lend] = List()
  !l.push(?x[0..])
  l

fun kts(x: ?String) -> List[Kt] from x
  l: List[Kt] = List()
  !l.push(Kt(s: x))
  l

fun kos(x: ?List[Int]) -> List[Ko] from x
  l: List[Ko] = List()
  !l.push(Ko(o: ?x[0..]))
  l

fun maps(x: ?List[Int]) -> Map[Int, Kp] from x
  l: Map[Int, Kp] = Map()
  !l.put(0, mk(x))
  l

'''
# reads: lines with {v}, the path; the last line is what uses what was read (kept apart: `|`)
RS={'idx':'j += {v}[0]','idx_last':'j += {v}[{v}.len - 1]','len':'j += {v}.len','cond':'if {v}[0] == 1\n  j += 1','cond_len':'if {v}.len > 1 and us.len > 0\n  j += 1','else':'j += {v}[0] if us.len > 0 else 1','arg':'j += plus(us.len, {v}[0])','arg_slice':'j += sum(?{v}[0..])',
 'whole':'j += sum({v})','bind':'w = {v}\nj += w[0]','slice':'w = ?{v}[0..]\nj += w[0]','slice_1':'w = ?{v}[1..]\nj += w.len','loop':'for i in {v}\n  j += i','loop_slice':'for i in ?{v}[0..]\n  j += i','range':'for i in 0..{v}.len\n  j += i','while':'i = 0\nwhile i < {v}.len: i += 1\n  j += 1',
 'text':'z = String(`the {{{v}[0]}}`)\nj += z.len','elem':'w = ?{v}[0]\nj += w','neg':'j += -{v}[0]','ret':'j += (|?{p}| {v}[0])()','task':'t2 = sum(?{v}[0..])&\nj += >t2','deferred':'if us.len > 0\n  defer print({v}.len)\n  j += 1','plain':'j += {q}'}
RT={'len':'j += {v}.len','whole':'j += size({v})','bind':'w = {v}\nj += w.len','slice':'w = ?{v}[0..1]\nj += w.len','eq':'if {v} == "a"\n  j += 1','text':'z = String(`the {{{v}}}`)\nj += z.len','loop':'for c in {v}.chars()\n  j += c.len'}
RO={'as':'if {v} as q\n  j += q[0]','or':'j += ({v} ?? ?us[0..])[0]','is':'j += 1 if {v} != none','or_len':'j += ({v} ?? ?us[0..]).len','bind':'w = {v} ?? ?us[0..]\nj += w[0]'}
R={'s':RS,'t':RT,'o':RO,'l':{k:v for k,v in RS.items() if k not in('arg_slice','whole') }|{'arg_list':'j += sum(?{v}[0..])'}}
PLAIN={'elem':'{p}[0].n','field':'{p}.n','deep':'{p}.k.n','inner':'{p}.l[0].n','arr':'{p}[0].n'}
def ind(t,k=1): return ''.join('  '*k+l+'\n' for l in t.strip('\n').split('\n'))
def progs():
    for pn,(ty,mkv,path,kind) in P.items():
        val=lambda x: mkv.replace('?tX','?t'+x).replace('?X','?'+x)
        new=mkv.replace('?tX','x').replace('?X[0..]','?x[0..]').replace('?X','x'); xt='?String' if kind=='t' else '?List[Int]'; src=lambda x: ('?t' if kind=='t' else '?')+x
        fn=f'sub renew(p: !{ty}, x: {xt}) keeps x\n  p = {new}\n\nfun tell(p: !{ty}, x: {xt}, n: Int) -> Int keeps x\n  p = {new}\n  n\n\nfun told(n: Int, p: !{ty}, x: {xt}) -> Int keeps x\n  p = {new}\n  n\n\n'
        churn=f'sub churn(p: !{ty}, x: {xt}, go: *Cell[Int]) keeps x\n  while go.get() != 2\n    p = {new}\n    !go.set(1) if go.get() == 0\n\n'
        us=src('us')
        CH={'task':(f't = renew(!m, {us})&','>t'),'wview':('u = !m',f'renew(!u, {us})'),'closure':(f'f = |!m, {us}| renew(!m, {us[1:]})','f()'),'nested':(f'u = !m\nt = renew(!u, {us})&','>t'),'use_late':('u = !m',f'print(us.len)\nif us.len > 0\n  renew(!u, {us})')}
        if pn in('elem','elem_i','arr'): CH['part']=(f't = one(!m[1], {us})&','>t')
        if pn=='deep': CH['part']=(f't = one(!m.k, {us})&','>t')
        if pn=='inner': CH['part']=(f't = one(!m.l[0], {us})&','>t'); CH['part_list']=(f't = grow(!m.l, {us})&','>t')
        if pn in('elem','elem_i'): CH['push']=(f't = grow(!m, {us})&','>t')
        head=MORE+PRE+f'sub one(p: !Kp, x: ?List[Int]) keeps x\n  p.r = ?x[0..]\n\nsub grow(p: !List[Kp], x: ?List[Int]) keeps x\n  for _ in 0..300\n    !p.push(mk(x))\n\n'+fn
        top=ind(f'xs = List([1, 2])\nus = List([7, 8, 9])\ntxs = String("a text long enough ", "to live on the heap")\ntus = String("another ", "text for the heap")\nm: {ty} = {val("xs")}\no: {ty} = {val("xs")}\nj = '+('(%s ?? ?us[0..]).len' if kind=='o' else '%s.len')%path.format(p='o'))
        end=ind('print(j, xs.len, us.len, txs.len, tus.len)')
        def read(r,p):
            t=R[kind][r]
            if r=='plain': return t.replace('{q}',PLAIN[pn].format(p=p)) if pn in PLAIN else None
            return t.format(v=path.format(p=p),p=p)
        for r in R[kind]:
            a=read(r,'m')
            if a is None or pn=='map' and r in('ret','deferred'): continue
            if r=='ret' and pn=='elem_i': a=a.replace('|?m|','|?m, ?us|')
            o=read(r,'o').replace('|?o| o[us','|?o, ?us| o[us')
            for c,(st,us_) in CH.items():
                yield f'{pn}.{r}.{c}.in','reject',head+'sub main()\n'+top+ind(st)+ind(a)+ind(us_)+end
                yield f'{pn}.{r}.{c}.after','accept',head+'sub main()\n'+top+ind(st)+ind(us_)+ind(a)+end
                yield f'{pn}.{r}.{c}.before','accept',head+'sub main()\n'+top+ind(a)+ind(st)+ind(us_)+end
                yield f'{pn}.{r}.{c}.other','accept',head+'sub main()\n'+top+ind(st)+ind(o)+ind(us_)+end
            if r in('bind','slice'):      # the view was taken before the change: it views what the place's view viewed, not the place
                g,u2=a.split('\n')
                for c,(st,us_) in CH.items(): yield f'{pn}.{r}.{c}.kept','accept',head+'sub main()\n'+top+ind(g)+ind(st)+ind(us_)+ind(u2)+end
            if r in('deferred','task','text'): continue
            hot=lambda q:'for _ in 0..300000\n'+ind(q); hh='use std.time\n\n'+head+churn
            go=ind(f'go: *Cell[Int] = *Cell(0)\nt = churn(!m, {us}, +go)&\nwhile go.get() == 0\n  time.sleep(ms: 1) catch return'); stop=ind('!go.set(2)')
            yield f'{pn}.{r}.task.in.hot','reject',hh+'sub main()\n'+top+go+ind(hot(a))+stop+ind('>t')+end
            yield f'{pn}.{r}.task.after.hot','accept',hh+'sub main()\n'+top+go+stop+ind('>t')+ind(hot(a))+end
        # the call itself: its write view is there before the next argument is read; an argument read before it is a value of its own
        if kind in 'slt':
            v=path.format(p='m'); e=f'{v}.len'
            for n,x in {'len':e,'idx':f'{v}[0]'}.items():
                if kind=='t' and n=='idx': continue
                yield f'{pn}.{n}.call.in','reject',head+'sub main()\n'+top+ind(f'j += tell(!m, {us}, {x})')+end
                yield f'{pn}.{n}.call.after','accept',head+'sub main()\n'+top+ind(f'j += told({x}, !m, {us})')+end
        if kind in 'slt':     # the left side of a `+` is read before the wait on its right
            for n in ('len','idx'):
                if kind=='t' and n=='idx': continue
                e=path.format(p='m')+('.len' if n=='len' else '[0]')
                yield f'{pn}.{n}.sum.in','reject',head+'sub main()\n'+top+ind(f't = tell(!m, {us}, 1)&\nj += {e} + >t')+end
                yield f'{pn}.{n}.sum.after','accept',head+'sub main()\n'+top+ind(f't = tell(!m, {us}, 1)&\nj += >t + {e}')+end
        if pn=='deep':
            for r in R[kind]:
                if r=='plain' or r=='ret': continue
                a=R[kind][r].format(v='m.a.r',p='m'); yield f'{pn}.{r}.part.sib','accept',head+'sub main()\n'+top+ind(f't = one(!m.k, {us})&')+ind(a)+ind('>t')+end
if __name__=='__main__':
    L=list(progs()); assert len({n for n,_,_ in L})==len(L)
    if sys.argv[1]=='list': print(len(L),collections.Counter('hot' if n.endswith('.hot') else n.split('.')[3] for n,_,_ in L)); sys.exit()
    out=sys.argv[1]; i,k=(int(x) for x in (sys.argv[2:] or ['0','1'])); os.makedirs(out,exist_ok=True)
    for n,w,t in L[i::k]: open(f'{out}/{n}.rig','w').write(f'# want: {w}\n# forms: {n.split(".")[0]},{n.split(".")[1]},{n.split(".")[2]}\n{t}')
