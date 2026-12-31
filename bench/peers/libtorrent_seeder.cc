#include <libtorrent/session.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/peer_class.hpp>
#include <iostream>
#include <fstream>
#include <thread>
#include <cstring>
namespace lt = libtorrent;
int main(int argc, char** argv) {
    if (!strcmp(argv[1], "make")) {
        std::ifstream f(std::string(argv[2]) + "/data", std::ios::ate | std::ios::binary);
        std::vector<lt::create_file_entry> files;
        files.emplace_back("data", std::int64_t(f.tellg()));
        lt::create_torrent t(
            files, std::atoi(argv[5]) * 1024,
            !strcmp(argv[4], "v2") ? lt::create_torrent::v2_only : lt::create_torrent::v1_only);
        lt::set_piece_hashes(t, argv[2]);
        std::vector<char> b;
        lt::bencode(std::back_inserter(b), t.generate());
        std::ofstream o(argv[3], std::ios::binary);
        o.write(b.data(), b.size());
        return 0;
    }
    bool utp = !strcmp(argv[5], "utp");
    lt::settings_pack s;
    s.set_str(lt::settings_pack::listen_interfaces, std::string("127.0.0.1:") + argv[4]);
    for (auto k : {lt::settings_pack::enable_dht, lt::settings_pack::enable_lsd,
                   lt::settings_pack::enable_upnp, lt::settings_pack::enable_natpmp})
        s.set_bool(k, false);
    s.set_bool(lt::settings_pack::enable_incoming_utp, utp);
    s.set_bool(lt::settings_pack::enable_incoming_tcp, !utp);
    s.set_bool(lt::settings_pack::allow_multiple_connections_per_ip, true);
    s.set_int(lt::settings_pack::unchoke_slots_limit, 100);
    s.set_int(lt::settings_pack::max_allowed_in_request_queue, 2000);
    s.set_int(lt::settings_pack::send_buffer_watermark, 16 * 1024 * 1024);
    s.set_int(lt::settings_pack::mixed_mode_algorithm, lt::settings_pack::prefer_tcp);
    const char* rate = std::getenv("SEED_RATE");
    if (rate) s.set_int(lt::settings_pack::upload_rate_limit, std::atoi(rate));
    lt::session ses(s);
    if (rate) {
        lt::ip_filter classes;
        classes.add_rule(lt::make_address("0.0.0.0"), lt::make_address("255.255.255.255"),
                         1u << static_cast<std::uint32_t>(lt::session::global_peer_class_id));
        ses.set_peer_class_filter(classes);
    }
    auto p = lt::load_torrent_file(argv[2]);
    p.save_path = argv[3];
    p.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    p.flags |= lt::torrent_flags::seed_mode;
    auto h = ses.add_torrent(p);
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    std::cout << "ready" << std::endl;
    std::this_thread::sleep_for(std::chrono::hours(1));
}
