# genkeep.py OUT N SEED [forms]: programs in which generics, closures, tasks, actors and channels keep views, made from CORE's rules and not from
# what a compiler refuses. A small model says what each holder views (CORE sentence 7: what its type could hold, or what `from` names; a store adds;
# a capture views for the closure's life; a task and an actor's call keep their arguments until the wait; a channel, an actor and an owned closure hold none).
# Every straight program comes twice: `a`, which changes a place only where no holder in use views it (`# want: accept`, the control), and `b`, the
# same with ONE change more, of a place that a holder used later views (`# want: reject`). Every third pair number is instead a wild program, with
# names pointed again, branches and loops, and no expectation. `forms` writes one pair for every form instead, and the fixed pairs of forms.txt.
import random,sys,os
out,n,seed=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]); os.makedirs(out,exist_ok=True); here=os.path.dirname(os.path.abspath(__file__))
PRE=open(here+'/keep-pre.txt').read()
# a use of a holder, by its category
USE={'S':'print({h}[0], {h}.len)','P':'print({h}.len, {h}[0])','H':'print({h}.v[0])','V':'print({h}[0][0])','M':'if {h}.get("a") as q\n  print(q[0])','O':'match {h}\n  .one(v) => print(v[0])\n  .empty => print(0)',
 'L':'print({h}.v[0])','U':'print({h}.r[0])','F':'print({h}()[0])','N':'print({h}())','X':'{h}(1)','B':'print(offd(?{h})[0])','I':'if !{h}.next() as q\n  print(q.len)','W':'!{h}.push(1)','T':'print((>{h})[0])','Q':'print(>{h})',
 'R':'print((>{h}) catch 0)','Z':'print({h}.v.v[0])'}
ONCE={'T','Q','R'}               # a wait takes the task: one use
FIXED={'F','N','X','T','Q','R'}  # can't be pointed again
# form: (category given, inputs, text, what it views). Inputs: p a place, S H ... holders. {0} {1} their names, {h} its own (a text with a line of its own).
# What it views: a digit, that input's places; s, its first input itself too; m, that input itself perhaps (never the reason of a `b`); !, for writing;
# <, it takes its first input.
F={
 # from a place
 'view':('S','p','?{0}[0..]','0'),'view_call':('S','p','whole(?{0})','0'),'gen_view':('S','p','same(?{0}[0..])','0'),'gen_owner_view':('S','p','?same(?{0})[0..]','0'),
 'wview':('W','p','!{0}','0!'),'cl_write':('X','p','|!{0}, i: Int| !{0}.push(i)','0!'),'cl_read':('N','p','|?{0}| {0}.len','0'),'cl_gives':('F','p','|?{0}| ?{0}[0..]','0'),
 'cl_gen':('F','p','|?{0}| same(whole({0}))','0'),'task_view':('T','p','whole(?{0})&','0'),'task_gen':('T','p','same(?{0}[0..])&','0'),'task_write':('Q','p','grown(!{0})&','0!'),
 'actor_task':('Q','p','(!act).add(?{0}[0..])&','0'),'chan_task':('R','p','feed(+ch, ?{0}[0..])&','0'),
 # from a view
 'gen_same':('S','S','same({0})','0'),'gen_fst':('S','SS','fst({0}, {1})','0'),'gen_any':('S','SS','any({0}, {1}, k)','01'),'gen_hold':('H','S','hold({0})','0'),'gen_make':('H','S','Hold(v: {0}, n: 1)','0'),
 'gen_enum':('O','S','one({0})','0'),'gen_list':('V','S','{h}: List[[]Int] = List()\n!{h}.push({0})','0'),'gen_map':('M','S','{h}: Map[String, []Int] = Map()\n!{h}.put(String("a"), {0})','0'),'gen_nest':('Z','S','Outer(v: hold({0}))','0'),
 'obj_lent':('L','S','Lent(v: {0})','0'),'drop_reads':('U','S','Loud(r: {0})','0'),'box_api':('B','S','^Lent(v: {0})','0'),'steps':('I','S','Steps(v: {0}, at: 0)','0'),
 'cb_id':('S','S','app(|x| x, {0})','0'),'cb_hold':('H','S','app(|x| hold(x), {0})','0'),'cb_other':('S','SS','app(|+{1}, x| fst({1}, x), {0})','01'),'cl_cap_view':('F','S','|+{0}| {0}','0'),
 'once_gives':('S','S','once_(|+{0}| {0})','0'),'cl_owned':('S','S','own_id({0})','0'),
 'task_same':('T','S','same({0})&','0'),'task_hold':('T','S','open(hold({0}))&','0'),'actor_view':('Q','S','(!act).add({0})&','0'),'chan_view':('R','S','feed(+ch, {0})&','0'),
 # from a holder
 'open':('S','H','open({0})','0'),'get':('S','H','?{0}.get()','0m'),'field':('S','H','{0}.v','0'),'peek':('P','H','?{0}.peek()','0s'),'cl_take_holder':('F','H','|<{0}| {0}.v','0<'),'cl_view_holder':('F','H','|?{0}| {0}.get()','0s'),
 'task_holder':('T','H','open({0})&','0'),'elem':('S','V','{0}[0]','0'),'api_view':('S','L','off(?{0})','0m'),'api_dyn':('S','B','offd(?{0})','0m'),'again':('S','F','{0}()','0'),
 'outer':('H','Z','{0}.v','0'),'pass_cl':('S','F','call0(?{0})','0'),'wait':('S','T','>{0}','0<'),
}
# stores into a holder that is there: (into, from, text): it then views what it viewed and what it is given
ST={'set':('H','S','!{0}.set({1})'),'put':('V','S','put(!{0}, {1})'),'push':('V','S','!{0}.push({1})'),'map_put':('M','S','!{0}.put(String("a"), {1})'),'cl_cap_store':('V','S','each1(|!{0}, +{1}| !{0}.push({1}))'),
 'outer_set':('Z','S','!{0}.v.set({1})'),'steps_field':('I','S','{0}.v = {1}'),'lent_field':('L','S','{0}.v = {1}')}
