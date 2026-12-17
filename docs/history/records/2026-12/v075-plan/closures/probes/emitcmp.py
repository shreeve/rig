import os, subprocess, sys, concurrent.futures as cf
S="/private/tmp/claude-501/s/323570147689/scratchpad"; R=S+"/rig-probe3"
dirs=[os.path.join(d,"main.rig") for base in sys.argv[1:] for d in sorted(os.path.join(base,x) for x in os.listdir(base))]
def run(m,args,f):
    e=dict(os.environ,RIG_OUT_DIR=S+"/out",RIG_LAMBDA_MEMO=m)
    p=subprocess.run([R]+args+[f],capture_output=True,text=True,env=e,timeout=60); return p.returncode,p.stdout+p.stderr
def one(f):
    if run("0",["check"],f)[0]!=0: return (f,None)
    d=[]
    for a in (["check","--facts"],["check","--facts=sema"],["emit"]):
        if run("0",a,f)!=run("1",a,f): d.append(a[-1])
    return (f,d)
with cf.ThreadPoolExecutor(4) as ex: res=list(ex.map(one,dirs))
acc=[r for r in res if r[1] is not None]
print("accepted",len(acc),"differ",sum(1 for r in acc if r[1]))
for r in acc:
    if r[1]: print(r)
