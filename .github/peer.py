import os, time
import libtorrent as lt
e = os.environ
def wait(path):
    while not os.path.exists(path): time.sleep(0.02)
    time.sleep(0.05)
    return open(path).read()
address = wait(e["DOWN"])
session = lt.session({"listen_interfaces": "127.0.0.1:0", "enable_dht": False, "enable_lsd": False,
    "enable_upnp": False, "enable_natpmp": False, "allow_multiple_connections_per_ip": True, "alert_mask": 0})
while session.listen_port() == 0: time.sleep(0.02)
params = lt.add_torrent_params()
params.ti = lt.torrent_info(e["AT"] + ".torrent")
params.save_path = e["OUT"]
os.makedirs(e["OUT"], exist_ok=True)
handle = session.add_torrent(params)
host, port = address.rsplit(":", 1)
started, first = time.time(), None
while True:
    s = handle.status()
    if s.num_peers == 0 and s.progress < 1: handle.connect_peer((host, int(port)))
    if first is None and s.num_peers: first = time.time() - started
    peers = [(p.ip[1], p.total_download, p.client) for p in handle.get_peer_info()]
    with open(e["DOWN"] + ".state", "w") as f:
        f.write(f"libtorrent {lt.version} listens on {session.listen_port()} progress {s.progress:.2f} state {s.state} peers {peers}")
    if s.progress == 1 and not os.path.exists(e["DONE"]): open(e["DONE"], "w").write("done")
    time.sleep(0.2)
