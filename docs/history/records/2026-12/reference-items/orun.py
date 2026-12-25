"""orun.py ORACLE OUT.json SETS...: the reference checker's own verdicts on each program's functions."""
import json,sys,os,subprocess,re,collections
B=sys.argv[1]; W=os.path.abspath(sys.argv[2]+'-w'); os.makedirs(W,exist_ok=True); L={}; 
for f in sys.argv[3:]:
    for k,v in json.load(open(f+'.json')).items():
        if not isinstance(v,list) or not isinstance(v[1],str): continue
        n=re.sub(r'\W','_',f+'_'+k); 
        while n in L: n+='x'
        L[n]=(f,k,v[0]); open(f'{W}/{n}.rig','w').write(v[1])
open(W+'/list','w').write(''.join(f'{n}\t{W}/{n}.rig\n' for n in L))
r=subprocess.run([B,'-v','--stats','--list',W+'/list'],capture_output=True,text=True,errors='replace',env=dict(os.environ,XDG_CACHE_HOME=W+'/xdg'))
open(W+'/out','w').write(r.stdout+r.stderr); V=collections.defaultdict(dict)
for l in r.stdout.split('\n'):
    m=re.match(r'(?:[A-Z]+ )?(\S+) (\S+) prod=(\w+) ref=(\w+)(.*)',l)
    if m: V[re.sub(r'\.rig$','',m[1].split('/')[-1])][m[2]]=(m[3],m[4],m[5].strip()[:160])
R={}
for n,(f,k,w) in L.items():
    v=V.get(n,{}); ref='none' if not v else 'reject' if any(x[1]=='reject' for x in v.values()) else 'accept' if all(x[1]=='accept' for x in v.values()) else 'undecided'
    R[f+'|'+k]=(w,ref,'reject' if any(x[0]=='reject' for x in v.values()) else 'accept',{a:b for a,b in v.items() if b[1]!='accept' or b[0]!='accept'})
json.dump(R,open(sys.argv[2]+'.json','w')); print(r.returncode,len(R)); C=collections.Counter((k.split('|')[0],w,ref,p) for k,(w,ref,p,_) in R.items())
for c,n in sorted(C.items()): print(n,*c)
