import json, sys, os, subprocess, re, tempfile, shutil, collections
S="/private/tmp/claude-501/s/323570147689/scratchpad"
sys.path.insert(0,S); import addmark
w1={json.loads(l)["id"]:json.loads(l)["want"] for l in open(S+"/gp/w1.jsonl")}
k2=[l.split()[1] for l in open(S+"/k2-main.txt")]
rows={}
for line in open(S+"/views/rows-09f45d63af94e41c.txt"):
    r=json.loads(line.split("\t",1)[1]); rows[r["id"]]=r
d=tempfile.mkdtemp(prefix="miga-")
def emit(b, src, env):
    p=os.path.join(d,"v.rig"); open(p,"w").write(src)
    r=subprocess.run([b,"emit",p],capture_output=True,text=True,env=env)
    return r.returncode, "\n".join(re.sub(r"\s*//.*","",x) for x in r.stdout.split("\n"))
c=collections.Counter(); bad=[]
for i in k2:
    r=rows[i]; new=addmark.fix(r["src"], r["line"], r["fixes"][0])
    if new is None: c["refused"]+=1; continue
    for name,b,extra in (("main",S+"/bin/rig-main",{}),("on",S+"/bin/rig-proj",{"RIG_PROJECTION":"1"})):
        env=dict(os.environ, RIG_OUT_DIR=d+"/o", RIG_NO_CPUQ="1", RIG_NO_CRASH_REPORT="1", **extra)
        a=emit(b,r["src"],env); z=emit(b,new,env)
        k=(name, w1[i], "same" if a[0]==0 and z[0]==0 and a[1]==z[1] else "DIFF")
        c[k]+=1
        if k[2]=="DIFF": bad.append((i,name))
print(dict(c)); print(bad[:20])
shutil.rmtree(d, ignore_errors=True)
