# gensame2.py OUT: the shapes of gensame.py (an operation's source and target the same storage) in generic bodies, in the state of an actor, in the
# slots of a Table. gen.PLACE.VALUE.OP.VARIANT, act..., tab..., and hand.NAME from same-hand2.txt. Heads as there: want (from CORE), out, why.
#
# What decides `want`, besides the rules at the top of gensame.py:
#  generic   SPEC 18's bounds aside, a body is held to the rules for a T that may own (2.1, 2.2, 5): a bare T is only read; `<` moves a name and a field
#            of an object a local owns; elsewhere only an optional part (`T?`) is taken. A T that is a view keeps, through the result, what the
#            arguments view (2.7): so the caller may not change `src`, nor `sr3`, which only the third argument views, while it uses the result.
#  actor     its methods run as any `!@` method does (5): only optional parts of the state are taken; the state holds no view (SPEC, Actors).
#  Table     a slot is a place as a List's element is (5, "Tables"); an element's optional is taken, nothing else moves; the slots are one place;
#            `!t.push(x)` makes a write view of t, a read view until the call starts (6); no clone; T has a default.
import sys,os,re
out=sys.argv[1]; os.makedirs(out,exist_ok=True); here=os.path.dirname(os.path.abspath(__file__))
LOUD='''error Bad
  no

obj Loud
  name: String

  drop(!@)
    print("D", @name)

obj Vw
  r: []Int

fun mk(n: Int) -> Loud
  s = tx(n)
  print("M", s)
  Loud(name: <s)

fun tx(n: Int) -> String
  s = String()
  !s.append("1") if n == 1
  !s.append("2") if n == 2
  !s.append("3") if n > 2
  s

fun li(n: Int) -> List[Int]
  List([n, 0])

fun gpass[T](x: T) -> T
  <x

fun gmay[T](x: T, k: Int) -> T!
  return Bad.no if k == 0
  <x

fun gopt[T](x: T, k: Int) -> T?
  return none if k == 0
  <x

fun two[T](x: T, y: T) -> T
  print("two")
  <x

fun peek[T](x: ?T) -> Int
  7

sub more(x: !List[Int])
  for i in 0..200
    !x.push(i)

'''
GOBJ='''obj In[T]
  f: PT
  g: PT

obj Out[T]
  a: In[T]
  b: In[T]

'''
V={'loud':('mk({n})','print("S", {p}.name)',0,0),'str':('tx({n})','print("S", {p})',0,1),'list':('li({n})','print("S", {p}[0])',0,1),'hnd':('*mk({n})','print("S", {p}.name)',0,1),
'vw':('?src[{n}..]','print("S", {p}[0])',1,0),'vo':('Vw(r: ?src[{n}..])','print("S", {p}.r[0])',1,0)}
OPT={'loud':'q.name','str':'q','list':'q[0]','hnd':'q.name','vw':'q[0]','vo':'q.r[0]'}
def shown(vn,p,opt,lab='"S", '): return [f'if {p} as q',f'  print({lab}{OPT[vn]})','else',f'  print({lab.replace(chr(34)+", ",chr(32))}none")' if lab else '  print("none")'] if opt else [V[vn][1].format(p=p).replace('"S", ',lab)]
OPS={'id':'P = <P','paren':'P = (<P)','pass':'P = gpass(<P)','ifelse':'P = <P if k > 0 else E','branch':'if k > 0|  P = <P','loop':'for _ in 0..3|  P = <P','catch':'P = gmay(<P, k) catch E','round':'m = <P|P = <m','task':'m = gpass(<P)&|P = >m',
'swapback':'P = swap(!P, E)','swapout':'m = swap(!P, E)|P = <m','other':'P = <Q|Q = E','cross':'m = <P|P = <Q|Q = <m','swap2':'swap(!P, !Q)','bare':'P = P','selfswap':'swap(!P, !P)','swapmove':'_ = swap(!P, <P)','both':'P = two(<P, <P)','nostore':'j = <P|_ = <j',
'rebuild':'R = NEW(f: <P, g: <Q)','turned':'R = NEW(f: <Q, g: <P)','spread':'R = NEW(..<R)'}
AFT={'other':('2','3'),'cross':('2','1'),'swap2':('2','1'),'turned':('2','1'),'nostore':('none','2')}
N=0
def ind(ls,n): return [' '*n+l for l in ls]
OUT=set(); TWIN={}
def emit(name,text,want,sh,why,says='',twin='',swaps=0):      # a line that ends in § is where the refusal must stand (judgesame.py: reason)
    if swaps: OUT.add(name); return      # values with views are never swapped: SPEC's own tests
    if twin: TWIN[name]=twin
    global N; N+=1; at=[str(i+(7 if says else 4)) for i,l in enumerate(text.split('\n')) if l.endswith('§')]
    open(f'{out}/{name}.rig','w').write(f'# want: {want}\n# out: {" ".join(sh)}\n# why: {why}\n'+(f'# line: {" ".join(at)}\n# says: {says}\n# twin: {twin}\n' if says else '')+text.replace('§',''))
