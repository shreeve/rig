# judgesame.py REL OUT: gensame.py's programs, judged by the compiler and the reference at REL (bin/rig, bin/rig-oracle, std). Every program is
# checked by `rig check`; the accepted are built in packs of 50 and run once with the sanitizer, and held to `# out:` (the S lines) and to one D for each M.
# OUT: one line per program; OUT.sum: counts; OUT.kept/: what is not as expected. W: jobs at once; ONLY: a pattern of names; GEN: gensame2.py for the second set. PACKTMP: where the temporary folder goes.
import subprocess,sys,os,re,collections,shutil,time,signal,tempfile
from concurrent.futures import ThreadPoolExecutor
rel,OUT=(os.path.abspath(x) for x in sys.argv[1:3]); W=int(os.environ.get('W','8')); here=os.path.dirname(os.path.abspath(__file__)); T0=time.time()
T=tempfile.mkdtemp(prefix='rig-search-',dir=os.environ.get('PACKTMP')); D=T+'/p'; subprocess.run([sys.executable,here+'/'+os.environ.get('GEN','gensame.py'),D],check=True)
def sh(a,t=300,**k):
    p=subprocess.Popen(a,env=dict(os.environ,RIG_STD=rel+'/std',RIG_SANITIZE='1',**k),stdout=subprocess.PIPE,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,text=True,errors='replace',start_new_session=True)
    try: o,_=p.communicate(timeout=t); return p.returncode,o
    except subprocess.TimeoutExpired: os.killpg(p.pid,signal.SIGKILL); p.communicate(); return 'timeout',''
ns=sorted(f[:-4] for f in os.listdir(D) if re.search(os.environ.get('ONLY',''),f)); H={}
L={}
for n in ns:
    t=open(f'{D}/{n}.rig').read(); at=re.search(r'^# line: (.*)\n# says: (.*)\n# twin: (.*)',t,re.M); L[n]=(at[1].split(),at[2],at[3]) if at else None
    H[n]=(re.match(r'# want: (\w+)',t)[1],re.search(r'^# out: ?(.*)',t,re.M)[1].split(),re.search(r'^# why: ?(.*)',t,re.M)[1])
E={}
def check(n):
    rc,t=sh([rel+'/bin/rig','check',f'{D}/{n}.rig']); e=re.findall(r':(\d+):\d+: error: (.*)',t); E[n]=e; m=[x for _,x in e if 'never read' not in x] or [x for _,x in e]
    return ('accept' if rc==0 else 'reject' if rc==1 else f'rc {rc}'),(m[0] if m else '')
def reason(n):      # a refusal counts only on the line, with the message, and beside a twin that is accepted
    at,says,twin=L[n]
    if twin and V[twin][0]!='accept': return 'twin refused: '+V[twin][1]
    return 'right' if any(l in at and re.search(says,m) for l,m in E[n]) else 'elsewhere or other words: '+(E[n][0][1] if E[n] else '')
def ref(part):
    _,o=sh([rel+'/bin/rig-oracle','-v']+[f'{D}/{n}.rig' for n in part]); r={}
    for m in re.finditer(r'(\S+)\.rig \S+ prod=\w+ ref=(\w+)',o):
        n=os.path.basename(m[1]); r[n]=m[2] if r.get(n,'accept')=='accept' else r[n]
    return r
def judge(n,rc,t):
    if rc!=0: m=re.search(r'use of freed|double free|Segmentation|Bus error|General protection|leak|panic: [^\n]*|error: [^\n]*',t); return 'WRONG: '+(m[0][:60] if m else f'rc {rc}')
    s=re.findall(r'^S (\S+)',t,re.M); M=sorted(re.findall(r'^M (\S+)',t,re.M)); d=sorted(re.findall(r'^D (\S+)',t,re.M))
    if s!=H[n][1]: return f'WRONG: shows {" ".join(s)}, expected {" ".join(H[n][1])}'
    return 'clean' if M==d else f'WRONG: made {" ".join(M)}, dropped {" ".join(d)}'
