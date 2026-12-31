import random,signal,subprocess,sys,os,re,threading,collections,shutil,time,multiprocessing
S=os.path.dirname(os.path.abspath(__file__)); B=S+"/../cutbin/"+sys.argv[5]+"/bin/zigtorrent"; FX=S+"/fx"
rounds,par,burn=map(int,sys.argv[1:4]); h=open(FX+"/v2.hash").read().strip()
res=collections.Counter(); lock=threading.Lock(); logs=open(S+"/fails-"+sys.argv[5]+".log","a")
def stall(p):
    while p.poll() is None:
        time.sleep(random.uniform(0,.004))
        try:
            p.send_signal(signal.SIGSTOP); time.sleep(random.uniform(.005,.06)); p.send_signal(signal.SIGCONT)
        except ProcessLookupError: return
def one(i):
    d=f"{S}/run/{sys.argv[5]}{i}"; shutil.rmtree(d,ignore_errors=True); os.makedirs(d)
    s=subprocess.Popen([B,"seed-v2",FX+"/v2.torrent","127.0.0.1:0",FX+"/expected","30000","3","--transport=utp"],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    line=s.stdout.readline(); addr=line.split()[-1]
    c=subprocess.Popen([B,"magnet-v2",f"magnet:?xt=urn:btmh:1220{h}&x.pe={addr}",d+"/download","30000","--transport=utp"],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    for p,on in ((s,"s" in sys.argv[4]),(c,"c" in sys.argv[4])):
        if on: threading.Thread(target=stall,args=(p,),daemon=True).start()
    c.stderr_text=c.communicate()[1]
    try: _,err=s.communicate(timeout=40)
    except subprocess.TimeoutExpired: s.kill(); _,err=s.communicate(); err+="TIMEOUT"
    last=lambda t:(re.findall(r"error: (\w+)",t) or ["ok"])[-1]; key=("client",last(c.stderr_text),"seed",last(err))
    traces=[l for l in (err+c.stderr_text).splitlines() if "TRACE" in l]
    with lock:
        res[key]+=1
        for l in traces: res[re.sub(r"(late_us|budget_us|base|next|rst_ack|rst_seq|receive_ack|unread)=\d+","",l)]+=1
        if s.returncode or c.returncode: logs.write(f"== {i} {key}\nSEED {err}\nCLIENT {c.stderr_text}\n"); logs.flush()
    shutil.rmtree(d,ignore_errors=True)
def spin():
    while True: pass
if __name__=="__main__":
    ps=[multiprocessing.Process(target=spin,daemon=True) for _ in range(burn)]
    [p.start() for p in ps]
    it=iter(range(rounds)); 
    def w():
        while True:
            with lock: i=next(it,None)
            if i is None: return
            one(i)
    ts=[threading.Thread(target=w) for _ in range(par)]; [t.start() for t in ts]; [t.join() for t in ts]
    for k,v in res.most_common(): print(v,k)
    [p.terminate() for p in ps]