def sub(op,P,Q,R,E,NEW): return re.sub(r'\b(P|Q|R|E|NEW)\b',lambda m:{'P':P,'Q':Q,'R':R,'E':E,'NEW':NEW}[m[1]],op).split('|')
def judge(on,own,opt,part,twop,cp,whole):
    """want, why. own: `<P` moves a field or name; opt: P is an optional part or name; part: not a name; whole: how `R = ...` stands"""
    can=own or (opt and part); moves=on not in('swapback','swapout','swap2','bare','selfswap')
    if on=='bare': return 'reject','2.1: a bare T is only read'
    if on=='selfswap': return 'reject','swap: one place twice'
    if on=='swapmove': return 'reject','moved while a write view of it is in use'
    if on=='swap2' and not twop: return 'reject','swap: elements of one collection are not two places'
    if moves and not can: return 'reject','5: not a place `<` leaves done'
    if on=='both' and not(opt and part): return 'reject','moved twice'
    if on=='nostore' and not(opt and part): return 'reject','used after a move'
    return 'accept','6: the value first, then the store'
def variants(P,Q,root,o,want,on,twop,name,elem,peek='print(peek(u))'):
    """lines before the op, the op, after it; want; why"""
    r=[('plain',[],o,[],want,None)]
    if want!='accept': return r
    r+=[('held',[f'u = ?{P}'],o,[peek],'reject','2.5: a read view of the place is in use across it'),('wheld',[f'u = !{P}'],o,[peek],'reject','2.5: a write view of the place is in use across it'),
        ('before',[f'u = ?{P}',peek],o,[],'accept','2.6: the view ended before it'),('after',[],o,[f'u = ?{P}',peek,f'v = !{P}',peek.replace('u','v') if peek=='print(u)' else 'print(peek(v))'],'accept','views made after it')]
    if root: r.append(('whole',[f'u = ?{root}'],o,[peek],'reject','2.5: a view of what holds the place is in use across it'))
    alone=not elem and on not in('other','cross','swap2','rebuild','turned','spread')
    r.append(('beside',[f'u = ?{Q}'],o,[peek],'accept' if alone else 'reject','5: a path of its own' if alone else '2.5: a view of what it touches is in use across it'))
    return r
