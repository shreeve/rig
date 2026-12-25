# genkloop.py OUT N SEED [FAMILY]: the SEEDth N programs of a list, in a fixed random order, that genkeep.py leaves out. `genkloop.py count` prints how many.
# hand: a List behind a counted handle walked by `for q in ?h` (and `!h`, which CORE refuses), changed or left at four spots
# task: a second task that reads or changes a List while a loop walks it; the wait before, in, or after the loop; elements given to tasks
# two:  generic bodies with two element types, alike or not, which store and give values of both
# Every program says what CORE wants of it, by what each name views at the spot of the change (sentences 5 to 7), so each change is also its own control.
import sys,os,random,itertools
here=os.path.dirname(os.path.abspath(__file__)); PRE=open(here+'/loop-pre.txt').read(); ALL=[]
def ind(t,k): return ''.join('  '*k+l+'\n' for l in t.split('\n') if l.strip())
def put(name,want,body,use=''): ALL.append((name,want,(f'use {use}\n\n' if use else '')+PRE+'sub main()\n'+ind(body,1)))
L0='xs = List([1, 2])\nys = List([5, 6])\nus = List([7, 8])\n'; END='\nprint(xs.len, ys.len, us.len)'
# ---- hand
WHERE={'name':('h = *two(?xs)','h'),'field':('o = Sh(l: *two(?xs), m: List(), n: List())\nprint(o.m.len, o.n.len)','o.l'),'elem':('hs: List[*List[Kp]] = List()\n!hs.push(*two(?xs))','hs[0]')}
KIND={'none':('','','print(1)',{},{}),
 'copy':('w = ?ys[0..]','w = q.r','print(w[0])',{1:{'ys'},2:{'xs'},3:{'xs','ys'}},0),
 'view':('z = mk(?ys)\nw = ?z','w = ?q','print(w.r[0])',{1:{'ys'},2:{'h','xs'},3:{'h','xs','ys'}},0),
 'list':('w: List[[]Int] = List()\n!w.push(?ys[0..])','!w.push(q.r)','print(w[0][0])',{1:{'ys'},2:{'xs','ys'},3:{'xs','ys'}},0)}
CH={'xs':('more(!xs)','xs'),'ys':('more(!ys)','ys'),'us':('more(!us)','us'),'point':('{h} = *two(?us)','h'),'other':('g = *two(?us)','g'),'drop':('<{h}','h')}
LOOPS={'read':'for q in ?{h}\n','bare':'for q in {h}\n','index':'for i, q in ?{h}\n  print(i)\n','nest':'for q0 in ?{h}\n  print(q0.r[0])\n  for q in ?{h}\n'}
for (wn,(mk,h)),(kn,(ini,st,use,live,_)),(cn,(ch,pl)),(ln,lp),slot,cond in itertools.product(WHERE.items(),KIND.items(),CH.items(),LOOPS.items(),(1,2,3,4),('','if')):
    if cn=='drop' and(wn!='name' or slot in(1,2)): continue
    v={1:{'xs'},2:{'h','xs'}}.get(slot,set())|live.get(slot,set()) if live else {1:{'xs'},2:{'h','xs'}}.get(slot,set())
    want='reject' if pl in v else 'accept'
    c=ch.format(h=h); c=f'if xs.len > 0\n  {c}' if cond else c
    d=2 if ln=='nest' else 1
    s={i:(c if i==slot else '') for i in (1,2,3,4)}
    g='g = +'+h+'\nprint(g.len)' if cn=='other' else ''
    ge='print(g.len)' if cn=='other' else ''
    body=L0+mk+'\n'+ini+'\n'+g+'\n'+s[1]+'\n'+lp.format(h=h)+ind((st or 'print(q.r[0])')+'\n'+s[2],d)+s[3]+'\n'+use+'\n'+s[4]+'\n'+ge+END
    put(f'hand_{wn}_{kn}_{cn}_{ln}_{slot}{cond}',want,body)
for wn,(mk,h) in WHERE.items():
    for n,t in {'write':f'for q in !{h}\n  put(!q, ?ys)','take':f'for q in <{h}\n  print(q.r[0])','push':f'for q in ?{h}\n  print(q.r[0])\n!{h}.push(mk(?ys))','elem':f'for i in 0..{h}.len\n  {h}[i] = mk(?ys)'}.items(): put(f'hand_{wn}_no_{n}','reject',L0+mk+'\n'+t+END)