def pack(a):
    part,tag=a; d=f'{T}/{tag}'; rc,t=sh([rel+'/bin/rig','batch','build',d]+[f'{D}/{n}.rig' for n in part],600,RIG_OUT_DIR=d+'.o'); r={}
    if rc!=0:
        if len(part)==1: return {part[0]:'WRONG: not built '+t[-200:].replace('\n',' ')}
        h=len(part)//2; r=pack((part[:h],tag+'a')); r.update(pack((part[h:],tag+'b'))); return r
    for i,n in enumerate(part): r[n]=judge(n,*sh([rel+'/bin/rig','batch','run',d,str(i)],20))
    shutil.rmtree(d,ignore_errors=True); shutil.rmtree(d+'.o',ignore_errors=True); return r
with ThreadPoolExecutor(W) as ex:
    V=dict(zip(ns,ex.map(check,ns))); O={}
    for x in ex.map(ref,[ns[i:i+100] for i in range(0,len(ns),100)]): O.update(x)
odd=[n for n in ns if V[n][0]!=H[n][0] and H[n][0]!='free']; idle=[n for n in ns if V[n][0]=='reject' and 'never read' in V[n][1]]; print('refused only for an unused name',len(idle),idle[:9]); print(f'{time.time()-T0:.0f} s: {len(ns)} checked, against CORE {len(odd)}',*[(n,H[n][0],*V[n]) for n in odd[:20]],sep='\n',flush=True)
acc=[n for n in ns if V[n][0]=='accept']; A={}
with ThreadPoolExecutor(max(1,W//2)) as ex:
    for x in ex.map(pack,[(acc[i:i+50],f'r{i}') for i in range(0,len(acc),50)]): A.update(x)
wrong=[n for n in acc if A[n]!='clean']; C=collections.Counter((H[n][0],V[n][0],O.get(n,'untyped')) for n in ns)
S=[f'{sh([rel+"/bin/rig","--version"])[1].strip()} at {rel}',f'programs {len(ns)}; (CORE, compiler, reference): {dict(C)}',f'against CORE: {len(odd)} {odd[:40]}',f'accepted and run once with the sanitizer {len(acc)}: clean, with the values and drops expected {len(acc)-len(wrong)}, wrong {len(wrong)}']+[f'  {n}: {A[n]}' for n in wrong[:40]]
RS={n:reason(n) for n in ns if L[n] and V[n][0]=='reject' and H[n][0]!='accept'}; cut=lambda s:re.sub('`[^`]*`','`_`',s)[:110]
for w in('reject','free'):
    k=[n for n in RS if H[n][0]==w]
    if k: S+=[f'{w}: refused {len(k)}, for the right reason {sum(RS[n]=="right" for n in k)}, accepted {sum(H[n][0]==w and V[n][0]=="accept" for n in ns)}; proves nothing: '+str(collections.Counter(cut(RS[n]) for n in k if RS[n]!='right').most_common(12)),'  by body: '+str({b:f'{sum(RS[n]=="right" for n in k if n.split(".")[0]==b)}/{sum(n.split(".")[0]==b for n in k)}' for b in dict.fromkeys(n.split('.')[0] for n in k)})]
S+=['refusals by message: '+str(collections.Counter(re.sub(r'`[^`]*`','`_`',V[n][1])[:90] for n in ns if V[n][0]=='reject').most_common(30)),f'{time.time()-T0:.0f} s']
with open(OUT,'w') as o:
    for n in ns: o.write('\t'.join([n,H[n][0],*V[n],'ref '+O.get(n,'untyped'),A.get(n,''),RS.get(n,''),H[n][2]])+'\n')
open(OUT+'.sum','w').write('\n'.join(S)+'\n'); print('\n'.join(S)); os.makedirs(OUT+'.kept',exist_ok=True)
for n in odd+wrong[:60]: shutil.copy(f'{D}/{n}.rig',OUT+'.kept/')
shutil.rmtree(T,ignore_errors=True)
