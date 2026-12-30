import sys,re,collections
t=open(sys.argv[1],errors="replace").read()
skip=re.compile(r"^(fetchXor|finish|futexWaitInner|futexWait|futexWaitTimeout__\w+|futexWait__\w+|start|worker|callFn__\w+|entryFn|run_group|run_future)@")
seen=collections.Counter()
print("STACK",sys.argv[2],"=====","threads",len(re.findall(r"^Thread \d+",t,re.M)))
for part in re.split(r"\n(?=Thread \d+)",t):
    names=[]
    for l in part.splitlines():
        m=re.match(r"#\d+\s+(?:0x\w+ in )?(\S+).*?(?: at (?:\S*/)?([\w.]+\.zig:\d+))",l)
        if m: names.append(m.group(1).split(".")[-1]+"@"+m.group(2))
    kept=[n for n in names if not skip.match(n)]
    if names: seen[" < ".join(kept[:14]) or "idle"]+=1
for k,n in seen.most_common(): print("STACK",sys.argv[2],n,k)