class H:
    def __init__(s,n,c,must,may,excl): s.n,s.c,s.must,s.may,s.excl,s.used,s.gone=n,c,set(must),set(may),excl,0,False
class St:   # a statement: its lines, the holders it uses, the places it reads, those it changes, and what every holder views once it has run
    def __init__(s,t,uses=(),reads=(),writes=(),d=None): s.t,s.uses,s.reads,s.writes,s.d=t,set(uses),set(reads),set(writes),d; s.snap={}
def expr(f,a,h):
    c,i,t,v=F[f]; t=t.format(*a,h=h)
    return t if t.startswith(h+':') else f'{h} = {t}'
def straight(R,forms=None,must_use=None):
    P=['xs','ys','zs'][:R.randint(2,3)]; env=[]; S=[]; used=[]; cnt=0
    def snap(st): st.snap={x.n:(set(x.must),set(x.may),x.excl) for x in env}; S.append(st)
    def add(f):
        nonlocal cnt
        c,ins,t,v=F[f]; a=[]
        for z in ins:
            if z=='p': a.append(R.choice(P)); continue
            G=[x for x in env if x.c==z and not x.gone and x.n not in a and not(x.c in ONCE and x.used)]
            if not G: return False
            a.append(R.choice(G[-3:]).n)
        by={x.n:x for x in env}; cnt+=1; n=f'a{cnt}'; must=set(); may=set()
        for d in '01':
            if d in v:
                x=a[int(d)]
                if x in by: must|=by[x].must; may|=by[x].may
                else: must.add(x)
        if 's' in v: must.add(a[0])
        if 'm' in v: may.add(a[0])
        may|=must; x=H(n,c,must,may,'!' in v); st=St(expr(f,a,n),[y for y in a if y in by],[y for y in a if y in P],[a[0]] if '!' in v or '<' in v else [],n); st.takes='<' in v
        for y in a:
            if y in by: by[y].used+=1
        if '<' in v: by[a[0]].gone=True
        env.append(x); snap(st); used.append(f); return True
    def store(f):
        z,w,t=ST[f]; A=[x for x in env if x.c==z and not x.gone]; B=[x for x in env if x.c==w and not x.gone]
        if not A or not B: return False
        a,b=R.choice(A),R.choice(B); a.via=getattr(a,'via',set())|(b.must-a.may); a.must|=b.must; a.may|=b.may; b.used+=1; snap(St(t.format(a.n,b.n),[a.n,b.n],[],[a.n])); used.append(f); return True
    def use(x):
        if x.gone or(x.c in ONCE and x.used): return
        x.used+=1; snap(St(USE[x.c].format(h=x.n),[x.n],[],[x.n] if x.c=='I' else [])); x.last=True
        if x.c in ONCE: x.gone=True
    if forms:
        for f in forms: (add if f in F else store)(f) or sys.exit(f'form {f} finds no input')
    else:
        add(R.choice([f for f in F if F[f][1]=='p']))
        for _ in range(R.randint(2,9)):
            q=R.random()
            if q<.2: store(R.choice(sorted(ST)))
            elif q<.42: add(R.choice([f for f in F if F[f][1]=='p']))
            else:
                for _ in range(6):
                    if add(R.choice([f for f in F if F[f][1]!='p'])): break
            if R.random()<.3: use(R.choice(env))
    last=env[-1] if not forms else None
    L=[x for x in env if not x.gone and(not x.used or x.c=='U' or R.random()<.5 or forms and x is env[-1])]; R.shuffle(L)
    for x in L: use(x)
    for x in env:      # an object with a `drop` body reads its view where it is dropped: dropped by hand after its last use
        if x.c=='U': snap(St(f'<{x.n}',[x.n],[],[x.n]))
    return P,env,S,used