# --- generic bodies: go() has the shape; main makes the values and shows what comes back
GP={ # place: signature, setup in go, P, Q, root, own, return lines, main's call lines, P and Q in main, elements
'name':('fun go[T](a: PT, b: PT, c: PT, k: Int) -> (PT, PT)',['x = <a','y = <b'],'x','y','',1,['return <x, <y'],['x, y = go(A, B, C, 1)'],'x','y',0),
'field':('fun go[T](a: PT, b: PT, c: PT, k: Int) -> In[T]',['o = In[T](f: <a, g: <b)'],'o.f','o.g','o',1,['o'],['o = go(A, B, C, 1)'],'o.f','o.g',0),
'nested':('fun go[T](o0: Out[T], c: PT, k: Int) -> Out[T]',['o = <o0'],'o.a.f','o.b.f','o',1,['o'],['o = go(Out(a: In(f: A, g: C), b: In(f: B, g: C)), C, 1)'],'o.a.f','o.b.f',0),
'box':('fun go[T](a: PT, b: PT, c: PT, k: Int) -> ^In[T]',['o = ^In[T](f: <a, g: <b)'],'o.f','o.g','o',0,['o'],['o = go(A, B, C, 1)'],'o.f','o.g',0),
'wfield':('sub go[T](o: !In[T], c: PT, k: Int)',[],'o.f','o.g','o',0,[],['o = In(f: A, g: B)','go(!o, C, 1)'],'o.f','o.g',0),
'self':('obj Me[T]\n  f: PT\n  g: PT\n\n  sub go(!@, c: PT, k: Int)',[],'@f','@g','',0,[],['o = Me(f: A, g: B)','!o.go(C, 1)'],'o.f','o.g',0),
'elem':('fun go[T](a: PT, b: PT, c: PT, k: Int) -> List[PT]',['xs: List[PT] = List()','!xs.push(<a)','!xs.push(<b)'],'xs[0]','xs[1]','xs',0,['xs'],['o = go(A, B, C, 1)'],'o[0]','o[1]',1),
'ifield':('sub go[T](xs: !List[In[T]], c: PT, k: Int)',[],'xs[0].f','xs[0].g','xs',0,[],['o: List[In[TT]] = List()','!o.push(In(f: A, g: B))','go(!o, C, 1)'],'o[0].f','o[0].g',2)}
TYP={'loud':'Loud','str':'String','list':'List[Int]','hnd':'*Loud','vw':'[]Int','vo':'Vw'}
for pn,(sig,setup,P,Q,root,own,ret,call,p,q,elem) in GP.items():
    for vn,(make,rd,cp,cl) in V.items():
        for opt in (0,1):
            PT='T?' if opt else 'T'; MT=TYP[vn]+'?' if not cp or vn=='vo' else '([]Int)?'
            full=vn in('loud','vw')
            for on,op in OPS.items():
                if on in('rebuild','turned','spread') and pn not in('field','nested','box'): continue
                if on=='spread' and pn=='box': continue
                want,why=judge(on,own,opt,pn!='name',not elem,cp,0); NEW='^In[T]' if pn=='box' else 'In[T]'; R='o.a' if pn=='nested' else root
                q2='o.a.g' if pn=='nested' and on in('rebuild','turned') else Q
                o=sub(op,P,q2,R,'<c',NEW); uses_c='<c' in ' '.join(o)
                a1,a2=AFT.get(on,('1','2'))
                if pn=='nested' and on=='turned': a1,a2='3','2'
                if on=='both': a1='1'
                for var,pre,ol,post,w,y in variants(P,Q,root,o,want,on,not elem,0,elem):
                    if var not in('plain',) and not full: continue
                    if pn=='nested' and on in('rebuild','turned','spread') and var=='beside': w,y='accept','5: o.a is made anew, the view is of o.b.f'
                    body=['print(k)']+([] if uses_c else ['_ = <c'])+setup+pre+ol+post+ret
                    s=sig.replace('PT',PT); n=4 if pn=='self' else 2
                    A,B,C=(make.format(n=i) for i in (1,2,3))
                    mainl=(['src = List([0, 1, 2, 3, 4])'] if cp else [])
                    if opt: A,B,C=(f'som({x})' for x in (A,B,C))
                    mc=[re.sub(r'\b(A|B|C|TT)\b',lambda m:{'A':A,'B':B,'C':C,'TT':TYP[vn]}[m[1]],l) for l in call]
                    text=LOUD+('fun som[T](x: T) -> T?\n  <x\n\n' if opt else '')+GOBJ.replace('PT',PT)+s+'\n'+'\n'.join(ind([l.replace('PT',PT) for l in body],n))+'\n\nsub main()\n'
                    sh=shown(vn,p,opt)+shown(vn,q,opt)
                    emit(f'gen.{pn}.{vn}{"o" if opt else ""}.{on}.{var}',text+'\n'.join(ind(mainl+mc+sh+['print("end")'],2))+'\n',w,[a1,a2] if w=='accept' else [],y or why,swaps=w=='accept' and cp and ('swap(' in ' '.join(o) or var=='after'))
                    if cp and var=='plain' and w=='accept':
                        emit(f'gen.{pn}.{vn}{"o" if opt else ""}.{on}.later',text+'\n'.join(ind(mainl+mc+['more(!src)']+sh+['print("end")'],2))+'\n','reject',[],'2.7: the result views src, which changes before its last use')
                        emit(f'gen.{pn}.{vn}{"o" if opt else ""}.{on}.done',text+'\n'.join(ind(mainl+mc+sh+['more(!src)','print("end")'],2))+'\n','accept',[a1,a2],'2.6: the result ended before src changes')
                        c3=[l.replace(C,C.replace('src','sr3')) for l in mc]
                        emit(f'gen.{pn}.{vn}{"o" if opt else ""}.{on}.later3',text+'\n'.join(ind(mainl+['sr3 = List([0, 1, 2, 3, 4])']+c3+['more(!sr3)']+sh+['print("end")'],2))+'\n','reject',[],'2.7: the result, or what is written, may view what the third argument views')
