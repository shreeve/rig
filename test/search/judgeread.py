# judgeread.py REL NC OUT [EVERY]: genread.py's programs, judged. REL: a compiler and its reference (ROOT/bin/rig, rig-oracle, ROOT/std);
# NC: a compiler that reports no conflict (keepfault.py, no-conflicts). REL checks every program; those it accepts are built in packs of 50 and run with the sanitizer; of those it
# refuses every EVERYth (6), and every `hot` one, goes through NC and runs up to 3 times, to the first that goes wrong (the `hot` ones with 4 workers). OUT: one line per program; OUT.sum: the counts. W: jobs at once; ONLY: a pattern of names.
import subprocess,sys,os,re,collections,shutil,time,signal,tempfile
from concurrent.futures import ThreadPoolExecutor
rel,nc,OUT=(os.path.abspath(x) for x in sys.argv[1:4]); EV=int((sys.argv[4:] or ['6'])[0]); W=int(os.environ.get('W','16')); here=os.path.dirname(os.path.abspath(__file__)); T0=time.time()
T=tempfile.mkdtemp(prefix='rig-search-',dir=os.environ.get('PACKTMP')); D=T+'/p'; subprocess.run([sys.executable,here+'/genread.py',D],check=True)
def sh(a,root,t=300,**k):
    p=subprocess.Popen(a,env=dict(os.environ,RIG_STD=root+'/std',RIG_SANITIZE='1',**k),stdout=subprocess.PIPE,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,text=True,errors='replace',start_new_session=True)
    try: o,_=p.communicate(timeout=t); return p.returncode,o
    except subprocess.TimeoutExpired: os.killpg(p.pid,signal.SIGKILL); p.communicate(); return 'timeout',''   # with what it started
ns=sorted(f[:-4] for f in os.listdir(D) if re.search(os.environ.get('ONLY',''),f)); want={n:re.match(r'# want: (\w+)',open(f'{D}/{n}.rig').read())[1] for n in ns}
def check(root,n):
    rc,t=sh([root+'/bin/rig','check',f'{D}/{n}.rig'],root); e=re.search(r'error: (.*)',t); return ('accept' if rc==0 else 'reject' if rc==1 or e else f'rc {rc}'),(e[1] if e else '')
def ref(part):
    _,o=sh([rel+'/bin/rig-oracle','-v']+[f'{D}/{n}.rig' for n in part],rel); return {os.path.basename(m[1]):m[2] for m in re.finditer(r'(\S+)\.rig main prod=\w+ ref=(\w+)',o)}
def word(rc,t):
    if 'use of freed' in t: return 'freed memory'
    m=re.search(r'Segmentation|Bus error|General protection|panic: [^\n]*|error: [^\n]*',t)
    if rc=='timeout': return 'does not end'
    return 'clean' if rc==0 else ('went wrong: ' if m and re.match('Seg|Bus|Gen',m[0]) else 'stopped: ')+(m[0][:60] if m else f'rc {rc}')
def pack(a):
    root,part,tag,times=a; d=f'{T}/{tag}'; rc,t=sh([root+'/bin/rig','batch','build',d]+[f'{D}/{n}.rig' for n in part],root,900,RIG_OUT_DIR=d+'.o'); r={}
    if rc!=0:
        if len(part)==1: return {part[0]:'not built: '+t[-200:].replace('\n',' ')}
        h=len(part)//2; r=pack((root,part[:h],tag+'a',times)); r.update(pack((root,part[h:],tag+'b',times))); return r
    for i,n in enumerate(part):
        for k in range(times):      # up to `times` runs, to the first that goes wrong
            w=word(*sh([root+'/bin/rig','batch','run',d,str(i)],root,20,**({'RIG_WORKERS':'4'} if n.endswith('.hot') else {})))
            if w!='clean': break
        r[n]=w+(f' (run {k+1})' if w!='clean' and times>1 else '')
    shutil.rmtree(d,ignore_errors=True); shutil.rmtree(d+'.o',ignore_errors=True); return r
