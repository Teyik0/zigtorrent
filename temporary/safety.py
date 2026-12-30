import collections,hashlib,json,os,random,re,shutil,signal,statistics,struct,subprocess,sys,time
W=os.path.abspath(sys.argv[1]);WHAT=sys.argv[2];ROUNDS=int(sys.argv[3]);NAMES=sys.argv[4:]
B=16384;PP=64;BLOCKS=8192;SHM="/dev/shm/safety";FULL="/mnt/full"
random.seed(7)
def merkle(l,size):
    l=list(l)+[b"\0"*32]*(size-len(l))
    while len(l)>1:l=[hashlib.sha256(l[i]+l[i+1]).digest() for i in range(0,len(l),2)]
    return l[0]
def bstr(x):return b"%d:"%len(x)+x
def make():
    data=[hashlib.shake_128(struct.pack(">I",b)).digest(B) for b in range(BLOCKS)]
    open(f"{W}/data","wb").write(b"".join(data))
    with open(f"{W}/wire","wb") as f:
        for b,d in enumerate(data):f.write(struct.pack(">IBII",9+B,7,b//PP,b%PP*B)+d)
    layer=[merkle([hashlib.sha256(d).digest() for d in data[i:i+PP]],PP) for i in range(0,BLOCKS,PP)]
    for name,files in (("single",["data"]),("multi",["a","b","c","d"])):
        n=len(layer)//len(files);tree=b"";layers={}
        for i,f in enumerate(files):
            part=layer[i*n:(i+1)*n];root=merkle(part,n);layers[root]=b"".join(part)
            tree+=bstr(f.encode())+b"d0:d6:lengthi%de11:pieces root32:"%(n*PP*B)+root+b"ee"
        info=b"d9:file treed"+tree+b"e12:meta versioni2e4:name4:data12:piece lengthi%dee"%(PP*B)
        open(f"{W}/{name}.torrent","wb").write(b"d4:info"+info+b"12:piece layersd"+b"".join(bstr(k)+bstr(v) for k,v in sorted(layers.items()))+b"ee")
class Seeders:
    def __init__(self,peers,corrupt=0):
        self.p=subprocess.Popen([f"{W}/seeder",f"{W}/wire","1024","0","1","21000",*["0"]*peers],stdout=subprocess.PIPE,text=True,env={**os.environ,"CORRUPT":str(corrupt)})
        assert self.p.stdout.readline().strip()=="ready"
    def stop(self):
        self.p.terminate();line=json.loads(self.p.stdout.readline());self.p.wait();return line
def same(out):
    files=sorted(os.path.join(d,f) for d,_,fs in os.walk(out) for f in fs)
    whole=hashlib.sha256()
    for f in files:whole.update(open(f,"rb").read())
    return whole.hexdigest()==WANT,[os.path.relpath(f,out) for f in files]
def client(name,mode,step,kind,out,state,peers,disk,timer=False,log=None):
    env={**os.environ,"LD_PRELOAD":f"{W}/disk.so",**{k:str(v) for k,v in disk.items()}}
    if log:env["DISK_LOG"]=log
    cmd=[f"{W}/client-{name}",mode,str(step),f"{W}/{kind}.torrent",out+"/data",f"{W}/resume-{name}",state,str(peers)]
    if timer:cmd=["/usr/bin/time","-f","RSS %M CPU %U %S"]+cmd
    return subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
STACKS=[int(os.environ.get("STACKS","0"))]
def finish(p,limit=60):
    try:
        try:o,e=p.communicate(timeout=6)
        except subprocess.TimeoutExpired:
            if STACKS[0]:
                STACKS[0]-=1;g=subprocess.run(["sudo","gdb","-p",str(p.pid),"-batch","-ex","set print frame-arguments none","-ex","thread apply all bt 14"],capture_output=True,text=True).stdout
                print("STACK begin");print("\n".join("STACK "+l[:170] for l in g.splitlines() if l.startswith(("Thread","#"))),flush=True)
            o,e=p.communicate(timeout=limit-6)
    except subprocess.TimeoutExpired:p.kill();p.communicate();return "hang",""
    return (o.split()[0] if p.returncode==0 and o else f"exit {p.returncode}"),(o+e)[-600:]
def fresh(out,name):
    shutil.rmtree(out,ignore_errors=True);os.makedirs(out)
    for f in (f"{W}/resume-{name}",f"{W}/resume-{name}.new"):
        if os.path.exists(f):os.unlink(f)
DISK={"DISK_MBPS":400}
def corrupt(name,kind,peers,i):
    out=SHM+"/"+name;fresh(out,name);bad=1 if peers<10 else 3
    s=Seeders(peers,bad);r,t=finish(client(name,"finish",1000,kind,out,"new",peers,{}));l=s.stop();ok,files=same(out)
    return r=="complete" and ok,f"{r} same={ok} {files} {t} {l}",{"corrupt blocks sent":l["wrong"],"blocks sent":l["sent"]}
def stopped(name,kind,peers,i,how,bad=0):
    out=SHM+"/"+name;fresh(out,name);s=Seeders(peers,bad);at=random.uniform(.05,.4)
    if how=="close":r,t=finish(client(name,"close",int(at*1000),kind,out,"new",peers,DISK));first=r in("closed","complete")
    else:
        p=client(name,"save",4,kind,out,"new",peers,DISK);time.sleep(at)
        p.send_signal(signal.SIGKILL);p.communicate();r="killed";t="";first=True
    l=s.stop();saved=os.path.exists(f"{W}/resume-{name}")
    if i%2 and saved:os.unlink(f"{W}/resume-{name}");saved=False
    s=Seeders(peers);r2,t2=finish(client(name,"finish",1000,kind,out,"again",peers,{}));l2=s.stop();ok,files=same(out)
    note={("blocks lost, with resume data" if saved else "blocks lost, without"):l2["sent"]-8192+l["unique"],"blocks before stop":l["unique"]}
    return first and r2=="complete" and ok,f"{r}/{r2} saved={saved} same={ok} {files} {t} {t2} {l} {l2}",note
def pause(name,kind,peers,i):
    out=SHM+"/"+name;fresh(out,name);s=Seeders(peers)
    r,t=finish(client(name,"pause",random.randint(5,40),kind,out,"new",peers,DISK));l=s.stop();ok,files=same(out)
    return r=="complete" and ok,f"{r} same={ok} {files} {t} {l}",{"blocks sent":l["sent"]}
def full(name,kind,peers,i):
    subprocess.run(["sudo","mount","-o","remount,size=64m",FULL],check=True)
    out=FULL+"/"+name;fresh(out,name);s=Seeders(peers);a=time.time()
    r,t=finish(client(name,"save",4,kind,out,"new",peers,{}));took=time.time()-a;s.stop()
    subprocess.run(["sudo","mount","-o","remount,size=300m",FULL],check=True)
    s=Seeders(peers);r2,t2=finish(client(name,"finish",1000,kind,out,"again",peers,{}));l=s.stop();ok,files=same(out);shutil.rmtree(out)
    return r not in("complete","hang") and not r.startswith("exit") and r2=="complete" and ok,f"{r}/{r2} same={ok} {files} {t} {t2}",{"first error "+r:1,"seconds to error":took,"blocks sent again":l["sent"]}
def slow(name,kind,peers,i,disk):
    out=SHM+"/"+name;fresh(out,name);s=Seeders(peers)
    r,t=finish(client(name,"finish",1000,kind,out,"new",peers,disk));l=s.stop();ok,files=same(out)
    return r=="complete" and ok,f"{r} same={ok} {files} {t} {l}",{"seconds":float(t.split()[1]) if r=="complete" else 60,"blocks sent":l["sent"]}
CASES={"20 MB/s":lambda *a:slow(*a,{"DISK_MBPS":20}),"50 ms per write":lambda *a:slow(*a,{"DISK_LATENCY_US":50000}),"corrupt":corrupt,"pause":pause,"full":full,"close":lambda *a:stopped(*a,"close"),"kill":lambda *a:stopped(*a,"kill"),"kill+corrupt":lambda *a:stopped(*a,"kill",1)}
def speed():
    print("| Disk | Peers | Engine | Time ms, median (min to max) | Peak MiB | CPU ms | Writes at once | Runs |\n|---|---|---|---|---|---|---|---|")
    for label,disk in (("no limit",{}),("100 MB/s, one write at a time",{"DISK_MBPS":100}),("400 MB/s, one write at a time",{"DISK_MBPS":400}),("5 ms per write, several at once",{"DISK_LATENCY_US":5000}),("50 ms per write, several at once",{"DISK_LATENCY_US":50000})):
        for peers in (4,30):
            rows=collections.defaultdict(list)
            for i in range(ROUNDS):
                for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
                    out=SHM+"/"+n;fresh(out,n);s=Seeders(peers);log=f"{W}/log-{n}"
                    p=client(n,"finish",1000,"single",out,"new",peers,disk,True,log)
                    o,e=p.communicate(timeout=120);s.stop();ok,_=same(out)
                    if not ok or not o.startswith("complete"):print("FAIL",label,peers,n,o,e[-300:],flush=True);continue
                    m=e.split("RSS ")[1].split();rows[n].append((1000*float(o.split()[1]),int(m[0])/1024,1000*(float(m[2])+float(m[3])),int(open(log).read().split()[1])))
            for n in NAMES:
                g=list(zip(*rows[n]))
                if g:print(f"| {label} | {peers} | {n} | {statistics.median(g[0]):.0f} ({min(g[0]):.0f} to {max(g[0]):.0f}) | {statistics.median(g[1]):.1f} | {statistics.median(g[2]):.0f} | {max(g[3])} | {len(g[0])} |",flush=True)
make();WANT=hashlib.sha256(open(f"{W}/data","rb").read()).hexdigest()
if WHAT=="speed":speed();sys.exit()
print("| Case | Torrent | Peers | Engine | Passed | Notes (medians) |\n|---|---|---|---|---|---|")
for case in WHAT.split(","):
    for kind in ("single","multi"):
        for peers in (4,30):
            good=collections.Counter();notes=collections.defaultdict(lambda:collections.defaultdict(list));shown=collections.Counter()
            for i in range(ROUNDS):
                for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
                    ok,text,note=CASES[case](n,kind,peers,i);good[n]+=ok
                    for k,v in note.items():notes[n][k].append(v)
                    if not ok and shown[n]<3:shown[n]+=1;print("FAIL",case,kind,peers,n,i,text.replace("\n"," "),flush=True)
            for n in NAMES:print(f"| {case} | {kind} | {peers} | {n} | {good[n]}/{ROUNDS} | "+", ".join(f"{k}: {round(statistics.median(v),2)} ({len(v)})" for k,v in notes[n].items())+" |",flush=True)
