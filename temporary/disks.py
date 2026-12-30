import collections,hashlib,os,shutil,statistics,struct,subprocess,sys
W=os.path.abspath(sys.argv[1]);ROUNDS=int(sys.argv[2]);NAMES=sys.argv[3:];B=16384;PP=64;BLOCKS=16384;SHM="/dev/shm/disks"
def bstr(x):return b"%d:"%len(x)+x
def make():
    pieces=b"";whole=hashlib.sha256()
    with open(f"{W}/wire","wb") as w:
        for p in range(BLOCKS//PP):
            blocks=[hashlib.shake_128(struct.pack(">I",p*PP+b)).digest(B) for b in range(PP)];piece=b"".join(blocks)
            pieces+=hashlib.sha1(piece).digest();whole.update(piece)
            w.write(b"".join(struct.pack(">IBII",9+B,7,p,b*B)+x for b,x in enumerate(blocks)))
    for i in range(4):
        open(f"{W}/t{i}.torrent","wb").write(b"d4:infod6:lengthi%de4:name5:data%d12:piece lengthi%de6:pieces"%(BLOCKS*B,i,PP*B)+bstr(pieces)+b"ee")
    return whole.hexdigest()
def digest(path):
    h=hashlib.sha256()
    with open(path,"rb") as f:
        while x:=f.read(1<<22):h.update(x)
    return h.hexdigest()
def run(name,torrents,peers,rate,disk):
    shutil.rmtree(SHM,ignore_errors=True);os.makedirs(SHM);log=f"{W}/log"
    s=subprocess.Popen([f"{W}/seeder",f"{W}/wire","1024","0","1","21000",*[str(rate)]*(torrents*peers)],stdout=subprocess.PIPE,text=True);assert s.stdout.readline().strip()=="ready"
    env={**os.environ,"LD_PRELOAD":f"{W}/disk.so","DISK_LOG":log,**{k:str(v) for k,v in disk.items()}}
    p=subprocess.Popen(["/usr/bin/time","-f","RSS %M",f"{W}/many-{name}",W,SHM,str(torrents),str(peers)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
    try:o,e=p.communicate(timeout=150)
    except subprocess.TimeoutExpired:subprocess.run(["pkill","-9",f"many-{name}"]);o,e=p.communicate()
    s.terminate();s.communicate()
    if not o.startswith("complete") or any(digest(f"{SHM}/data{i}")!=WANT for i in range(torrents)):
        print("FAIL",name,torrents,peers,rate,disk,o[-200:],e[-300:].replace("\n"," "),flush=True);return None
    return float(o.split()[1]),int(e.split("RSS ")[1].split()[0])/1024,int(open(log).read().split()[0]),e.count("MODE")
WANT=make();fast={};slow={"DISK_LATENCY_US":2000}
flip=lambda ms:{"DISK_LATENCY_US":2000,"DISK_FLIP_MS":ms}
CASES=[("fast",1,4,25000,fast),("fast",1,30,0,fast),("fast",4,15,0,fast),("slow",1,4,25000,slow),("slow",1,30,0,slow),("slow",2,15,0,slow),("slow",4,4,0,slow),("slow",4,15,0,slow),
 ("slow and fast, 50 ms each",1,4,25000,flip(50)),("slow and fast, 500 ms each",1,4,25000,flip(500)),("slow and fast, 50 ms each",1,30,0,flip(50)),("slow and fast, 500 ms each",1,30,0,flip(500))]
print("| Disk | Torrents | Peers each | Engine | Good | Seconds, median (min to max) | Peak MiB (max) | Writes | Mode changes (max) |\n|---|---|---|---|---|---|---|---|---|",flush=True)
for disk,torrents,peers,rate,env in CASES:
    rows=collections.defaultdict(list)
    for i in range(ROUNDS):
        for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
            r=run(n,torrents,peers,rate,env)
            if r:rows[n].append(r)
    for n in NAMES:
        g=list(zip(*rows[n])) or [[0]]*4;m=statistics.median
        print(f"| {disk} | {torrents} | {peers}{f' at {rate//1000} MB/s' if rate else ''} | {n} | {len(rows[n])}/{ROUNDS} | {m(g[0]):.2f} ({min(g[0]):.2f} to {max(g[0]):.2f}) | {m(g[1]):.1f} ({max(g[1]):.1f}) | {m(g[2]):.0f} | {m(g[3]):.0f} ({max(g[3])}) |",flush=True)
