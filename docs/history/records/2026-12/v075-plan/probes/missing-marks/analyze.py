import json, glob, collections, re, sys
S="/private/tmp/claude-501/s/323570147689/scratchpad"
W="notes:v1/r074/projection/work"
def load(p):
    d={}
    for f in sorted(glob.glob(p+".[0-9][0-9][0-9]")):
        for l in open(f):
            i,e=json.loads(l); d[i]=e
    return d
rows={}
for l in open(S+"/mark-rows.jsonl"):
    r=json.loads(l); rows[r["id"]]=r
w1={}
for l in open(S+"/gp/w1.jsonl"):
    r=json.loads(l); w1[r["id"]]=r["want"]
k345=set(l.split()[1] for l in open(S+"/k2-345.txt")); k388=set(l.split()[1] for l in open(S+"/k2-main.txt"))
def cause(i):
    f=i.split(":"); h=f[0].split("/"); src=f[1]
    if src=="bang": return "C bang-join"
    if h[0] in ("mx","pn"): return "B call-part-declared-before"
    if h[0]=="io": return "D made-value-task"
    if "fd" in h: return "A text-find"
    return "?"
def kind(i):
    s=i.split(":")[1]
    return {"own":"owner","fld":"owner","slc":"owner","held":"write view","bang":"write view","call":"call given an owner","cview":"call given a read view","self":"read view (?@)","qpar":"read view (?Box param)","temp":"made value","tel":"made value","tch":"made value"}.get(s,s)
out={}
for name in ("m-main","m-off","m-on"):
    V=load(S+"/res/"+name)
    acc=set(i for i,e in V.items() if e==[])
    c2=set(i for i in rows if i in V and V[i]==[] and not i.startswith(("part.","parm.","loop:","trap:")) or (i in V and V[i]==[] and i.startswith(("part.","parm.","loop:","trap:"))))
    c2=set(i for i in V if V[i]==[] and rows[i]["want"]=="MARK")
    out[name]=c2
    print(name, "checked", len(V), "of", len(rows), "class2", len(c2), "| vs known 388: same", len(c2&k388), "only-run", len(c2-k388), "only-known", len(k388-c2))
CH={n:set(load(S+"/res/"+n)) for n in ("m-main","m-off","m-on")}
com=CH["m-main"]&CH["m-off"]&CH["m-on"]
print("common checked", len(com))
for a,b in (("m-main","m-off"),("m-off","m-on"),("m-main","m-on")):
    print(a,"vs",b,": only",a,len((out[a]-out[b])&com),"only",b,len((out[b]-out[a])&com))
on=out["m-on"]&com
onp=set(i for i in on if w1.get(i)=="MARK")
print("flag on, accepted, B+ wants MARK:", len(on), "; of them projection wants MARK (class 2 under 0.7.4):", len(onp), collections.Counter(w1.get(i) for i in on))
print("on class2(proj) not in main class2:", sorted(onp-out["m-main"])[:20])
print("main class2 not accepted on flag:", sorted((out["m-main"]&com)-on)[:20])
print("main class2 in common:", len(out["m-main"]&com), "on-proj-class2 & main class2:", len(onp&out["m-main"]))
cc=collections.Counter((cause(i),kind(i)) for i in onp); [print("  onp",k,v) for k,v in sorted(cc.items())]
# 345 split
for title,S_ in (("345",k345),("388",k388)):
    c=collections.Counter((cause(i),kind(i),w1[i]) for i in S_)
    print("==",title); [print(" ",k,v) for k,v in sorted(c.items())]
json.dump({k:sorted(v) for k,v in out.items()}, open(S+"/res/class2.json","w"))