put('hand_cell_index','accept','c = *Cell[List[Int]](List([1, 2]))\nfor i in 0..c.len\n  print(c[i])\n  !c.push(1) if c.len < 6\nprint(c.len)')
put('hand_cell_walk','reject','c = *Cell[List[Int]](List([1, 2]))\nfor q in ?c\n  print(q)\n  !c.push(1)\nprint(c.len)')
# ---- task
PL={'l':'l','m':'m','fm':'o.m','fn':'o.n'}
TASK={'walk':('walk(?{p})&','r'),'long':('longer(!{p}, ?us)&','w'),'all':('all(!{p}, ?us)&','w'),'one':('one(?{p}[0])&','r'),'put':('put(!{p}[1], ?us)&','w')}
WALK={'read':('for q in ?{p}\n  print(q.r[0])\n','r'),'write':('for q in !{p}\n  put(!q, ?ys)\n','w'),'index':('for i in 0..2\n  print({p}[i].r[0])\n','r'),'par':('par.each(!{p}, |q| print(q.r.len))\n','w'),'while':('i = 0\nwhile i < {p}.len: i += 1\n  print({p}[0].r[0])\n  break if i > 3\n','r')}
D=L0+'l = two(?xs)\nm = two(?xs)\no = Sh(l: *two(?xs), m: two(?xs), n: two(?xs))\nprint(l.len, m.len, o.l.len, o.m.len, o.n.len)\n'
for (tn,(tk,tm)),(wn,(wk,wm)),(a,p),(b,r),at in itertools.product(TASK.items(),WALK.items(),PL.items(),PL.items(),('before','after','inside','late')):
    hit=a==b and 'w' in tm+wm; t=tk.format(p=p); w=wk.format(p=r); res='print(>t)' if tm=='r' else '>t'; use='std.par' if wn=='par' else ''
    if at=='before': body=D+f't = {t}\n{res}\n{w}'; want='accept'
    elif at=='after': body=D+f't = {t}\n{w}{res}\n'; want='reject' if hit else 'accept'
    elif at=='late': body=D+f't = {t}\n{w}{res}\nmore(!us)\n'; want='reject' if hit else 'accept'
    else:
        if wn in('par','while'): continue
        body=D+w+ind(f't = {t}\n{res}',1); want='reject' if hit and wn!='index' else 'accept'
    put(f'task_{tn}_{wn}_{a}_{b}_{at}',want,body+f'print({p}.len)' + END if at!='late' else body+END,use)
E5={'given':('for q in !l\n  t = put(!q, ?us)&\n  >t\nprint(l[0].r[0])\nmore(!us)','accept'),'given_kept':('for q in !l\n  t = put(!q, ?us)&\n  >t\nmore(!us)\nprint(l[0].r[0])','reject'),
 'given_running':('for q in !l\n  t = put(!q, ?us)&\n  print(us.len)\n  more(!us)\n  >t','reject'),'elem_twice':('for q in !l\n  t = put(!q, ?us)&\n  print(q.r[0])\n  >t','reject'),'elem_read_twice':('for q in ?l\n  t = one(?q)&\n  print(q.r[0])\n  print(>t)','accept'),
 'whole_beside':('for q in !l\n  t = put(!q, ?us)&\n  print(l.len)\n  >t','reject'),'set':('ts = Tasks[Int]()\nfor q in ?l\n  !ts.add(one(?q)&)\nprint((>ts).len)\nlonger(!l, ?us)','accept'),'set_running':('ts = Tasks[Int]()\nfor q in ?l\n  !ts.add(one(?q)&)\nlonger(!l, ?us)\nprint((>ts).len)','reject'),
 'set_source':('ts = Tasks[Int]()\nfor q in ?l\n  !ts.add(one(?q)&)\nmore(!xs)\nprint((>ts).len)','reject'),'set_write':('ts = Tasks[Void]()\nfor q in !l\n  !ts.add(put(!q, ?us)&)\n>ts','reject'),
 'hand_both':('h = *two(?xs)\nt = walk(?h)&\nfor q in ?h\n  print(q.r[0])\nprint(>t)\nmore(!ys)','accept'),'hand_point':('h = *two(?xs)\nt = walk(?h)&\nh = *two(?ys)\nprint(>t, h.len)','reject'),'hand_given':('h = *two(?xs)\nt = walkh(+h)&\nh = *two(?ys)\nprint(>t, h.len)\nmore(!xs)','accept'),
 'hand_given_source':('h = *two(?xs)\nt = walkh(+h)&\nh = *two(?ys)\nmore(!xs)\nprint(>t, h.len)','reject'),'hand_in_loop':('h = *two(?xs)\nfor q in ?h\n  t = walkh(+h)&\n  print(q.r[0], >t)\nmore(!xs)','accept'),'hand_in_loop_source':('h = *two(?xs)\nfor q in ?h\n  t = walkh(+h)&\n  more(!xs)\n  print(q.r[0], >t)','reject'),
 'cell_beside':('c = *Cell[List[Int]](List([1, 2]))\nt = push3(+c)&\nfor i in 0..c.len\n  print(c[i])\n  !c.push(1) if c.len < 6\n>t\nprint(c.len)','accept')}
for n,(t,w) in E5.items():
    put(f'task_x_{n}',w,D+t+END)
