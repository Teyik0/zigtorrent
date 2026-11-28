#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/address.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_stats.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <array>
#include <charconv>
#include <chrono>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace lt = libtorrent;
using Clock = std::chrono::steady_clock;

static lt::settings_pack settings(bool utp) {
    lt::settings_pack value;
    value.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    value.set_str(lt::settings_pack::outgoing_interfaces, "127.0.0.1");
    value.set_bool(lt::settings_pack::enable_incoming_tcp, !utp);
    value.set_bool(lt::settings_pack::enable_outgoing_tcp, !utp);
    value.set_bool(lt::settings_pack::enable_incoming_utp, utp);
    value.set_bool(lt::settings_pack::enable_outgoing_utp, utp);
    value.set_bool(lt::settings_pack::enable_dht, false);
    value.set_bool(lt::settings_pack::enable_lsd, false);
    value.set_bool(lt::settings_pack::enable_upnp, false);
    value.set_bool(lt::settings_pack::enable_natpmp, false);
    value.set_bool(lt::settings_pack::enable_ip_notifier, false);
    value.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    value.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_disabled);
    value.set_int(lt::settings_pack::connections_limit, 1);
    value.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::all)));
    return value;
}

static unsigned short peer_port(const std::string& endpoint) {
    const std::string prefix = "127.0.0.1:";
    if (endpoint.compare(0, prefix.size(), prefix) != 0)
        throw std::runtime_error("ExpectedLoopbackEndpoint");
    unsigned int port = 0;
    const auto parsed = std::from_chars(endpoint.data() + prefix.size(),
        endpoint.data() + endpoint.size(), port);
    if (parsed.ec != std::errc{} || parsed.ptr != endpoint.data() + endpoint.size()
        || port == 0 || port > 65535) throw std::runtime_error("InvalidPeerPort");
    return static_cast<unsigned short>(port);
}

struct Input {
    lt::add_torrent_params params;
    std::int64_t wanted;
};

static Input input(const char* torrent, const char* directory, const std::string& identity) {
    const auto loaded = lt::load_torrent_file(torrent);
    if (!loaded.ti) throw std::runtime_error("MissingMetainfo");
    const auto& layout = loaded.ti->layout();
    const int count = layout.num_files();
    if (count < 2 || count > 64) throw std::runtime_error("ExpectedPartialMultiFileTorrent");
    const std::string first_path = layout.file_path(lt::file_index_t(0));
    if (first_path.size() < 2 || first_path.compare(first_path.size() - 2, 2, "/a") != 0) {
        throw std::runtime_error("ExpectedFirstFileA");
    }
    lt::add_torrent_params params;
    const auto hashes = loaded.ti->info_hashes();
    if (identity == "v1" && hashes.has_v1()) params.info_hashes = lt::info_hash_t(hashes.v1);
    else if (identity == "v2" && hashes.has_v2()) params.info_hashes = lt::info_hash_t(hashes.v2);
    else throw std::runtime_error("InvalidFixtureIdentity");
    params.save_path = directory;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex | lt::torrent_flags::default_dont_download;
    params.file_priorities.assign(static_cast<std::size_t>(count), lt::dont_download);
    params.file_priorities[0] = lt::default_priority;
    params.max_connections = 1;
    return {params, layout.file_size(lt::file_index_t(0))};
}

static void validate_alert(const lt::alert* alert) {
    if (const auto* error = lt::alert_cast<lt::torrent_error_alert>(alert)) {
        throw std::runtime_error(error->message());
    }
    if (lt::alert_cast<lt::hash_failed_alert>(alert)) {
        throw std::runtime_error("PieceHashMismatch");
    }
    if (const auto* error = lt::alert_cast<lt::peer_error_alert>(alert)) {
        throw std::runtime_error(error->message());
    }
}

static void inspect_peers(const lt::torrent_handle& handle, bool utp, bool& observed) {
    std::vector<lt::peer_info> peers;
    handle.get_peer_info(peers);
    if (peers.size() > 1) throw std::runtime_error("PeerCapacityExceeded");
    for (const auto& peer : peers) {
        const bool actual_utp = bool(peer.flags & lt::peer_info::utp_socket);
        if (actual_utp != utp) throw std::runtime_error("UnexpectedTransport");
        if (!peer.remote_endpoint().address().is_loopback()) {
            throw std::runtime_error("UnexpectedPeerAddress");
        }
        if (peer.total_download > 0) observed = true;
    }
}

