import collections,hashlib,json,os,shutil,statistics,struct,subprocess,sys,time
W=os.path.abspath(sys.argv[1]);NAMES=sys.argv[2:];NT=os.name=="nt";B=16384;PP=64;BLOCKS=32768
def bstr(x):return b"%d:"%len(x)+x
def make():
    pieces=b"";whole=hashlib.sha256()
    with open(f"{W}/data","wb") as d,open(f"{W}/wire","wb") as w:
        for p in range(BLOCKS//PP):
            blocks=[hashlib.shake_128(struct.pack(">I",p*PP+b)).digest(B) for b in range(PP)];piece=b"".join(blocks)
            pieces+=hashlib.sha1(piece).digest();whole.update(piece);d.write(piece)
            if not NT:w.write(b"".join(struct.pack(">IBII",9+B,7,p,b*B)+x for b,x in enumerate(blocks)))
    open(f"{W}/v1.torrent","wb").write(b"d4:infod6:lengthi%de4:name4:data12:piece lengthi%de6:pieces"%(BLOCKS*B,PP*B)+bstr(pieces)+b"ee")
    return whole.hexdigest()
def seeders(rates):
    if NT:
        ps=[subprocess.Popen([sys.executable,"temporary/seed.py",f"{W}/data",str(21000+i),str(r),str(PP)],stdout=subprocess.PIPE,text=True) for i,r in enumerate(rates)]
    else:ps=[subprocess.Popen([f"{W}/seeder",f"{W}/wire","1024","0","1","21000",*map(str,rates)],stdout=subprocess.PIPE,text=True)]
    for p in ps:assert p.stdout.readline().strip()=="ready"
    return ps
def stop(ps):
    for p in ps:p.terminate()
    for p in ps:p.communicate()
def run(name,at,peers):
    out=os.path.join(at,name);shutil.rmtree(out,ignore_errors=True);os.makedirs(out)
    env=dict(os.environ);log=f"{W}/log";cmd=[f"{W}/client-{name}"+(".exe" if NT else ""),"finish","1000",f"{W}/v1.torrent",os.path.join(out,"data"),f"{W}/resume","new",str(peers)]
    if os.path.exists(log):os.unlink(log)
    if not NT:env.update(LD_PRELOAD=f"{W}/disk.so",DISK_LOG=log);cmd=["/usr/bin/time","-f","RSS %M"]+cmd
    a=time.time();p=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env);peak=0
    if NT:
        import psutil
        q=psutil.Process(p.pid)
        while p.poll() is None and time.time()-a<300:
            try:peak=max(peak,q.memory_info().peak_wset/2**20)
            except psutil.Error:break
            time.sleep(.01)
    try:o,e=p.communicate(timeout=300)
    except subprocess.TimeoutExpired:p.kill();o,e=p.communicate()
    if not o.startswith("complete"):print("FAIL",at,peers,name,p.returncode,o[-200:],e[-300:].replace("\n"," "),flush=True);return None
    if not NT:peak=int(e.split("RSS ")[1].split()[0])/1024;subprocess.run(["sync","-f",out],check=True)
    total=time.time()-a;h=hashlib.sha256()
    with open(os.path.join(out,"data"),"rb") as f:
        while x:=f.read(1<<22):h.update(x)
    if h.hexdigest()!=WANT:print("FAIL different bytes",at,peers,name,flush=True);return None
    shutil.rmtree(out);return float(o.split()[1]),total,peak,int(open(log).read().split()[0]) if os.path.exists(log) else 0
WANT=make();mixed=[500]*40+[4000]*20
CASES=[("4 peers, 100 MB/s",[25000]*4),("4 peers, no limit",[0]*4),("30 peers, 100 MB/s",[3334]*30),("30 peers, no limit",[0]*30),("60 peers, 20 at 4 MB/s and 40 at 0.5 MB/s",mixed)]
print("| Folder | Case | Engine | Good | Seconds, median (min to max) | With the flush | Peak MiB (max) | Writes |\n|---|---|---|---|---|---|---|---|",flush=True)
for item in os.environ["TARGETS"].split(","):
    label,at,rounds=item.split("=");rounds=int(rounds)
    for case,rates in CASES[:1]:
        rows=collections.defaultdict(list)
        for i in range(rounds):
            for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
                s=seeders(rates);r=run(n,at,len(rates));stop(s)
                if r:rows[n].append(r);print("RUN",n,i,round(r[0],2),flush=True)
        for n in NAMES:
            g=list(zip(*rows[n])) or [[0]]*4;m=statistics.median
            print(f"| {label} | {case} | {n} | {len(rows[n])}/{rounds} | {m(g[0]):.2f} ({min(g[0]):.2f} to {max(g[0]):.2f}) | {m(g[1]):.2f} | {m(g[2]):.1f} ({max(g[2]):.1f}) | {m(g[3]):.0f} |",flush=True)