def later(S,i):       # the holders used after statement i
    r=set()
    for s in S[i+1:]: r|=s.uses
    return r
def ok(S):            # does the program keep CORE's rule? A change of a place, or a use of it while it is viewed for writing
    for i,s in enumerate(S):
        L=later(S,i)
        for h,(must,may,ex) in s.snap.items():
            if h==s.d: continue
            if h in L or h in s.uses:
                if h in L and may&s.writes: return False
                if h in s.uses and h not in L and may&(s.writes-{h}) : return False
                if ex and h in L and may&(s.reads|s.writes): return False
        x=s.snap.get(s.d)
        if x and s.d in L:
            pass
    return True
def spots(S,P):       # (after statement i, place): free to change; and viewed by a holder that is used later, for sure
    good=[]; bad=[]
    for i,s in enumerate(S):
        L=later(S,i)
        for p in P:
            if not any(p in may for h,(must,may,ex) in s.snap.items() if h in L): good.append((i,p))
            for h,(must,may,ex) in s.snap.items():
                if h in L and p in must: bad.append((i,p,h,ex))
    return good,bad
def text(P,S,ins,want,used,why=''):
    T=[l for s in S for l in s.t.split('\n')]; b=[]
    for p,v in zip(P,('5, 6','7, 8','1, 2')): b.append(f'{p} = List([{v}])')
    b.append('k = xs.len - 1')
    A=any('act)' in l for l in T); C=any('+ch' in l for l in T)
    if A: b.append('act = *Actor(Sum(n: 0, xs: List()))')
    if C: b.append('ch = *Chan[Int](64)')
    for i,s in enumerate(S): b+=s.t.split('\n')+[c for j,c in ins if j==i]
    if A: b.append('print(act.count())')
    b.append('print('+', '.join(['k']+[p+'.len' for p in P])+')')
    return f'# want: {want}\n# forms: {",".join(used)}\n{why}'+PRE+'sub main()\n'+''.join('  '+l+'\n' for l in b)