# --- the same, an element stored by `_ = swap(!P, <m7)`: `xs[0] = <x` is refused in a generic body whatever is in use ("copies a `T`"), which proves
# nothing about the view. Each must-refuse has a twin that differs only in what `u` views: another list. The refusal must stand on the shape's lines.
sig,setup,P,Q,root,own,ret,call,p,q,elem=GP['elem']
for vn in('loud','vw','str','vo'):
    make,rd,cp,cl=V[vn]
    for opt in (0,1):
        PT='T?' if opt else 'T'
        for on,op in OPS.items():
            if on in('rebuild','turned','spread') or judge(on,own,opt,1,0,cp,0)[0]!='accept': continue
            o=sub(op,P,Q,root,'<c',''); uses_c='<c' in ' '.join(o); a1,a2=AFT.get(on,('1','2')); a1='1' if on=='both' else a1; ol=[]
            for l in o:
                m=re.match(r'( *)(xs\[\d\]) = (.*)',l); ol+=[f'{m[1]}m7 = {m[3]}§',f'{m[1]}_ = swap(!{m[2]}, <m7)§'] if m else [l+'§']
            A,B,C=(make.format(n=i) for i in (1,2,3)); A,B,C=(f'som({x})' for x in (A,B,C)) if opt else (A,B,C)
            mc=[re.sub(r'\b(A|B|C)\b',lambda m:{'A':A,'B':B,'C':C}[m[1]],l) for l in call]; sh=shown(vn,p,opt)+shown(vn,q,opt)
            def one(var,u,w,y,twin=''):
                body=['print(k)','ys = List([4, 5])','print(ys[0])']+([] if uses_c else ['_ = <c'])+setup+u+ol+(['print(peek(u))'] if u else [])+ret
                text=LOUD+('fun som[T](x: T) -> T?\n  <x\n\n' if opt else '')+sig.replace('PT',PT)+'\n'+'\n'.join(ind([l.replace('PT',PT) for l in body],2))+'\n\nsub main()\n'+'\n'.join(ind((['src = List([0, 1, 2, 3, 4])'] if cp else [])+mc+sh+['print("end")'],2))+'\n'
                emit(f'gen.elems.{vn}{"o" if opt else ""}.{on}.{var}',text,w,[a1,a2] if w=='accept' else [],y,r'cannot .* while a (read|write) view of .* is still in use' if twin else '',f'gen.elems.{vn}{"o" if opt else ""}.{on}.{twin}' if twin else '',w=='accept' and cp)
            one('plain',[],'accept','6: the value first, then the store')
            for var,u,z in(('held',f'?{P}','?ys[0]'),('wheld',f'!{P}','!ys[0]'),('whole','?xs','?ys'),('beside',f'?{Q}','?ys[1]')):
                one(var,[f'u = {u}'],'reject','2.5, 5: a view of the place, its list, or another element is in use across it',var+'_twin'); one(var+'_twin',[f'u = {z}'],'accept','the twin: the view is of another list')
# --- the state of an actor, and slots of a Table, with types written out
SV={'loud':('Loud','mk({n})',0,0),'str':('String','tx({n})',0,1),'list':('List[Int]','li({n})',0,1),'hnd':('*Loud','*mk({n})',0,1)}
AP={'field':('  f: PT\n  g: PT',[],'f: A, g: B','@f','@g','',0),'inner':('  i: In\n  j: In',[],'i: In(f: A, g: C), j: In(f: B, g: C)','@i.f','@j.f','@i',0),'box':('  i: ^In',[],'i: ^In(f: A, g: B)','@i.f','@i.g','@i',0),
'elem':('  xs: List[PT]',['xs: List[PT] = List()','!xs.push(A)','!xs.push(B)'],'xs: <xs','@xs[0]','@xs[1]','@xs',1),'slot':('  t: Table[PT, 4]',['t: Table[PT, 4] = Table()','_ = !t.push(A)','_ = !t.push(B)'],'t: <t','@t[0]','@t[1]','@t',1)}
IN='obj In\n  f: PT\n  g: PT\n\n'
def look(vn,opt,p,lab='"S", '): return shown(vn,p,opt,lab)
for pn,(flds,setup,ctor,P,Q,root,elem) in AP.items():
    for vn,(T,make,_,cl) in SV.items():
        for opt in (0,1):
            if vn=='hnd' or pn=='slot' and not opt and vn=='loud': continue                      # a `*` count is not atomic; no default
            PT=T+'?' if opt else T
            for on,op in list(OPS.items())+[('clone','P = +P')]:
                if on=='clone' and not cl: continue
                if on in('rebuild','turned','spread'): continue
                want,why=judge(on,0,opt,1,not elem,0,0) if on!='clone' else ('accept','2.2: a new owner')
                o=sub(op,P,Q,root,make.format(n=3),''); a1,a2=AFT.get(on,('1','2'))
                for var,pre,ol,post,w,y in variants(P,Q,root,o,want,on,not elem,0,elem):
                    if var!='plain' and vn!='str' and vn!='loud': continue
                    if pn=='box' and var=='whole': pass
                    A,B,C=(make.format(n=i) for i in (1,2,3)); f=lambda s:re.sub(r'\b(PT|A|B|C)\b',lambda m:{'PT':PT,'A':A,'B':B,'C':C}[m[1]],s)
                    text=LOUD+(f(IN) if 'In' in flds else '')+'obj Me\n'+f(flds)+'\n\n  sub go(!@, k: Int)\n'+'\n'.join(ind(['print(k)']+pre+ol+post,4))+'\n\n  sub show(?@)\n'+'\n'.join(ind(look(vn,opt,P)+look(vn,opt,Q),4))+'\n\nsub main()\n'
                    run=['!a.go(1)'] if var!='plain' else ['b = +a','m = (!a).go(1)&','a = <b','>m']
                    emit(f'act.{pn}.{vn}{"o" if opt else ""}.{on}.{var}',text+'\n'.join(ind([f(l) for l in setup]+[f(f'a = *Actor(Me({ctor}))')]+run+['a.show()','print("end")'],2))+'\n',w,[a1,a2] if w=='accept' else [],y or why)