static void drain(lt::session& session, const lt::torrent_handle& handle, bool utp) {
    const std::array<const char*, 4> names = {
        "utp.num_utp_syn_sent", "utp.num_utp_connected",
        "utp.num_utp_fin_sent", "utp.num_utp_close_wait"
    };
    std::array<int, 4> indices{};
    for (std::size_t index = 0; index < names.size(); ++index) {
        indices[index] = lt::find_metric_idx(names[index]);
        if (indices[index] < 0) throw std::runtime_error("MissingUtpGauge");
    }
    handle.pause();
    const auto deadline = Clock::now() + std::chrono::seconds(5);
    while (Clock::now() < deadline) {
        session.post_session_stats();
        session.wait_for_alert(std::chrono::milliseconds(20));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        if (alerts.size() > 1024) throw std::runtime_error("AlertCapacityExceeded");
        for (const auto* alert : alerts) {
            validate_alert(alert);
            const auto* stats = lt::alert_cast<lt::session_stats_alert>(alert);
            if (!stats || handle.status().num_peers != 0) continue;
            bool idle = true;
            if (utp) {
                const auto counters = stats->counters();
                for (const int index : indices) {
                    if (index >= counters.size()) throw std::runtime_error("InvalidUtpGauge");
                    idle = idle && counters[index] == 0;
                }
            }
            if (idle) return;
        }
    }
    throw std::runtime_error("PeerDrainDeadline");
}

static void result(const lt::torrent_status& state, bool utp, const std::string& identity,
    std::int64_t selected_bytes) {
    std::cout << "{\"version\":\"" << LIBTORRENT_VERSION << "\",\"transport\":\""
        << (utp ? "utp" : "tcp") << "\",\"bootstrap_identity\":\"" << identity
        << "\",\"selected_bytes\":" << selected_bytes
        << ",\"wanted_piece_bytes\":" << state.total_wanted
        << ",\"downloaded_bytes\":" << state.total_payload_download
        << ",\"full_seed\":false,\"metadata_received\":true,\"flushed\":true"
        << ",\"peers_drained\":true}\n";
}

static void download(int argc, char** argv) {
    if (argc != 6) {
        throw std::runtime_error("Expected transport torrent directory endpoint identity");
    }
    if (std::string(LIBTORRENT_VERSION) != "2.1.2.0"
        || std::string(lt::version()) != "2.1.2.0") {
        throw std::runtime_error("UnexpectedLibtorrentVersion");
    }
    const std::string transport = argv[1];
    if (transport != "tcp" && transport != "utp") throw std::runtime_error("InvalidTransport");
    const bool utp = transport == "utp";
    const auto port = peer_port(argv[4]);
    const auto fixture = input(argv[2], argv[3], argv[5]);
    lt::session session(settings(utp));
    const auto handle = session.add_torrent(fixture.params);
    handle.connect_peer({lt::make_address("127.0.0.1"), port});
    const auto deadline = Clock::now() + std::chrono::seconds(20);
    bool flushing = false;
    bool observed = false;
    while (Clock::now() < deadline) {
        inspect_peers(handle, utp, observed);
        session.wait_for_alert(std::chrono::milliseconds(20));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        if (alerts.size() > 1024) throw std::runtime_error("AlertCapacityExceeded");
        for (const auto* alert : alerts) {
            validate_alert(alert);
            if (!flushing || !lt::alert_cast<lt::cache_flushed_alert>(alert)) continue;
            const auto state = handle.status();
            const auto progress = handle.file_progress();
            if (progress.empty() || progress.size() > 64 || progress[0] != fixture.wanted) {
                throw std::runtime_error("SelectedFileIncomplete");
            }
            if (!observed || !state.has_metadata || !state.is_finished || state.is_seeding
                || state.total_wanted_done != state.total_wanted
                || state.total_wanted < fixture.wanted
                || state.total_payload_download <= 0) {
                std::cerr << "completion observed=" << observed
                    << " metadata=" << state.has_metadata
                    << " finished=" << state.is_finished << " seed=" << state.is_seeding
                    << " done=" << state.total_wanted_done << " wanted=" << state.total_wanted
                    << " expected=" << fixture.wanted
                    << " payload=" << state.total_payload_download
                    << '\n';
                throw std::runtime_error("InvalidCompletion");
            }
            drain(session, handle, utp);
            result(state, utp, argv[5], progress[0]);
            return;
        }
        if (!flushing && handle.status().is_finished && handle.status().has_metadata) {
            handle.flush_cache();
            flushing = true;
        }
    }
    throw std::runtime_error("PartialDownloadDeadline");
}

int main(int argc, char** argv) {
    try {
        download(argc, argv);
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