# ---- two
def src(k): return {'a':('?xs[0..]','[]Int','xs','more(!xs)','print({w}[0])'),'b':('?ys[0..]','[]Int','ys','more(!ys)','print({w}[0])'),'s':('?s','?String','s','long(!s)','print({w}.len)'),'l':('?ys','?List[Int]','ys','more(!ys)','print({w}.len)')}[k]
def ops(A,B):  # name: (text, the A it leaves, the B it leaves): each a value that holds views of what its type could hold
    (ea,ta,*_),(eb,tb,*_)=A,B; al=f'aa: List[{ta}] = List()\n!aa.push({ea})\nbb: List[{tb}] = List()\n!bb.push({eb})\n'; z=f'aa: List[{ta}] = List()\n!aa.push(A0)\nbb: List[{tb}] = List()\n!bb.push(B0)\n'
    return {'pick':(al+'§w = pick(?aa[0..], ?bb[0..])',),'field':(f'tw = Tw(a: {ea}, b: {eb})\n§w = tw.a',),'flip':(f'tw = flip(Tw(a: {ea}, b: {eb}))\n§w = tw.b',),'flip2':(f'tw = flip(flip(Tw(a: {ea}, b: {eb})))\n§w = tw.a',),
     'fill':(f'tl: List[Tw[{ta}, {tb}]] = List()\n!tl.push(Tw(a: A0, b: B0))\n§fill(!tl, {ea}, {eb})\nw = tl[0].a',),'fill2':(z+f'§fill2(!aa, !bb, {ea}, {eb})\nprint(bb.len)\nw = aa[0]',),
     'meth':(f'ls: Ls[{ta}, {tb}] = Ls(aa: List(), bb: List())\n!ls.aa.push(A0)\n!ls.bb.push(B0)\n§!ls.filla({ea})\n!ls.fillb({eb})\nw = ls.aa[0]',),
     'loop':(f'tl: List[Tw[{ta}, {tb}]] = List()\n!tl.push(Tw(a: A0, b: B0))\nfor q in !tl\n  q.a = {ea}\n  !q.setb({eb})\nw = tl[0].a',),
     'conv':(al+f'§w = conv(?bb[0..], |+aa0, y| pick2(aa0, y), aa0)',),
     'map':(f'mp: Map[Int, Tw[{ta}, {tb}]] = Map()\n!mp.put(1, Tw(a: {ea}, b: {eb}))\nw = A0\nfor _, v in ?mp\n  w = v.a',),
     'key':(f'mp: Map[{tb}, {ta}] = Map()\n!mp.put({eb}, {ea})\nw = A0\nfor k, v in ?mp\n  print(k.len)\n  w = v',)}
ZERO={'[]Int':'?us[0..]','?String':'?s0','?List[Int]':'?us'}
for (x,y),fl,ch,when in itertools.product((('a','b'),('a','s'),('s','a'),('l','a'),('s','l'),('l','s')),('','if','for'),('A','B'),('use','after')):
    A,B=src(x),src(y)
    for n,(t,) in ops(A,B).items():
        if n=='key' and y!='s': continue
        if n=='conv' and x in 'ls': continue
        if n=='conv': t=f'aa0 = {A[0]}\n'+t
        S=A if ch=='A' else B; same=A[1]==B[1]
        if fl and '§' not in t: continue
        u=t
        if fl:
            i=t.index('§'); head,rest=t[:i],t[i+1:]
            if rest.startswith('w = '): head+='w = A0\n'; first,_,tail=rest.partition('\n')
            else: first,_,tail=rest.partition('\n')
            u=head+('if xs.len > 0\n  ' if fl=='if' else 'for _ in 0..2\n  ')+first+'\n'+tail
        u=u.replace('§','').replace('A0',ZERO[A[1]]).replace('B0',ZERO[B[1]])
        want='accept' if when=='after' else 'reject' if ch=='A' or same else 'accept'
        if when=='use' and ch=='B' and not same: nm='free'
        else: nm=when
        # no expectation: a store through `q` of `for q in !tl` (the compiler refuses it for now, a known limit); a List's view beside a slice, where
        # CORE counts places and both could be the same one; a closure whose result's type can't hold what it is given
        if n=='loop' or {x,y}=={'l','a'} and nm=='free' or n=='conv' and x!=y and {x,y}!={'a','b'}: want='any'
        body='xs = List([1, 2])\nys = List([5, 6])\nus = List([7, 8])\ns = String("a text long enough ", "to live on the heap")\ns0 = String("another ", "text for the heap")\n'+u+'\n'+(S[3]+'\n' if when=='use' else '')+A[4].format(w='w')+'\n'+(S[3]+'\n' if when=='after' else '')+'print(xs.len, ys.len, us.len, s.len, s0.len)'
        put(f'two_{n}_{x}{y}_{fl}_{ch}_{nm}',want,body)
if __name__=='__main__':
    if sys.argv[1]=='count':
        import collections; print(len(ALL),collections.Counter((n.split('_')[0],w) for n,w,_ in ALL)); sys.exit()
    out,n,seed=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]); os.makedirs(out,exist_ok=True)
    A=[x for x in ALL if len(sys.argv)<5 or x[0].startswith(sys.argv[4])]; random.Random(5).shuffle(A)
    for name,want,t in A[(seed-1)*n:seed*n]:
        f='_'.join(name.split('_')[:3]) if name[:4]!='task' else '_'.join(name.split('_')[:3]+name.split('_')[-1:]); open(f'{out}/{name}.rig','w').write(f'# want: {want}\n# forms: {f}\n{t}')