def pair(R,forms=None,via=False):     # via: the holder views the changed place only through what the store form stored
    for n_ in range(4000 if via else 400):
        P,env,S,used=straight(R,forms)
        if not ok(S): continue
        good,bad=spots(S,P)
        if via: bad=[b for b in bad if any(x.n==b[2] and b[1] in getattr(x,'via',()) for x in env)]
        if via or forms and n_<300:      # where it can be, no other holder that is used later views the place: else a fault at this form stays hidden
            sole=lambda i,p,h: all(x==h or p not in m[1] for x,m in S[i].snap.items() if x in later(S,i))
            bad=[b for b in bad if sole(*b[:3]) and (via or b[2]==env[-1].n or forms[-1] in ST)]
        if not bad: continue
        if forms: bad=[b for b in bad if b[2]==env[-1].n or forms[-1] in ST] or bad
        G=R.sample(good,min(len(good),R.randint(1,2))); g=[(i,f'grow(!{p})') for i,p in G]; i,p,h,ex=R.choice(bad)
        c=f'print({p}.len)' if ex and R.random()<.5 else f'grow(!{p})'
        return text(P,S,g,'accept',used),text(P,S,g+[(i,c)],'reject',used,f'# why: `{c}` where `{h}`, used later, views `{p}`\n')
    return None
MAKE={'p':[],'S':['view'],'H':['view','gen_hold'],'V':['view','gen_list'],'M':['view','gen_map'],'L':['view','obj_lent'],'B':['view','box_api'],'F':['cl_gives'],'Z':['view','gen_nest'],'T':['task_view'],'I':['view','steps']}
def chain(f):         # the forms that give form f its inputs, then f
    if f in F: return sum((MAKE[c] for c in F[f][1]),[])+[f]
    return MAKE[ST[f][0]]+['view',f]
# wild: one name for each kind, pointed again, stored into, used and changed in any order, in branches and loops. No expectation.
POOL={'s':'S','t':'S','h':'H','d':'V','o':'O','m':'M','e':'L','u':'U','j':'I','b':'B','z':'Z','w':'W'}; TY={'d':': List[[]Int]','m':': Map[String, []Int]'}
def wild(R):
    P=['xs','ys','zs']; N=sorted(R.sample(sorted(POOL),R.randint(3,7)),key=lambda x:(POOL[x]!='S',x)); N=(['s'] if 's' not in N else [])+N; have=[]; cnt=[0]
    def view(): return R.choice([x for x in have if POOL[x]=='S']+[f'?{R.choice(P)}[0..]',f'whole(?{R.choice(P)})'])
    def give(c,ins):   # an input of that kind, or none
        if c=='p': return R.choice(P)
        G=[x for x in have if POOL[x]==c and x not in ins]; return R.choice(G) if G else None
    def form(cs):
        for _ in range(12):
            f=R.choice([f for f in F if F[f][0] in cs and '{h}' not in F[f][2] and f!='wait'and f!='again' and f!='pass_cl']); a=[]
            for c in F[f][1]:
                y=give(c,a)
                if y is None: break
                a.append(y)
            else: return F[f][0],F[f][2].format(*a)
        return None
    def point(x):
        c=POOL[x]
        if c in 'VM': return [f'{x} = {"List()" if c=="V" else "Map()"}',STO[c].format(x,view())] if x in have else [f'{x}{TY[x]} = {"List()" if c=="V" else "Map()"}',STO[c].format(x,view())]
        r=form({c}); return [f'{x} = {r[1]}'] if r else [f'{x} = {FIRST[c].format(view(),R.choice(P))}']
    def body(cnt_,d,loop):
        o=[]
        for _ in range(cnt_):
            q=R.random(); x=R.choice(have)
            if q<.22: o+=point(x)
            elif q<.34:
                f=R.choice(sorted(ST)); a=give(ST[f][0],[]); b=give('S',[])
                if a and b: o.append(ST[f][2].format(a,b))
            elif q<.52: o+=USE[POOL[x]].format(h=x).split('\n')
            elif q<.64: o.append(f'grow(!{R.choice(P)})')
            elif q<.80:
                r=form(FIXED)
                if r:
                    cnt[0]+=1; y=f'a{cnt[0]}'; o.append(f'{y} = {r[1]}'); o+=body(R.randint(0,2),d,loop); o+=USE[r[0]].format(h=y).split('\n')
                    if r[0] not in ONCE and R.random()<.3: o+=body(1,d,loop)+USE[r[0]].format(h=y).split('\n')
            elif d<3 and q<.89: 
                o.append(f'if {R.choice(["k == 1","k > 0","k == 9"])}'); o+=['  '+l for l in body(R.randint(1,3),d+1,loop) or ['print(k)']]
                if R.random()<.5: o.append('else'); o+=['  '+l for l in body(R.randint(1,2),d+1,loop) or ['print(k)']]
            elif d<2 and q<.95: o.append(f'for _ in 0..{R.randint(1,3)}'); o+=['  '+l for l in body(R.randint(1,3),d+1,True) or ['print(k)']]
            elif q<.97: o.append(f'defer print({R.choice([x for x in have if POOL[x]=="S"])}[0])')
            elif loop: o.append(f'{R.choice(["break","continue"])} if k == {R.randint(0,2)}')
        return o
    b=[]
    for x in N: b+=point(x); have.append(x)
    b+=body(R.randint(4,10),1,False)
    for x in R.sample(have,len(have)):
        if R.random()<.7: b+=USE[POOL[x]].format(h=x).split('\n')
    return '# want: any\n'+PRE+'sub main()\n'+''.join('  '+l+'\n' for l in ['xs = List([5, 6])','ys = List([7, 8])','zs = List([1, 2])','k = xs.len - 1','act = *Actor(Sum(n: 0, xs: List()))','ch = *Chan[Int](64)']+b+['!ch.close()','print(act.count(), k, xs.len, ys.len, zs.len)'])
