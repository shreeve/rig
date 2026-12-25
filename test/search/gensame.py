# gensame.py OUT: programs in which an ownership operation's source and target are the same storage, or overlap.
# Grid: PLACE.VALUE.OP.VARIANT; wview.list.OP.VARIANT for a write view and its own name. Then hand.NAME from same-hand.txt. Each file says `# want: accept|reject` (from CORE, written before any run)
# and `# out: ...`, the values shown before and after. Every Loud value prints M when made and D when dropped: each must be dropped exactly once.
#
# What decides `want` (CORE):
#  move  s2, s5: `<x` moves a name; `<p.f` moves a field of an object a local owns (no `drop` body on the way) or takes an optional one, leaving none;
#        any other place that is not optional is refused; a field or element that copies takes no `<`; a parameter is not assigned.
#  store s6: the value first, then the place, then the old value is dropped. So `P = <P`, `P = f(<P)` are good, with one drop.
#  use   s2, s5: after `<x` with no store, x is unusable; an optional part is none.
#  view  2.5, 2.6: with a view of P in use across the operation: refused; with its last use before, or made after: good.
#  grow  2.5, 2.6: a value that holds a view of `src` keeps src read-only while it is used, and `P = <P` uses it, whoever reads it later.
#  swap  s4, s5: two places, neither holding the other; two elements of one collection are not two places; values that hold views are not swapped.
import sys,os,re
out=sys.argv[1]; os.makedirs(out,exist_ok=True); here=os.path.dirname(os.path.abspath(__file__))
PRE=open(here+'/same-pre.txt').read()
V={ # type, make, read lines, optional, copies, clone ok, shown
'loud':('Loud','mk({n})','print("S", {p}.name)',0,0,0),'str':('String','tx({n})','print("S", {p})',0,0,1),'list':('List[Int]','li({n})','print("S", {p}[0])',0,0,1),
'box':('^Loud','^mk({n})','print("S", {p}.name)',0,0,0),'hnd':('*Loud','*mk({n})','print("S", {p}.name)',0,0,1),
'oloud':('Loud?','mk({n})','if {q} as q|  print("S", q.name)|else|  print("S none")',1,0,0),'ostr':('String?','tx({n})','if {q} as q|  print("S", q)|else|  print("S none")',1,0,1),
'vw':('[]Int','?src[{n}..]','print("S", {p}[0])',0,1,0),'vo':('Vw','Vw(r: ?src[{n}..])','print("S", {p}.r[0])',0,1,0),'vopt':('([]Int)?','?src[{n}..]','if {q} as q|  print("S", q[0])|else|  print("S none")',1,1,0)}
# place: setup, P, Q (a second place), kind of move: own / opt (only an optional part) / no; root; may P be assigned; are P and Q two places
PL={'name':('x: T = A|y: T = B','x','y','own','x',1,1),'field':('o = In(f: A, g: B)','o.f','o.g','own','o',1,1),'nested':('o = Out(a: In(f: A, g: C), b: In(f: B, g: C))','o.a.f','o.b.f','own','o',1,1),
'wfield':('o = In(f: A, g: B)|w = !o','w.f','w.g','opt','w',1,1),'self':('','@f','@g','opt','@',1,1),'bfield':('b = ^In(f: A, g: B)','b.f','b.g','opt','b',1,1),'hfield':('h = *In(f: A, g: B)','h.f','h.g','no','h',0,1),
'elem':('xs: List[T] = List()|!xs.push(A)|!xs.push(B)','xs[0]','xs[1]','opt','xs',1,0),'arr':('a: [2]T = [A, B]','a[0]','a[1]','opt','a',1,0),
'ifield':('xs: List[In] = List()|!xs.push(In(f: A, g: B))|!xs.push(In(f: C, g: C))','xs[0].f','xs[0].g','opt','xs',1,0),'guard':('o = Gd(f: A, g: B)','o.f','o.g','opt','o',1,1),'param':('','o.f','o.g','own','o',0,1)}
OPS={ # lines; reads M (the moved source); shown after: 1 P's own, 2 Q's, 3 a new one; needs
'id':'P = M','paren':'P = (M)','pass':'P = gpass(M)','ifelse':'P = M if k > 0 else E','branch':'if k > 0|  P = M','loop':'for _ in 0..3|  P = M','catch':'P = gmay(M, k) catch E','opt':'P = gopt(M, k) ?? E',
'round':'t = M|P = <t','task':'t = gpass(M)&|P = >t','swapback':'P = swap(!P, E)','other':'P = MQ|Q = E','cross':'t = M|P = MQ|Q = <t','swap2':'swap(!P, !Q)','clone':'P = +P','bare':'P = P','selfswap':'swap(!P, !P)','swapmove':'_ = swap(!P, M)','both':'P = two(M, M)','nostore':'_ = M','rebuild':'R = NEW(f: M, g: MQ)','turned':'R = NEW(f: MQ, g: M)','spread':'R = In(..<R)'}
AFTER={'other':'2','cross':'2','swap2':'2','turned':'2','nostore':'none'}
N=0
def ind(ls,n): return [' '*n+l for l in ls]
def emit(name,pre,body,want,shown,why):
    global N; N+=1
    open(f'{out}/{name}.rig','w').write(f'# want: {want}\n# out: {shown}\n# why: {why}\n'+pre+body)
