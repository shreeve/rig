# pack.py BUILD SECONDS TAG SEED0 [GEN]: a random search that runs for SECONDS: programs of GEN (genkeep.py) in lots of 200, judged by BUILD and by
# its reference; every program BUILD accepts is built in packs and run under the sanitizer. Unsafe ones, disagreements and a sample are kept in found-TAG/, here, in the folder it is started from.
# A program that says `# want: accept` or `# want: reject` (genkeep.py) is held to it: CONTROL REFUSED, MISSED, and by form in pack-TAG.forms.
# GENARG gives the generator one more argument (`forms`); JUDGEONLY=1 builds and runs nothing; NOREF=1: BUILD has no reference (keepfault.py).
import subprocess,sys,os,re,collections,shutil,time,tempfile
from concurrent.futures import ThreadPoolExecutor
b,secs,tag,s0=os.path.abspath(sys.argv[1]),int(sys.argv[2]),sys.argv[3],int(sys.argv[4]); gen=os.path.dirname(os.path.abspath(__file__))+'/'+(sys.argv[5:] or ['genkeep.py'])[0]; h=os.getcwd(); W=int(os.environ.get('W','8'))
tmp=tempfile.mkdtemp(prefix='rig-search-',dir=os.environ.get('PACKTMP')); keep=f'{h}/found-{tag}'; os.makedirs(keep,exist_ok=True)
E0=dict(os.environ,RIG_STD=f'{b}/std',RIG_SANITIZE='1'); T0=time.time()
def sh(a,env=E0,t=600):
    try: p=subprocess.run(a,env=env,capture_output=True,text=True,errors='replace',timeout=t); return p.returncode,p.stdout+p.stderr
    except subprocess.TimeoutExpired: return 'timeout',''
def lot(seed):
    if time.time()-T0>secs: return None
    C=collections.Counter(); D=[]; d=f'{tmp}/{tag}{seed}'; shutil.rmtree(d,ignore_errors=True); os.makedirs(d); N=200
    subprocess.run([sys.executable,gen,d+'/p',str(N),str(seed)]+os.environ.get('GENARG','').split(),check=True); fs=sorted(os.listdir(d+'/p')); P=[f'{d}/p/{f}' for f in fs]
    if not P: return C
    if os.environ.get('NOREF'): V={p:(x,x,'') for p in P for x in ['accept' if sh([f'{b}/bin/rig','check',p])[0]==0 else 'reject']}      # a build with no reference
    else:
        _,o=sh([f'{b}/bin/rig-oracle','-v']+P); V={m[1]:(m[2],m[3],m[4][:100]) for m in re.finditer(r'(\S+\.rig) main prod=(\w+) ref=(\w+)(.*)',o)}
    ok=[]
    for p in P:
        v=V.get(p) or V.get(os.path.basename(p)) or ('untyped','','')
        C[('verdict',)+v[:2]]+=1
        if v[0]=='accept' and v[1]!='accept': C['ACCEPTED ALONE']+=1; D.append(('alone',p,v))
        if v[0]=='reject' and v[1]=='accept': D.append(('strict',p,v))
        head=open(p).read(4000); w=re.search(r'^# want: (accept|reject)',head,re.M); fm=re.search(r'^# forms: (.*)',head,re.M); rc=1; t=''
        if v[0]=='accept' or w and v[0]!='reject': rc,t=sh([f'{b}/bin/rig','check',p])
        if rc==0: ok.append(p)
        elif v[0]=='accept': C['unused name' if 'never read' in t else 'refused elsewhere']+=1
        if w:
            good=rc==0; w=w[1]
            for f in set(fm[1].split(',')): C[('form',f,w,'accepted' if good else 'refused')]+=1
            if w=='accept' and not good: C['CONTROL REFUSED']+=1; D.append(('control',p,v+(t[:200],)))
            if w=='reject' and good: C['MISSED']+=1; D.append(('missed',p,v))
            if v[1] in('accept','reject') and v[1]!=w: C[f'reference {v[1]}s where the model says {w}']+=1; D.append(('refmodel',p,v))
        elif v[0]=='untyped': C['not typed']+=1; D.append(('untyped',p,v))
    for i in range(0,0 if os.environ.get('JUDGEONLY') else len(ok),50):
        part=ok[i:i+50]; pd=f'{d}/b{i}'; env=dict(E0,RIG_OUT_DIR=f'{d}/o{i}'); rc,t=sh([f'{b}/bin/rig','batch','build',pd]+part,env)
        if rc!=0: C['pack not built']+=len(part); D.append(('pack',part[0],t[-600:])); continue
        for k,p in enumerate(part):
            rc,t=sh([f'{b}/bin/rig','batch','run',pd,str(k)],env,60); mv='moved' if 'grew' in t else 'still'
            if 'use of freed' in t or 'Bus error' in t or 'Segmentation' in t: C[('UNSAFE',mv)]+=1; D.append(('unsafe',p,t[:300]))
            elif rc==0: C[('clean',mv)]+=1
            else:
                m=re.search(r'panic: (.*)|error: (.*)',t); x=m[0][:50] if m else f'rc {rc}'; C[('stopped',x)]+=1
                if 'index out of bounds' not in x: D.append(('stopped',p,t[:300]))
    for k,p,v in D:
        if len([1 for f in os.listdir(keep) if f.startswith(k)])<400: shutil.copy(p,f'{keep}/{k}-{os.path.basename(p)}'); open(f'{keep}/log','a').write(f'{k} {os.path.basename(p)} {v}\n')
    shutil.rmtree(d,ignore_errors=True); return C
S=collections.Counter()
with ThreadPoolExecutor(W) as ex:
    for C in ex.map(lot,range(s0,s0+int(os.environ.get('LOTS','100000')))):
        if C is None: break
        S+=C; open(f'{h}/pack-{tag}.sum','w').write('\n'.join(f'{v} {k}' for k,v in S.most_common() if k[0]!='form')+f'\n{time.time()-T0:.0f} s\n')
        fs={k[1] for k in S if k[0]=='form'}
        if fs: open(f'{h}/pack-{tag}.forms','w').write(''.join(f'{f}: control accepted {S["form",f,"accept","accepted"]}, refused {S["form",f,"accept","refused"]}; with the change refused {S["form",f,"reject","refused"]}, accepted {S["form",f,"reject","accepted"]}\n' for f in sorted(fs)))
print(open(f'{h}/pack-{tag}.sum').read()); shutil.rmtree(tmp,ignore_errors=True)
