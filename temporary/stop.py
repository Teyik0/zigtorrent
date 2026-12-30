import collections,hashlib,json,os,random,shutil,socket,statistics,struct,subprocess,sys,threading,time
W=os.path.abspath(sys.argv[1]);KIND=sys.argv[2];ROUNDS=int(sys.argv[3]);NAMES=sys.argv[4:]
B=16384;PP=64;BLOCKS=8192;PEERS=30;LIMIT=int(os.environ.get('LIMIT_S','20'));EXE=".exe" if os.name=="nt" else ""
random.seed(11)
def merkle(l,size):
    l=list(l)+[b"\0"*32]*(size-len(l))
    while len(l)>1:l=[hashlib.sha256(l[i]+l[i+1]).digest() for i in range(0,len(l),2)]
    return l[0]
def bstr(x):return b"%d:"%len(x)+x
def make_kinds():
    global DATA
    DATA=data=[hashlib.shake_128(struct.pack(">I",b)).digest(B) for b in range(BLOCKS)]
    pieces=b"".join(hashlib.sha1(b"".join(data[i:i+PP])).digest() for i in range(0,BLOCKS,PP))
    layer=[merkle([hashlib.sha256(d).digest() for d in data[i:i+PP]],PP) for i in range(0,BLOCKS,PP)]
    root=merkle(layer,len(layer));size=b"i%de"%(BLOCKS*B);piece=b"i%de"%(PP*B)
    tree=b"9:file treed"+b"4:datad0:d6:length"+size+b"11:pieces root32:"+root+b"eee"
    tail=b"12:piece layersd"+bstr(root)+bstr(b"".join(layer))+b"ee"
    head=b"6:length"+size
    old=b"4:name4:data12:piece length"+piece+b"6:pieces"+bstr(pieces)
    open(f"{W}/v1.torrent","wb").write(b"d4:infod"+head+old+b"ee")
    open(f"{W}/v2.torrent","wb").write(b"d4:infod"+tree+b"12:meta versioni2e4:name4:data12:piece length"+piece+b"e"+tail)
    open(f"{W}/hybrid.torrent","wb").write(b"d4:infod"+tree+head+b"12:meta versioni2e"+old+b"e"+tail)
def take(c,n):
    b=b""
    while len(b)<n:
        d=c.recv(n-len(b))
        if not d:raise ConnectionError
        b+=d
    return b
def serve(c,port):
    try:
        c.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1);h=take(c,68)
        c.sendall(h[:20]+bytes([0,0,0,0,0,0,0,4])+h[28:48]+b"-FS0001-%012d"%port+b"\0\0\0\1\x0e\0\0\0\1\1")
        buf=bytearray()
        while True:
            d=c.recv(65536)
            if not d:return
            buf+=d;at=0;out=[]
            while len(buf)-at>=4:
                n=struct.unpack_from(">I",buf,at)[0]
                if len(buf)-at<n+4:break
                if n==13 and buf[at+4]==6:
                    i,o,_=struct.unpack_from(">III",buf,at+5);out.append(struct.pack(">IBII",9+B,7,i,o)+DATA[i*PP+o//B])
                at+=4+n
            del buf[:at]
            for f in out:c.sendall(f)
    except OSError:pass
    finally:c.close()
def listen(port):
    s=socket.socket()
    if os.name!="nt":s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
    s.bind(("0.0.0.0",port));s.listen(16)
    def loop():
        while True:
            c,_=s.accept();threading.Thread(target=serve,args=(c,port),daemon=True).start()
    threading.Thread(target=loop,daemon=True).start()
def one(name,mode):
    out=f"{W}/out-{name}";shutil.rmtree(out,ignore_errors=True);os.makedirs(out,exist_ok=True)
    env=dict(os.environ)
    if os.path.exists(f"{W}/disk.so"):env.update(LD_PRELOAD=f"{W}/disk.so",DISK_MBPS=os.environ.get("DISK_SPEED","400"))
    p=subprocess.Popen([f"{W}/client-{name}{EXE}",mode,str(random.randint(3,85)),f"{W}/{KIND}.torrent",out+"/data",str(PEERS)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
    try:o,e=p.communicate(timeout=LIMIT);late=False
    except subprocess.TimeoutExpired:p.kill();o,e=p.communicate();late=True
    lines=[l.split() for l in o.splitlines()]
    answered=[l for l in lines if l[0]=="answered"]
    if not answered:return ("early" if lines else f"no answer in {LIMIT} s" if late else f"exit {p.returncode} {e[-200:]}"),None
    ms=int(answered[0][2])/1000
    if mode in("pause","webseed"):
        if late:return f"not finished {LIMIT} s after the start",ms
        if ["resumed","complete"]!=lines[-1][:2]:return " ".join(lines[-1])+f" exit {p.returncode}",ms
        files=[os.path.join(d,f) for d,_,fs in os.walk(out) for f in fs if f=="data"]
        if len(files)!=1:return f"{len(files)} files",ms
        with open(files[0],"rb") as f:
            if hashlib.sha256(f.read()).hexdigest()!=WANT:return "different bytes",ms
    elif p.returncode:return f"exit {p.returncode} {e[-200:]}",ms
    return "ok",ms
make_kinds();WANT=hashlib.sha256(b"".join(DATA)).hexdigest()
for i in range(PEERS):listen(21000+i)
print("| Torrent | Call | Engine | Answers under 5 s | Median ms | Max ms | Other results |\n|---|---|---|---|---|---|---|",flush=True)
bad=0
for mode in ("pause","webseed","remove","close"):
    times=collections.defaultdict(list);other=collections.defaultdict(collections.Counter)
    for i in range(ROUNDS):
        for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
            for _ in range(10):
                r,ms=one(n,mode)
                if r!="early":break
            if ms is not None:times[n].append(ms)
            if r!="ok":other[n][r.replace("\n"," ").replace("|","/")]+=1
    for n in NAMES:
        t=times[n];fast=sum(x<5000 for x in t)
        if n=="fix" and (fast<ROUNDS or other[n]):bad=1
        print(f"| {KIND} | {mode} | {n} | {fast}/{ROUNDS} | {statistics.median(t) if t else 0:.1f} | {max(t) if t else 0:.1f} | {dict(other[n]) or ''} |",flush=True)
print("RESULT","FAIL" if bad else "PASS");sys.exit(bad)
