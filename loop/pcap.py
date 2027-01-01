import struct, sys
d = open(sys.argv[1], 'rb').read()
link = struct.unpack('<I', d[20:24])[0]
skip = {1: 14, 113: 16, 276: 20}[link]
names = ['DATA', 'FIN', 'STATE', 'RESET', 'SYN']
off, rows = 24, []
while off + 16 <= len(d):
    s, u, n, _ = struct.unpack('<IIII', d[off:off + 16])
    p = d[off + 16:off + 16 + n][skip:]
    off += 16 + n
    if len(p) < 20 or p[0] >> 4 != 4 or p[9] != 17:
        if len(p) >= 20 and p[9] == 1: rows.append((s + u / 1e6, 'ICMP type %d code %d' % (p[20], p[21]), 0, 0, None))
        continue
    h = (p[0] & 15) * 4
    a, b = struct.unpack('>HH', p[h:h + 4]); q = p[h + 8:]
    if len(q) < 20 or q[0] & 15 != 1 or q[0] >> 4 > 4: continue
    cid, = struct.unpack('>H', q[2:4]); seq, ack = struct.unpack('>HH', q[16:20])
    rows.append((s + u / 1e6, names[q[0] >> 4], a, b, (cid, seq, ack, len(q) - 20)))
if not rows: print('empty capture'); sys.exit()
if '--summary' in sys.argv:
    ports = []
    for r in rows:
        if r[1] == 'SYN' and r[3] not in ports: ports.append(r[3])
    shape = []
    for q in ports:
        mine = [r for r in rows if r[4] and q in (r[2], r[3])]
        dialed = len({r[2] for r in mine if r[1] == 'SYN' and r[3] == q})
        shape.append('%d dials %d reset' % (dialed, len([r for r in mine if r[1] == 'RESET'])))
    print(' | '.join(shape)); sys.exit()
last_server = [r for r in rows if r[1] == 'SYN']
port = last_server[-1][3] if last_server else None
rows = [r for r in rows if r[4] is None or port in (r[2], r[3])]
t0 = rows[0][0]
print('seed port', port, 'packets of the last transfer', len(rows))
show = rows if len(rows) < 260 else rows[:60] + rows[-200:]
for r in show:
    if r[4] is None: print('%9.3f ms %s' % ((r[0] - t0) * 1e3, r[1])); continue
    who = 'client->seed' if r[3] == port else 'seed->client'
    print('%9.3f ms %s client port %d %-5s id %d seq %d ack %d len %d' % ((r[0] - t0) * 1e3, who, r[2] if r[3] == port else r[3], r[1], *r[4]))
