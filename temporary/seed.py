import mmap,os,socket,struct,sys,threading,time
B=16384;PP=int(sys.argv[4]);port=int(sys.argv[2]);rate=int(sys.argv[3])*1000
f=open(sys.argv[1],"rb");data=mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ)
def take(c,n):
    b=b""
    while len(b)<n:
        d=c.recv(n-len(b))
        if not d:raise ConnectionError
        b+=d
    return b
def serve(c):
    try:
        c.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1);h=take(c,68)
        c.sendall(h[:20]+bytes([0,0,0,0,0,0,0,4])+h[28:48]+b"-FS0001-%012d"%port+b"\0\0\0\1\x0e\0\0\0\1\1")
        lock=threading.Condition();queue=[]
        def reader():
            buf=bytearray()
            try:
                while True:
                    d=c.recv(65536)
                    if not d:break
                    buf+=d;at=0
                    with lock:
                        while len(buf)-at>=4:
                            n=struct.unpack_from(">I",buf,at)[0]
                            if len(buf)-at<n+4:break
                            if n==13 and buf[at+4] in(6,8):
                                r=struct.unpack_from(">II",buf,at+5)
                                if buf[at+4]==6:queue.append(r)
                                elif r in queue:queue.remove(r);c_reject.append(r)
                            at+=4+n
                        lock.notify()
                    del buf[:at]
            except OSError:pass
            with lock:queue.append(None);lock.notify()
        c_reject=[];threading.Thread(target=reader,daemon=True).start();free=time.perf_counter()
        while True:
            with lock:
                while not queue and not c_reject:lock.wait()
                rejects=c_reject[:];c_reject.clear();item=queue.pop(0) if queue else 0
            for i,o in rejects:c.sendall(struct.pack(">IBIII",13,16,i,o,B))
            if item is None:return
            if not item:continue
            if rate:
                now=time.perf_counter();free=max(free,now-.02)+B/rate
                if free>now:time.sleep(free-now)
            i,o=item;at=i*PP*B+o;c.sendall(struct.pack(">IBII",9+B,7,i,o)+data[at:at+B])
    except OSError:pass
    finally:c.close()
s=socket.socket();s.bind(("0.0.0.0",port));s.listen(16);print("ready",flush=True)
while True:
    c,_=s.accept();threading.Thread(target=serve,args=(c,),daemon=True).start()
