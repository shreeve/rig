import json, sys, os, subprocess, re, random, tempfile, shutil
S="/private/tmp/claude-501/s/323570147689/scratchpad"
sys.path.insert(0,S); import addmark
w1={json.loads(l)["id"]:json.loads(l)["want"] for l in open(S+"/gp/w1.jsonl")}
k2=[l.split()[1] for l in open(S+"/k2-main.txt")]
need=[i for i in k2 if w1[i]=="MARK"]
rows={}
want=set(need)|{i[:-1]+"?" for i in need}
for line in open(S+"/views/rows-09f45d63af94e41c.txt"):
    r=json.loads(line.split("\t",1)[1])
    if r["id"] in want: rows[r["id"]]=r
# 20 rows, spread over sources
rnd=random.Random(75); by={}
for i in need: by.setdefault(i.split(":")[1],[]).append(i)
pick=[]
srcs=sorted(by)
while len(pick)<20:
    for s in srcs:
        if len(pick)<20 and by[s]: pick.append(by[s].pop(rnd.randrange(len(by[s]))))
d=tempfile.mkdtemp(prefix="mig-")
def emit(b, src, env):
    p=os.path.join(d,"v.rig"); open(p,"w").write(src)
    r=subprocess.run([b,"emit",p],capture_output=True,text=True,env=env)
    return r.returncode, "\n".join(re.sub(r"\s*//.*","",x) for x in r.stdout.split("\n"))
def run(b, src, env, rel):
    p=os.path.join(d,"v.rig"); open(p,"w").write(src)
    r=subprocess.run([b,"run"]+(["--release"] if rel else [])+[p],capture_output=True,text=True,env=env,timeout=600)
    return r.returncode, r.stdout
out=[]
for i in pick:
    r=rows[i]; new=addmark.fix(r["src"], r["line"], r["fixes"][0])
    res={"id":i,"fix":r["fixes"][0],"text_eq_twin": new==rows[i[:-1]+"?"]["src"]}
    for name,b,extra in (("main",S+"/bin/rig-main",{}),("on",S+"/bin/rig-proj",{"RIG_PROJECTION":"1"})):
        env=dict(os.environ, RIG_OUT_DIR=d+"/o", RIG_NO_CPUQ="1", RIG_NO_CRASH_REPORT="1", **extra)
        envs=dict(env, RIG_SANITIZE="1")
        a=emit(b,r["src"],env); z=emit(b,new,env)
        res[name+"_zig_same"]= a[0]==0 and z[0]==0 and a[1]==z[1]
        res[name+"_old_emit"]=a[0]; res[name+"_new_emit"]=z[0]
        if name=="on":
            res["on_old_check"]=subprocess.run([b,"check",(open(d+"/v.rig","w").write(r["src"]),d+"/v.rig")[1]],capture_output=True,env=env).returncode
            res["on_new_check"]=subprocess.run([b,"check",(open(d+"/v.rig","w").write(new),d+"/v.rig")[1]],capture_output=True,env=env).returncode
            continue
        ra=run(b,r["src"],envs,False); rz=run(b,new,envs,False)
        res[name+"_dbg_same"]= ra==rz and ra[0]==0
        res[name+"_old_rc"]=ra[0]; res[name+"_new_rc"]=rz[0]
        if name=="main":
            ra2=run(b,r["src"],env,True); rz2=run(b,new,env,True)
            res["main_rel_same"]= ra2==rz2 and ra2[0]==0 and ra2[1]==ra[1]
    out.append(res); print(json.dumps(res), flush=True)
shutil.rmtree(d, ignore_errors=True)
