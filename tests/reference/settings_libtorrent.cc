#include <libtorrent/session_handle.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <iterator>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace lt = libtorrent;

static std::vector<char> read_file(std::string const& path) {
    std::ifstream input(path, std::ios::binary);
    if (!input) throw std::runtime_error("cannot open " + path);
    return {std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
}

static void write_file(std::string const& path, std::vector<char> const& bytes) {
    std::ofstream output(path, std::ios::binary);
    output.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    if (!output) throw std::runtime_error("cannot write " + path);
}

static std::string json_text(std::string const& value) {
    std::string output = "\"";
    for (char byte : value) {
        if (byte == '"' || byte == '\\') output += '\\';
        output += byte;
    }
    return output + "\"";
}

static std::string effective_json(lt::settings_pack const& loaded) {
    lt::settings_pack defaults = lt::default_settings();
    std::ostringstream output;
    output << "{";
    bool first = true;
    auto emit = [&](int index, std::string const& value) {
        char const* name = lt::name_for_setting(index);
        if (name == nullptr || name[0] == '\0') return;
        output << (first ? "" : ",") << json_text(name) << ":" << value;
        first = false;
    };
    for (int i = 0; i < lt::settings_pack::num_string_settings; ++i) {
        int index = lt::settings_pack::string_type_base + i;
        auto const& pack = loaded.has_val(index) ? loaded : defaults;
        emit(index, json_text(pack.get_str(index)));
    }
    for (int i = 0; i < lt::settings_pack::num_int_settings; ++i) {
        int index = lt::settings_pack::int_type_base + i;
        auto const& pack = loaded.has_val(index) ? loaded : defaults;
        emit(index, std::to_string(pack.get_int(index)));
    }
    for (int i = 0; i < lt::settings_pack::num_bool_settings; ++i) {
        int index = lt::settings_pack::bool_type_base + i;
        auto const& pack = loaded.has_val(index) ? loaded : defaults;
        emit(index, pack.get_bool(index) ? "1" : "0");
    }
    output << "}";
    return output.str();
}

static lt::settings_pack custom_pack() {
    lt::settings_pack pack;
    pack.set_int(lt::settings_pack::upload_rate_limit, 20000);
    pack.set_int(lt::settings_pack::download_rate_limit, 50000);
    pack.set_int(lt::settings_pack::unchoke_slots_limit, 5);
    pack.set_int(lt::settings_pack::num_optimistic_unchoke_slots, 2);
    pack.set_int(lt::settings_pack::unchoke_interval, 20);
    pack.set_int(lt::settings_pack::optimistic_unchoke_interval, 45);
    pack.set_int(lt::settings_pack::seeding_piece_quota, 6);
    pack.set_int(lt::settings_pack::choking_algorithm, lt::settings_pack::rate_based_choker);
    pack.set_int(lt::settings_pack::seed_choking_algorithm, lt::settings_pack::anti_leech);
    pack.set_int(lt::settings_pack::request_queue_time, 4);
    pack.set_int(lt::settings_pack::max_out_request_queue, 32);
    pack.set_int(lt::settings_pack::connections_limit, 40);
    pack.set_int(lt::settings_pack::peer_connect_timeout, 12);
    pack.set_int(lt::settings_pack::dht_item_lifetime, 600);
    pack.set_int(lt::settings_pack::dht_sample_infohashes_interval, 600);
    pack.set_int(lt::settings_pack::dht_max_infohashes_sample_count, 5);
    pack.set_int(lt::settings_pack::dht_max_peers, 9);
    pack.set_int(lt::settings_pack::dht_max_torrents, 64);
    pack.set_int(lt::settings_pack::dht_max_dht_items, 32);
    pack.set_int(lt::settings_pack::active_downloads, 4);
    pack.set_int(lt::settings_pack::active_seeds, 6);
    pack.set_int(lt::settings_pack::alert_queue_size, 1000);
    pack.set_int(lt::settings_pack::num_want, 50);
    pack.set_int(lt::settings_pack::stop_tracker_timeout, 3);
    pack.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_forced);
    pack.set_bool(lt::settings_pack::send_redundant_have, false);
    pack.set_bool(lt::settings_pack::auto_manage_prefer_seeds, true);
    pack.set_bool(lt::settings_pack::enable_incoming_utp, false);
    pack.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    pack.set_bool(lt::settings_pack::enable_lsd, false);
    pack.set_bool(lt::settings_pack::dont_count_slow_torrents, false);
    pack.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    pack.set_bool(lt::settings_pack::dht_read_only, true);
    pack.set_str(lt::settings_pack::dht_bootstrap_nodes, "router.example.net:6881");
    pack.set_str(lt::settings_pack::announce_ip, "203.0.113.7");
    pack.set_str(lt::settings_pack::natpmp_gateway, "192.168.1.1");
    pack.set_int(lt::settings_pack::natpmp_lease_duration, 600);
    pack.set_int(lt::settings_pack::upnp_lease_duration, 1200);
    pack.set_int(lt::settings_pack::share_mode_target, 5);
    pack.set_int(lt::settings_pack::i2p_inbound_length_variance, -2);
    pack.set_int(lt::settings_pack::i2p_outbound_length_variance, 3);
    pack.set_bool(lt::settings_pack::apply_filter_to_dht, false);
    pack.set_int(lt::settings_pack::utp_target_delay, 60);
    pack.set_int(lt::settings_pack::utp_gain_factor, 1500);
    pack.set_int(lt::settings_pack::utp_min_timeout, 400);
    pack.set_int(lt::settings_pack::utp_syn_resends, 3);
    pack.set_int(lt::settings_pack::utp_fin_resends, 4);
    pack.set_int(lt::settings_pack::utp_num_resends, 5);
    pack.set_int(lt::settings_pack::utp_connect_timeout, 2500);
    pack.set_int(lt::settings_pack::utp_loss_multiplier, 70);
    pack.set_int(lt::settings_pack::utp_cwnd_reduce_timer, 150);
    pack.set_int(lt::settings_pack::max_allowed_in_request_queue, 250);
    pack.set_int(lt::settings_pack::urlseed_timeout, 25);
    pack.set_int(lt::settings_pack::tracker_maximum_response_length, 65536);
    pack.set_str(lt::settings_pack::user_agent, "Reference/1.0");
    pack.set_int(lt::settings_pack::handshake_timeout, 8);
    pack.set_int(lt::settings_pack::peer_timeout, 45);
    pack.set_int(lt::settings_pack::request_timeout, 30);
    pack.set_int(lt::settings_pack::piece_timeout, 12);
    pack.set_int(lt::settings_pack::inactivity_timeout, 900);
    pack.set_int(lt::settings_pack::max_peerlist_size, 150);
    pack.set_int(lt::settings_pack::max_pex_peers, 30);
    pack.set_int(lt::settings_pack::send_socket_buffer_size, 262144);
    pack.set_int(lt::settings_pack::recv_socket_buffer_size, 131072);
    pack.set_int(lt::settings_pack::send_not_sent_low_watermark, 8192);
    pack.set_int(lt::settings_pack::peer_dscp, 0x2e);
    pack.set_int(lt::settings_pack::tracker_completion_timeout, 25);
    pack.set_int(lt::settings_pack::tracker_receive_timeout, 7);
    pack.set_int(lt::settings_pack::tracker_backoff, 150);
    pack.set_int(lt::settings_pack::udp_tracker_token_expiry, 90);
    pack.set_int(lt::settings_pack::announce_port, 7001);
    pack.set_int(lt::settings_pack::auto_scrape_min_interval, 600);
    pack.set_str(lt::settings_pack::peer_fingerprint, "-RF1000-");
    pack.set_str(lt::settings_pack::handshake_client_version, "Reference/2.0");
    pack.set_int(lt::settings_pack::dht_max_fail_count, 12);
    pack.set_int(lt::settings_pack::dht_search_branching, 7);
    pack.set_bool(lt::settings_pack::dht_restrict_routing_ips, false);
    pack.set_bool(lt::settings_pack::dht_enforce_node_id, true);
    pack.set_int(lt::settings_pack::max_web_seed_connections, 2);
    pack.set_int(lt::settings_pack::urlseed_wait_retry, 50);
    pack.set_bool(lt::settings_pack::ban_web_seeds, false);
    pack.set_int(lt::settings_pack::max_failcount, 7);
    pack.set_int(lt::settings_pack::min_reconnect_time, 45);
    pack.set_int(lt::settings_pack::connection_speed, 15);
    pack.set_int(lt::settings_pack::torrent_connect_boost, 6);
    pack.set_int(lt::settings_pack::max_paused_peerlist_size, 120);
    pack.set_bool(lt::settings_pack::no_connect_privileged_ports, true);
    pack.set_int(lt::settings_pack::local_service_announce_interval, 240);
    pack.set_int(lt::settings_pack::auto_manage_interval, 10);
    pack.set_int(lt::settings_pack::active_dht_limit, 20);
    pack.set_int(lt::settings_pack::active_tracker_limit, 400);
    pack.set_int(lt::settings_pack::active_lsd_limit, 30);
    pack.set_bool(lt::settings_pack::prefer_udp_trackers, false);
    pack.set_int(lt::settings_pack::max_concurrent_http_announces, 12);
    pack.set_bool(lt::settings_pack::allow_idna, true);
    pack.set_int(lt::settings_pack::dht_block_timeout, 120);
    pack.set_bool(lt::settings_pack::dht_ignore_dark_internet, false);
    pack.set_bool(lt::settings_pack::dht_prefer_verified_node_ids, false);
    pack.set_int(lt::settings_pack::web_seed_name_lookup_retry, 900);
    return pack;
}

static int write_mode(std::string const& path) {
    lt::session_params params(custom_pack());
    auto bytes = lt::write_session_params_buf(params, lt::session_handle::save_settings);
    write_file(path, bytes);
    std::cout << effective_json(params.settings) << "\n";
    return 0;
}

static int read_mode(std::string const& path) {
    auto bytes = read_file(path);
    auto params = lt::read_session_params(bytes, lt::session_handle::save_settings);
    std::cout << effective_json(params.settings) << "\n";
    return 0;
}

int main(int argc, char** argv) {
    try {
        std::string mode = argc > 1 ? argv[1] : "";
        if (argc == 3 && mode == "write") return write_mode(argv[2]);
        if (argc == 3 && mode == "read") return read_mode(argv[2]);
        std::cerr << "usage: settings_libtorrent write|read PATH\n";
        return 2;
    } catch (std::exception const& error) {
        std::cerr << "settings_libtorrent: " << error.what() << "\n";
        return 1;
    }
}
