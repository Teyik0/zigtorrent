import os, re, subprocess, sys, time, shutil, statistics as st, random, hashlib
R = os.environ['ROOT']; W = R + '/w'; os.makedirs(W, exist_ok=True)
import libtorrent as lt
sh = lambda c: subprocess.run(c, shell=True, check=True)
sh('ip netns add a; ip netns add b; ip link add va type veth peer name vb; ip link set va netns a; ip link set vb netns b; ip -n a addr add 10.9.0.1/24 dev va; ip -n b addr add 10.9.0.2/24 dev vb; ip -n a link set va up; ip -n b link set vb up; ip -n a link set lo up; ip -n b link set lo up; ip netns exec a ethtool -K va tso off gso off gro off; ip netns exec b ethtool -K vb tso off gso off gro off')
for mb in (8, 64):
    d = W + '/src%d' % mb; os.makedirs(d); open(d + '/a', 'wb').write(os.urandom(mb << 20))
    fs = lt.file_storage(); lt.add_files(fs, d + '/a'); c = lt.create_torrent(fs, 65536, lt.create_torrent.v2_only); lt.set_piece_hashes(c, d); open(W + '/%d.torrent' % mb, 'wb').write(lt.bencode(c.generate()))
def one(v, mb):
    b = R + '/' + v + '.bin'; out = W + '/out'; shutil.rmtree(out, ignore_errors=True)
    p = subprocess.Popen(['ip', 'netns', 'exec', 'a', b, 'seed-v2', W + '/%d.torrent' % mb, '10.9.0.1:0', W + '/src%d' % mb, '60000', '2', '--transport=utp'], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    line = p.stdout.readline(); m = re.search(r'10\.9\.0\.1:(\d+)', line)
    if not m: p.kill(); return None, 'seed: ' + line + p.communicate()[1][-300:]
    port = m[1]; times = []
    for i in range(2):
        shutil.rmtree(out, ignore_errors=True); t = time.time()
        r = subprocess.run(['ip', 'netns', 'exec', 'b', b, 'fetch-v2', W + '/%d.torrent' % mb, '10.9.0.1:' + port, out, '60000', '--transport=utp'], capture_output=True, text=True)
        if r.returncode: p.kill(); return None, 'fetch: ' + r.stderr[-200:]
        times.append(time.time() - t)
    try: e = p.communicate(timeout=10)[1]
    except subprocess.TimeoutExpired: p.kill(); e = p.communicate()[1]
    m = re.search(r'queue_full=(\d+) replaced=(\d+)', e)
    return sum(times), (int(m[1]), int(m[2]), e.strip().split('\n')[-1] if p.returncode else '') if m else e[-200:]
res = {}; end = time.time() + int(sys.argv[1]); n = 0
cases = [(d, load, loss) for d, load in ((10, 0), (0, 0), (0, 1)) for loss in (0, 1, 3)]
while time.time() < end:
    for case in cases:
        d, load, loss = case; mb = 64 if loss == 0 else 8
        for ns, dev in (('a', 'va'), ('b', 'vb')): sh('tc -n %s qdisc replace dev %s root netem limit 20000 %s %s' % (ns, dev, 'delay %dms' % d if d else '', 'loss %d%%' % loss if loss else ''))
        burn = [subprocess.Popen(['python3', '-c', 'while True: pass']) for _ in range(4 * os.cpu_count())] if load else []
        try:
            for v in (('base', 'fixed') if n % 2 else ('fixed', 'base')):
                t, info = one(v, mb); res.setdefault((case, v), []).append((t, info)); print(n, case, v, t and round(t, 2), info, flush=True)
        finally:
            for x in burn: x.kill()
    n += 1
print('\nrtt load loss | version | MiB/s median (min-max) | queue full, acks replaced (sum) | failures')
for (case, v), rows in sorted(res.items(), key=lambda x: (x[0][0], x[0][1])):
    mb = 2 * (64 if case[2] == 0 else 8); ok = [mb / r[0] for r in rows if r[0]]; q = [r[1] for r in rows if r[0] and isinstance(r[1], tuple)]
    print('%2d ms cpu %s loss %d%% | %-5s | %.2f (%.2f-%.2f) n=%d | %d, %d | %d' % (2 * case[0], 'full' if case[1] else 'idle', case[2], v, st.median(ok or [0]), min(ok or [0]), max(ok or [0]), len(ok), sum(x[0] for x in q), sum(x[1] for x in q), len(rows) - len(ok)))
