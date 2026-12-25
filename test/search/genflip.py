# genflip.py OUT N SEED ...: genkeep.py's programs with the wants of the first pair exchanged: the judge must report one CONTROL REFUSED and one MISSED
import subprocess,sys,os,glob
subprocess.run([sys.executable,os.path.dirname(os.path.abspath(__file__))+'/genkeep.py']+sys.argv[1:],check=True); d=sys.argv[1]
a=sorted(glob.glob(d+'/*a.rig'))[0]; k=sorted(glob.glob(d+'/*b.rig'))[0]
for f,x,y in ((a,'accept','reject'),(k,'reject','accept')): s=open(f).read(); assert f'# want: {x}' in s; open(f,'w').write(s.replace(f'# want: {x}',f'# want: {y}',1))
