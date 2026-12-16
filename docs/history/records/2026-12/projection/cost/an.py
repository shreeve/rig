# an.py stat.out: per label mean/median, and for each arm vs mainA the paired-by-round % difference with a 95% CI
# (t, n-1 df) for instructions, task-clock and peak RSS. A/A = mainA2 vs mainA.
import sys, statistics as st, math
from collections import defaultdict
T={14:2.145,15:2.131,16:2.120,19:2.093,20:2.086,24:2.064,29:2.045}
rows=defaultdict(list)
for l in open(sys.argv[1]):
    p=l.split()
    if len(p)<5: continue
    rows[p[0]].append((float(p[1]),float(p[2]),float(p[3])*1000,float(p[4])))
def ci(xs):
    n=len(xs); m=st.mean(xs); s=st.stdev(xs) if n>1 else 0; t=T.get(n-1,2.1)
    return m, t*s/math.sqrt(n)
for pre in ('', 'wl-'):
    base=rows[pre+'mainA']
    print(f"== {'workload' if pre else 'Trig'}: mainA median ins {st.median(x[0] for x in base)/1e9:.4f}G, task-clock {st.median(x[1] for x in base):.0f} ms, wall {st.median(x[2] for x in base):.0f} ms, RSS {st.median(x[3] for x in base)/1024:.1f} MB, n={len(base)}")
    for lab in sorted(k for k in rows if (k.startswith('wl-') if pre else not k.startswith('wl-'))):
        r=rows[lab]; n=min(len(r),len(base))
        out=[]
        for j,name in ((0,'ins'),(1,'tclk'),(3,'rss')):
            d=[100*(r[i][j]/base[i][j]-1) for i in range(n)]
            m,h=ci(d); out.append(f"{name} {m:+.3f}±{h:.3f}%")
        mins=min(x[0] for x in r)/min(x[0] for x in base)*100-100
        print(f"  {lab:12} n={len(r):2} tclk {st.median(x[1] for x in r):6.0f}ms  rss {st.median(x[3] for x in r)/1024:6.1f}MB  " + "  ".join(out) + f"  fewest {mins:+.3f}%")
