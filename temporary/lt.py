import os
import sys
import time

import libtorrent as lt

torrent, port, base = sys.argv[1], int(sys.argv[2]), sys.argv[3]
session = lt.session({
    "listen_interfaces": "127.0.0.1:0", "enable_dht": False, "enable_lsd": False,
    "enable_upnp": False, "enable_natpmp": False, "enable_outgoing_utp": False,
    "alert_mask": 0x7FFFFFFF, "allow_multiple_connections_per_ip": True,
})
path = os.path.join(base, "lt")
os.makedirs(path, exist_ok=True)
params = lt.add_torrent_params()
params.ti = lt.torrent_info(torrent)
params.save_path = path
handle = session.add_torrent(params)
time.sleep(0.5)
handle.connect_peer(("127.0.0.1", port))
print("LT version", lt.version, "listen port", session.listen_port(), flush=True)
end = time.time() + 60
shown = 0
while time.time() < end:
    for alert in session.pop_alerts():
        text = str(alert)
        if shown < 6 and "extended" in text.lower():
            print("LT", text[:260], flush=True)
            shown += 1
    time.sleep(0.2)