DEF={'str':'String()','list':'List()'}
TP={'slot':(['t: Table[PT, 4] = Table()','_ = !t.push(A)','_ = !t.push(B)'],'t[0]','t[1]','t',1),'var':(['t: Table[PT, 4] = Table()','s = !t.push(A)','r = !t.push(B)'],'t[s]','t[r]','t',1),
'part':(['t: Table[In, 4] = Table()','s = !t.push(In(f: A, g: B))'],'t[s].f','t[s].g','t',1),'held':(['h = Ho(t: Table())','s = !h.t.push(A)','r = !h.t.push(B)'],'h.t[s]','h.t[r]','h',1),'write':(['t: Table[PT, 4] = Table()','s = !t.push(A)','r = !t.push(B)','w = !t'],'w[s]','w[r]','w',1)}
for pn,(setup,P,Q,root,elem) in TP.items():
    for vn,(T,make,_,cl) in SV.items():
        for opt in (0,1):
            if not opt and vn in('loud','hnd'): continue
            PT=T+'?' if opt else T; D='none' if opt else DEF[vn]
            for on,op in list(OPS.items())+[('clone','P = +P')]:
                if on=='clone' and not cl or on in('rebuild','turned','spread'): continue
                want,why=judge(on,0,opt,1,False,0,0) if on!='clone' else ('accept','2.2: a new owner')
                o=sub(op,P,Q,root,make.format(n=3),''); a1,a2=AFT.get(on,('1','2'))
                for var,pre,ol,post,w,y in variants(P,Q,root,o,want,on,False,0,1):
                    if var!='plain' and vn not in('str','loud'): continue
                    A,B=(make.format(n=i) for i in (1,2)); f=lambda s:re.sub(r'\b(PT|A|B)\b',lambda m:{'PT':PT,'A':A,'B':B}[m[1]],s)
                    text=LOUD+(f'obj In\n  f: {PT} = {D}\n  g: {PT} = {D}\n\n' if pn=='part' else f'obj Ho\n  t: Table[{PT}, 4]\n\n' if pn=='held' else '')+'sub main()\n'
                    emit(f'tab.{pn}.{vn}{"o" if opt else ""}.{on}.{var}',text+'\n'.join(ind(['k = 1','print(k)']+[f(l) for l in setup]+pre+ol+post+look(vn,opt,P)+look(vn,opt,Q)+['print("end")'],2))+'\n',w,[a1,a2] if w=='accept' else [],y or why)
t=open(here+'/same-hand2.txt').read() if os.path.exists(here+'/same-hand2.txt') else ''
hp,*b=re.split(r'^=== (\w+) (accept|reject)(?: ([^\n]*?))?(?: # ([^\n]*))?\n',t,flags=re.M)
for i in range(0,len(b),5):
    n,w,o,y,c=b[i:i+5]; emit('hand.'+n,LOUD+hp+'sub main()\n'+'\n'.join('  '+l if l else '' for l in c.strip('\n').split('\n'))+'\n',w,(o or '').split(),y or '')
for n,w in TWIN.items():      # a refusal counts only beside its accepted twin
    if w in OUT: os.remove(f'{out}/{n}.rig'); N-=1
print(N)
