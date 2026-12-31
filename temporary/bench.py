import hashlib,json,os,statistics,struct,subprocess,sys,time
B=16384; W=os.path.abspath(sys.argv[1]); ROUNDS=int(sys.argv[2]); NAMES=sys.argv[3:]
MB=1000
SC={
 "1 local":(8192,0,[0]),
 "4 local":(8192,0,[0]*4),
 "30 local":(8192,0,[0]*30),
 "30 at 3 MB/s, 50 ms":(2048,50,[3*MB]*30),
}
SC={k:v for k,v in SC.items() if any(k.startswith(c) for c in os.environ.get('CAS','').split('|'))}
PIECE=1024
def merkle(l,size):
    zero=b"\0"*32; n=len(l)
    l=list(l)+[zero]*(size-n)
    while len(l)>1: l=[hashlib.sha256(l[i]+l[i+1]).digest() for i in range(0,len(l),2)]
    return l[0]
def make(blocks):
    pp=PIECE*1024//B; data=[hashlib.shake_128(struct.pack(">I",b)).digest(B) for b in range(blocks)]
    with open(f"{W}/d{blocks}","wb") as f: f.writelines(data)
    with open(f"{W}/w{blocks}","wb") as f:
        for b,d in enumerate(data): f.write(struct.pack(">IBII",9+B,7,b//pp,b%pp*B)+d)
    size=blocks*B; n=blocks//pp; pc=PIECE*1024
    h=b"".join(hashlib.sha1(b"".join(data[i*pp:(i+1)*pp])).digest() for i in range(n))
    open(f"{W}/v1-{blocks}","wb").write(b"d4:infod6:lengthi%de4:name4:data12:piece lengthi%de6:pieces%d:"%(size,pc,len(h))+h+b"ee")
    layer=[merkle([hashlib.sha256(d).digest() for d in data[i*pp:(i+1)*pp]],pp) for i in range(n)]
    pad=merkle([b"\0"*32]*pp,pp); m=1
    while m<n: m*=2
    root=merkle(layer+[pad]*(m-n),m)
    open(f"{W}/v2-{blocks}","wb").write(b"d4:infod9:file treed4:datad0:d6:lengthi%de11:pieces root32:"%size+root+b"eee12:meta versioni2e4:name4:data12:piece lengthi%dee12:piece layersd32:"%pc+root+b"%d:"%(32*n)+b"".join(layer)+b"ee")
def once(name,ver,sc,honors):
    blocks,rtt,rates=SC[sc]
    s=subprocess.Popen([f"{W}/seeder",f"{W}/w{blocks}",str(PIECE),str(rtt),str(honors),"21000",*map(str,rates)],stdout=subprocess.PIPE,text=True)
    assert s.stdout.readline().strip()=="ready"
    out=f"/dev/shm/out/{name}"; subprocess.run(["rm","-rf",out]); os.makedirs(out)
    cmd=["/usr/bin/time","-f","RSS %M CPU %U %S",f"{W}/client-{name}","tcp",f"{W}/{ver}-{blocks}",out+"/data",*[str(21000+i) for i in range(len(rates))]]
    try:
        r=subprocess.run(cmd,capture_output=True,text=True,timeout=60)
        found=[os.path.join(d,f) for d,_,fs in os.walk(out) for f in fs]
        ok=r.returncode==0 and len(found)==1 and subprocess.run(["cmp","-s",found[0],f"{W}/d{blocks}"]).returncode==0
        err='code '+str(r.returncode)+' '+r.stderr+str(found)
    except subprocess.TimeoutExpired as e: ok=False; err='timeout '+str(e.stderr)+str(e.stdout)
    s.terminate(); line=json.loads(s.stdout.readline()); s.wait()
    if not ok: print("ECHEC",name,ver,sc,honors,err,line,flush=True); return None
    t=r.stderr.split("RSS ")[1].split()
    line.update(rss=int(t[0])/1024,cpu=1000*(float(t[2])+float(t[3])),all_ms=1000*json.loads(r.stdout)["seconds"])
    return line
for b in {v[0] for v in SC.values()}: make(b)
print("| Peers | Version | Engine | From start ms, median (min to max) | From first request ms | Peak MiB | CPU ms | Peers that sent | Runs |"); print("|---|---|---|---|---|---|---|---|---|")
for sc in SC:
    for ver in os.environ.get("VER","v2").split():
        got={n:[] for n in NAMES}
        for r in range(ROUNDS):
            for n in NAMES[r%len(NAMES):]+NAMES[:r%len(NAMES)]:
                x=once(n,ver,sc,1)
                if x: got[n].append(x)
        for n in NAMES:
            g=got[n]
            if not g: print(f"| {sc} | {ver} | {n} | - | - | - | - | - | 0 |"); continue
            m=lambda key: statistics.median(x[key] for x in g)
            print(f"| {sc} | {ver} | {n} | {m('all_ms'):.0f} ({min(x['all_ms'] for x in g):.0f} to {max(x['all_ms'] for x in g):.0f}) | {m('total_ms'):.0f} | {m('rss'):.1f} | {m('cpu'):.0f} | {m('used'):.0f} | {len(g)} |",flush=True)
