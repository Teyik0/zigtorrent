import socket,sys,time
held=[]
for _ in range(int(sys.argv[1])):
    s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(('127.0.0.1',0)); held.append(s)
print('held',flush=True); time.sleep(90)
