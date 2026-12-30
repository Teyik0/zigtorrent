import hashlib,os,shutil,struct,subprocess,sys,time
W=os.path.abspath(sys.argv[1]);MINUTES=float(sys.argv[2]);NAMES=sys.argv[3:];B=16384;PP=64;PIECES=256;FILES=1024;PEERS=8;exe=".exe" if os.name=="nt" else ""
SIZE=PIECES*PP*B//FILES
def bstr(x):return b"%d:"%len(x)+x
def make():
    pieces=b""
    with open(f"{W}/data","wb") as d:
        for p in range(PIECES):
            piece=b"".join(hashlib.shake_128(struct.pack(">I",p*PP+b)).digest(B) for b in range(PP))
            pieces+=hashlib.sha1(piece).digest();d.write(piece)
    files=b"".join(b"d6:lengthi%de4:pathl8:file%04dee"%(SIZE,i) for i in range(FILES))
    open(f"{W}/many.torrent","wb").write(b"d4:infod5:filesl"+files+b"e4:name4:data12:piece lengthi%de6:pieces"%(PP*B)+bstr(pieces)+b"ee")
def same(out):
    with open(f"{W}/data","rb") as d:
        for i in range(FILES):
            with open(f"{out}/file{i:04d}","rb") as f:
                if f.read()!=d.read(SIZE):return False
    return True
def run(name,i):
    out=f"{W}/out-{name}";shutil.rmtree(out,ignore_errors=True)
    s=[subprocess.Popen([sys.executable,"temporary/seed.py",f"{W}/data",str(21000+k),"4000",str(PP)],stdout=subprocess.PIPE,text=True) for k in range(PEERS)]
    for p in s:assert p.stdout.readline().strip()=="ready"
    p=subprocess.Popen([f"{W}/client-{name}{exe}","pause","0",f"{W}/many.torrent",out,f"{W}/resume","new",str(PEERS)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    try:o,e=p.communicate(timeout=180);end=o.split()
    except subprocess.TimeoutExpired:p.kill();o,e=p.communicate();end=[]
    for x in s:x.kill();x.communicate()
    took=[int(l.split()[-2]) for l in e.splitlines() if l.startswith("pause ") and l.endswith(" ms")]
    slow=[t for t in took if t>1000];TOOK[name]+=took
    good=bool(end) and end[0]=="complete" and same(out)
    print("RESULT",name,i,"good" if good else "FAIL",end[:6] or "no end after 180 s","pauses over 1 s:",slow,"" if good else e[-400:].replace("\n"," "),flush=True)
    return good,int(end[4]) if len(end)>4 else 0,slow,int(end[2]) if len(end)>4 else 180000
TOOK={n:[] for n in NAMES};make();total={n:[0,0,0,[],0] for n in NAMES};finish=time.time()+MINUTES*60;i=0
load=subprocess.Popen([sys.executable,"-c","import os,sys\nb=os.urandom(1<<20)\nwhile True:\n    with open(sys.argv[1],'wb') as f:\n        for _ in range(32):f.write(b);f.flush();os.fsync(f.fileno())",f"{W}/load"])
while time.time()<finish:
    for n in NAMES[i%len(NAMES):]+NAMES[:i%len(NAMES)]:
        good,pauses,slow,longest=run(n,i);t=total[n];t[0]+=1;t[1]+=good;t[2]+=pauses;t[3]+=slow;t[4]=max(t[4],longest)
    i+=1
load.kill()
print("| Engine | Transfers | Good | Pauses | Over 1 s | Over 5 s | Longest ms | Median ms | 99 % ms | Over 50 ms |\n|---|---|---|---|---|---|---|---|---|---|")
for n,t in total.items():print(f"| {n} | {t[0]} | {t[1]} | {t[2]} | {len(t[3])} | {sum(x>5000 for x in t[3])} | {t[4]} | {sorted(TOOK[n]+[0])[len(TOOK[n])//2]} | {sorted(TOOK[n]+[0])[len(TOOK[n])*99//100]} | {sum(x>50 for x in TOOK[n])} |",flush=True)