STO={'V':'!{0}.push({1})','M':'!{0}.put(String("a"), {1})'}
FIRST={'S':'{0}','H':'hold({0})','O':'one({0})','L':'Lent(v: {0})','U':'Loud(r: {0})','I':'Steps(v: {0}, at: 0)','B':'^Lent(v: {0})','Z':'Outer(v: hold({0}))','W':'!{1}'}
def write(name,t): open(f'{out}/{name}.rig','w').write(t)
if __name__=='__main__':
    if 'forms' in sys.argv[4:]:
        for f in list(F)+list(ST):
            r=pair(random.Random(f'{f}{seed}'),chain(f))
            if not r: sys.exit(f'no pair for {f}')
            write(f'f_{f}.a',r[0].replace('# forms:',f'# form: {f}\n# forms:')); write(f'f_{f}.b',r[1].replace('# forms:',f'# form: {f}\n# forms:'))
        for f in ST:      # s_FORM: without the store nothing would view the place (found by keepfault.py closure-store-forgotten, which f_FORM and the lots missed)
            r=pair(random.Random(f'via{f}{seed}'),MAKE[ST[f][0]]+['view','view',f],True) or sys.exit(f'no pair through {f}')
            for k,x in zip('ab',r): write(f's_{f}.{k}',x.replace('# forms:',f'# form: {f}\n# forms:'))
        for part in open(here+'/keep-pairs.txt').read().split('\n=== ')[1:]:
            nm,rest=part.split('\n',1); a,b=rest.split('\n--- reject\n')
            for k,t,w in (('a',a,'accept'),('b',b,'reject')): U=''.join(l+'\n' for l in t.split('\n') if l.startswith('use ')); write(f'x_{nm}.{k}',f'# want: {w}\n# form: {nm}\n# forms: {nm}\n{U}\n'+PRE+'\n'.join(l for l in t.split('\n') if not l.startswith('use ')).strip('\n')+'\n')
    else:
        i=0
        while i<n:
            R=random.Random(f'k{seed}/{i}')
            if i%6>=4: write(f'k{seed}_{i:05}w',wild(R)); i+=1; continue
            r=pair(R)
            if i+1>=n or r is None: write(f'k{seed}_{i:05}w',wild(R)); i+=1; continue
            write(f'k{seed}_{i:05}a',r[0]); write(f'k{seed}_{i+1:05}b',r[1]); i+=2