for pn,(setup,P,Q,mv,root,asg,twop) in PL.items():
    for vn,(T,mk,rd,isopt,cp,cl) in V.items():
        part=pn!='name'; can=mv=='own' or (mv=='opt' and isopt)
        for on,op in OPS.items():
            if cp and on in('swapback','swap2','selfswap','swapmove','clone'): continue        # values with views are never swapped: SPEC's own tests
            if on=='clone' and not cl: continue
            if on=='opt' and isopt: continue
            if on=='bare' and cp: continue                                                     # is `id` there
            if on in('rebuild','turned','spread') and pn not in('field','nested','wfield','bfield'): continue
            if on=='spread' and cp: continue
            if pn in('param','hfield') and on not in('id','pass','nostore','clone'): continue
            if on=='nostore' and cp and not isopt: continue
            bare=cp and part and not isopt                                                     # a part that copies takes no `<`
            r='o.a' if pn=='nested' else root
            q2='o.a.g' if pn=='nested' and on in('rebuild','turned') else Q
            f=lambda s:re.sub(r'\b(MQ|M|P|Q|R|E)\b',lambda m:{'M':P if bare else '<'+P,'MQ':q2 if bare else '<'+q2,'P':P,'Q':q2,'R':r,'E':mk.format(n=3)}[m[1]],s).replace('NEW','^In' if pn=='bfield' else 'In')
            moves=on not in('swapback','swap2','clone','bare','selfswap'); why='store'; want='accept'
            if moves and not (can or bare): want,why='reject','move: not a place `<` leaves done'
            if not asg and on!='nostore': want,why='reject','store: not assigned'
            if on=='nostore' and not(want=='reject'): want,why=('accept','take leaves none') if isopt and part and mv!='no' and pn!='param' else ('reject','use after a move')
            if on in('bare','selfswap'): want,why='reject','a bare owner is only read' if on=='bare' else 'swap: one place twice'
            if on=='swapmove': want,why='reject','moved while a write view of it is in use'
            if on=='both' and not bare: want,why='reject','moved twice' if not(part and isopt and can) else 'x'
            if on=='both' and part and isopt and can: want,why='accept','taken twice: the second is none'
            if on=='both' and vn=='vw' and pn=='name': want,why='reject','moved twice'
            if on=='swap2' and not twop: want,why='reject','swap: not two places'
            if on in('rebuild','turned') and pn in('wfield','bfield') and not can and not bare: want,why='reject','move'
            if on=='rebuild' or on=='turned': pass
            if on=='spread': want,why=('accept','spread') if pn in('field','nested') else ('any','spread')
            if cp and on=='loop' and part and isopt and asg and can: pass
            if want=='any': continue
            if pn=='self' and cp and 'E' in re.findall(r'\b\w+\b',op): continue                    # src is out of reach there
            A,B,C=(mk.format(n=i) for i in (1,2,3)); show=lambda p:[l for l in rd.format(p=p,q=p).split('|')]
            sh2=[l for l in rd.format(p='u',q='u').split('|')]; shw=[l for l in rd.format(p='u',q='!u').split('|')]; oplines=f(op).split('|')
            if on=='nostore' and not cp: oplines=[f'j = <{P}']+[l for l in rd.format(p='j',q='j').split('|')]
            if on=='nostore' and cp: oplines=[f'j = <{P}']+[l for l in rd.format(p='j',q='j').split('|')]
            aft='3' if pn=='nested' and on=='turned' else AFTER.get(on,'1')       # o.a.g holds the third value
            sh=['1']+(['1'] if on=='nostore' else [])+[aft]
            VAR={'plain':(show(P)+oplines+show(P),want,why,sh)}
            if want=='accept':
                if not cp:
                    VAR['held']=([f'u = ?{P}']+oplines+sh2,'reject','a read view of the place is in use across it',[])
                    VAR['wheld']=([f'u = !{P}']+oplines+shw,'reject','a write view of the place is in use across it',[])
                    VAR['before']=([f'u = ?{P}']+sh2+oplines+show(P),'accept','the view ended before it',sh)
                    VAR['after']=(show(P)+oplines+[f'u = ?{P}']+sh2+[f'v = !{P}']+[l.replace('u','v',1) if l.startswith('print("S", u') or l.startswith('if !u') else l for l in shw],'accept','views made after it',sh+[aft])
                    sub=lambda p,s:[l for l in rd.replace('print("S", ','print(' if s else 'print("S", ').format(p=p,q=p).split('|')]
                    if vn in('loud','box','hnd'): VAR['part']=([f'u = ?{P}.name']+oplines+['print(u)'],'reject','a view of a part of the place is in use across it',[])
                    if pn not in('name','self'): VAR['whole']=([f'u = ?{root}']+oplines+sub('u'+P[len(root):],0),'reject','a view of what holds the place is in use across it',[])
                    alone=twop and on not in('other','cross','swap2')+(() if pn=='nested' else ('rebuild','turned','spread'))      # nested: o.a is made anew, o.b.f is beside it
                    VAR['beside']=(show(P)+[f'u = ?{Q}']+oplines+sh2+show(P),'accept' if alone else 'reject','a view of the place beside it is in use across it: '+('a path of its own' if alone else 'not a path of its own, or touched'),sh[:-1]+['2',aft] if alone else [])
                elif pn!='param' and pn!='hfield':
                    g='more(!src)'
                    VAR['grown']=([g]+oplines+show(P),'reject','src changes while P, used by the store and later, views it',[])
                    VAR['grownend']=([g]+oplines,'reject','src changes while P, used by the store, views it',[])
                    VAR['later']=(show(P)+oplines+[g]+show(P),'reject','src changes while the new P views it',[])
                    VAR['done']=(show(P)+oplines+show(P)+[g,'print(src.len)'],'accept','P ended before src changes',sh)
                    if pn=='guard': VAR['done']=VAR['done'][:1]+('reject','the drop body of the object uses its views at the end',[])
                    if on=='nostore': VAR.pop('grownend')
                    if on=='nostore': VAR.pop('later'); VAR.pop('grown')
            pre=PRE.replace('TT',T)
            su=re.sub(r'\b([TABC])\b',lambda m:{'T':T,'A':A,'B':B,'C':C}[m[1]],setup).split('|') if setup else []
            for k,(b,w,y,s) in VAR.items():
                srcl=['src = List([0, 1, 2, 3])'] if cp else []
                kl=['k = 1','print(k)']; yl=[l.replace('"S", ','').replace('"S none"','"none"') for l in rd.format(p='y',q='y').split('|')] if pn=='name' else []   # y is read, so it is no unused name
                if pn=='self':
                    if cp and k in('grown','grownend','later','done'): continue                # src is out of reach there
                    text='obj Me\n  f: TT\n  g: TT\n\n  sub go(!@)\n'.replace('TT',T)+'\n'.join(ind(kl+b,4))+'\n\nsub main()\n'+'\n'.join(ind(srcl+[f'o = Me(f: {A}, g: {B})','!o.go()','print("end")'],2))+'\n'
                elif pn=='param':
                    text='sub go(o: In)\n'+'\n'.join(ind(kl+b,2))+'\n\nsub main()\n'+'\n'.join(ind(srcl+[f'go(In(f: {A}, g: {B}))','print("end")'],2))+'\n'
                else: text='sub main()\n'+'\n'.join(ind(srcl+kl+su+yl+b+['print("end")'],2))+'\n'
                emit(f'{pn}.{vn}.{on}.{k}',pre,text,w,' '.join(s),y)
