#include <libtorrent/session.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_status.hpp>
#include <chrono>
#include <iostream>
#include <string>
#include <cstdlib>
namespace lt = libtorrent;
int main(int argc, char** argv) {
    lt::settings_pack s;
    s.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    for (auto k : {lt::settings_pack::enable_dht, lt::settings_pack::enable_lsd,
                   lt::settings_pack::enable_upnp, lt::settings_pack::enable_natpmp,
                   lt::settings_pack::enable_outgoing_utp, lt::settings_pack::enable_incoming_utp})
        s.set_bool(k, false);
    if (getenv("UTP")) {
        s.set_bool(lt::settings_pack::enable_outgoing_utp, true);
        s.set_bool(lt::settings_pack::enable_outgoing_tcp, false);
    }
    s.set_bool(lt::settings_pack::allow_multiple_connections_per_ip, true);
    s.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    s.set_int(lt::settings_pack::unchoke_slots_limit, 100);
    s.set_int(lt::settings_pack::alert_queue_size, 200000);
    s.set_int(lt::settings_pack::tick_interval, 100);
    s.set_int(lt::settings_pack::max_peer_recv_buffer_size, 8388608);
    s.set_int(
        lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::error | lt::alert_category::status |
                                       lt::alert_category::storage)));
    lt::session ses(s);
    auto p = lt::load_torrent_file(argv[1]);
    p.save_path = argv[2];
    p.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    auto t0 = std::chrono::steady_clock::now();
    auto h = ses.add_torrent(p);
    for (int i = 3; i < argc; i++)
        h.connect_peer({lt::make_address("127.0.0.1"), (unsigned short)std::atoi(argv[i])});
    bool fl = false;
    while (std::chrono::steady_clock::now() - t0 < std::chrono::seconds(120)) {
        ses.wait_for_alert(std::chrono::milliseconds(500));
        std::vector<lt::alert*> as;
        ses.pop_alerts(&as);
        for (auto a : as) {
            if (lt::alert_cast<lt::hash_failed_alert>(a) ||
                lt::alert_cast<lt::torrent_error_alert>(a)) {
                std::cerr << a->message() << "\n";
                return 1;
            }
            if (!fl && lt::alert_cast<lt::torrent_finished_alert>(a)) {
                h.flush_cache();
                fl = true;
            }
            if (fl && lt::alert_cast<lt::cache_flushed_alert>(a)) {
                std::cout
                    << "{\"seconds\":"
                    << std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count()
                    << "}" << std::endl;
                std::_Exit(0);
            }
        }
    }
    return 2;
}