def runs(root,L,tag,times):
    r={}
    with ThreadPoolExecutor(max(1,W//2)) as ex:
        for x in ex.map(pack,[(root,L[i:i+50],f'{tag}{i}',times) for i in range(0,len(L),50)]): r.update(x)
    return r
with ThreadPoolExecutor(W) as ex:
    V=dict(zip(ns,ex.map(lambda n:check(rel,n),ns))); O={}
    for x in ex.map(ref,[ns[i:i+100] for i in range(0,len(ns),100)]): O.update(x)
odd=[n for n in ns if V[n][0]!=want[n]]; print(f'{time.time()-T0:.0f} s: {len(ns)} checked; against what CORE wants: {len(odd)}',*[(n,want[n],*V[n]) for n in odd[:20]],sep='\n',flush=True)
acc=[n for n in ns if V[n][0]=='accept']; A=runs(rel,acc,'r',1)
notc=[n for n in ns if want[n]=='reject' and V[n][0]=='reject']; cand=[n for i,n in enumerate(notc) if n.endswith('.hot') or i%EV==0]
with ThreadPoolExecutor(W) as ex: N=dict(zip(cand,ex.map(lambda n:check(nc,n),cand)))
let=[n for n in cand if N[n][0]=='accept']; B=runs(nc,let,'n',3)
def ctl(n):
    p=n.split('.'); p[3]='after'; return '.'.join(p)
TASKS=('task','nested','part','part_list','push','sum'); kind=lambda n:'hot, with a task' if n.endswith('.hot') else 'with a task' if n.split('.')[2] in TASKS else 'without a task'
C=collections.Counter(); bad=[n for n in ns if want[n]=='reject']; good=[n for n in bad if V.get(ctl(n),('',))[0]=='accept']
with open(OUT,'w') as o:
    for n in ns: o.write('\t'.join([n,want[n],*V[n],'ref '+O.get(n,'untyped'),A.get(n,''),'nc '+N[n][0] if n in N else '',B.get(n,'')])+'\n')
S=[f'compiler {sh([rel+"/bin/rig","--version"],rel)[1].strip()} at {rel}; no conflicts: {nc}',f'programs {len(ns)}; the read inside the change {len(bad)}, of them with the control accepted {len(good)}',
 f'  the compiler accepts {sum(V[n][0]=="accept" for n in good)} of these, refuses {sum(V[n][0]=="reject" for n in good)}; the reference accepts {sum(V[n][0]=="reject" and O.get(n)=="accept" for n in good)} of the refused, refuses {sum(V[n][0]=="reject" and O.get(n)=="reject" for n in good)}',
 f'must be accepted {len(ns)-len(bad)}: accepted {sum(V[n][0]=="accept" for n in ns if want[n]=="accept")}',
 'the accepted, run once with the sanitizer: '+str(collections.Counter(re.sub(r'0x\w+|\d+','#',A[n]) for n in acc).most_common(8)),
 f'refused ones tried without conflicts {len(cand)}: let through {len(let)}']+[f'  {k}: '+str(collections.Counter(re.sub(r' \(.*','',B[n]) for n in let if kind(n)==k).most_common(8)) for k in ('hot, with a task','with a task','without a task')]
S+=['  of those the reference misses: '+str(collections.Counter(re.sub(r' \(.*','',B[n]) for n in let if O.get(n)=='accept').most_common(8)),'against what CORE wants: '+str(odd[:40]),f'{time.time()-T0:.0f} s']
open(OUT+'.sum','w').write('\n'.join(S)+'\n'); print('\n'.join(S)); os.makedirs(OUT+'.kept',exist_ok=True)
for n in odd+[n for n in acc if A[n]!='clean'][:50]+[n for n in let if not B[n].startswith('clean')][:50]: shutil.copy(f'{D}/{n}.rig',OUT+'.kept/')
shutil.rmtree(T,ignore_errors=True)