# w: !List[Int], a write view, given to its own name: xs is unusable while w is used, and every form uses w
WO={'id':'w = <w','paren':'w = (<w)','pass':'w = ident(<w)','ifelse':'w = <w if k > 0 else !ys','branch':'if k > 0|  w = <w','loop':'for _ in 0..3|  w = <w','round':'t = <w|w = <t','pick':'w = pick(<w, !ys)','catch':'w = mayw(<w, k) catch !ys','opt':'w = optw(<w, k) ?? !ys','twice':'w = <w|w = <w'}
WPRE=PRE.replace('TT','Int')+"""fun ident(x: !List[Int]) -> !List[Int] from x
  <x

fun pick(x: !List[Int], y: !List[Int]) -> !List[Int] from x, y
  print(y.len)
  <x

fun mayw(x: !List[Int], k: Int) -> (!List[Int])! from x
  return Bad.no if k == 0
  <x

fun optw(x: !List[Int], k: Int) -> (!List[Int])? from x
  return none if k == 0
  <x

"""
for on,op in WO.items():
    o=op.split('|'); s=['k = 1','print(k)','xs = List([5, 6])','ys = List([7])','print(ys.len)','w = !xs']
    for vn,b,w,sh,y in [('done',o+['!w.push(1)','p = ?xs[0..]','print("S", p[0])','print("S", p.len)'],'accept','5 3','p is made after the last use of w'),
     ('viewed',['p = ?xs[0..]']+o+['!w.push(1)','print(p[0])'],'reject','','p views xs while w is used later'),('elem',['p = ?xs[0]']+o+['more(!w)','print(p)'],'reject','','p views xs while w is used later'),
     ('viewedend',['p = ?xs[0..]']+o+['print(p[0])'],'reject','','p views xs while the store uses w'),('read',['print(xs.len)']+o+['!w.push(1)'],'reject','','xs is read while w is used later'),
     ('readend',['print(xs.len)']+o,'reject','','xs is read while the store uses w'),('grown',['more(!xs)']+o+['!w.push(1)'],'reject','','xs changes while w is used later'),
     ('grownend',['more(!xs)']+o,'reject','','xs changes while the store uses w'),('second',['v = !xs']+o+['!v.push(1)','!w.push(1)'],'reject','','two write views of xs'),('later',o+['print(xs.len)','!w.push(1)'],'reject','','xs is read while the new w is used')]:
        emit(f'wview.list.{on}.{vn}',WPRE,'sub main()\n'+'\n'.join('  '+l for l in s+b+['print("end")'])+'\n',w,sh,y)
t=open(here+'/same-hand.txt').read() if os.path.exists(here+'/same-hand.txt') else ''
hp,*b=re.split(r'^=== (\w+) (accept|reject)(?: ([^\n]*?))?(?: # ([^\n]*))?\n',t,flags=re.M)
for i in range(0,len(b),5):
    n,w,o,y,c=b[i:i+5]; emit('hand.'+n,PRE.replace('TT','Int').replace('PAD','')+hp,'sub main()\n'+'\n'.join('  '+l if l else '' for l in c.strip('\n').split('\n'))+'\n',w,o or '',y or '')
print(N)
