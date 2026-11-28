#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/load_torrent.hpp>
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
#include <memory>
#include <poll.h>
#include <stdexcept>
#include <string>
#include <unistd.h>
#include <vector>

namespace lt = libtorrent;

static lt::settings_pack settings(bool ipv6) {
    lt::settings_pack value;
    value.set_str(lt::settings_pack::listen_interfaces, ipv6 ? "[::1]:0" : "127.0.0.1:0");
    value.set_str(lt::settings_pack::outgoing_interfaces, ipv6 ? "::1" : "127.0.0.1");
    value.set_bool(lt::settings_pack::enable_incoming_tcp, false);
    value.set_bool(lt::settings_pack::enable_outgoing_tcp, false);
    value.set_bool(lt::settings_pack::enable_incoming_utp, true);
    value.set_bool(lt::settings_pack::enable_outgoing_utp, true);
    value.set_bool(lt::settings_pack::enable_dht, false);
    value.set_bool(lt::settings_pack::enable_lsd, false);
    value.set_bool(lt::settings_pack::enable_upnp, false);
    value.set_bool(lt::settings_pack::enable_natpmp, false);
    value.set_bool(lt::settings_pack::enable_ip_notifier, false);
    value.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    value.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_disabled);
    value.set_int(lt::settings_pack::connections_limit, 2);
    value.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::all)));
    return value;
}

static bool stop_requested() {
    pollfd input{STDIN_FILENO, POLLIN, 0};
    if (poll(&input, 1, 0) < 0) throw std::runtime_error("ControlPollFailed");
    if (input.revents & (POLLHUP | POLLERR | POLLNVAL)) return true;
    if (!(input.revents & POLLIN)) return false;
    static std::array<char, 5> command{};
    static std::size_t length = 0;
    char byte;
    const auto count = read(STDIN_FILENO, &byte, 1);
    if (count == 0) return true;
    if (count != 1) throw std::runtime_error("ControlReadFailed");
    if (byte == '\n') {
        if (length != 4 || std::string(command.data(), length) != "stop") {
            throw std::runtime_error("InvalidControlCommand");
        }
        return true;
    }
    if (length == command.size()) throw std::runtime_error("ControlCommandTooLong");
    command[length++] = byte;
    return false;
}

static void seed(const char* torrent_path, const char* directory, bool ipv6) {
    lt::session session(settings(ipv6));
    auto params = lt::load_torrent_file(torrent_path);
    params.save_path = directory;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.trackers.clear();
    params.max_connections = 2;
    const auto handle = session.add_torrent(params);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    bool ready = false;
    bool incoming_utp = false;
    while (std::chrono::steady_clock::now() < deadline) {
        if (stop_requested()) {
            if (!ready) throw std::runtime_error("StoppedBeforeReady");
            const auto status = handle.status();
            std::cerr << "{\"version\":\"" << LIBTORRENT_VERSION
                << "\",\"utp_only\":true,\"incoming_utp\":"
                << (incoming_utp ? "true" : "false") << ",\"uploaded_bytes\":"
                << status.total_payload_upload;
            if (ipv6) std::cerr << ",\"ipv6\":true";
            std::cerr << "}\n";
            return;
        }
        session.wait_for_alert(std::chrono::milliseconds(20));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (const auto* incoming = lt::alert_cast<lt::incoming_connection_alert>(alert)) {
                if (incoming->socket_type != lt::socket_type_t::utp) {
                    throw std::runtime_error("NonUtpConnection");
                }
                if (ipv6 && !incoming->endpoint.address().is_v6()) {
                    throw std::runtime_error("NonIpv6Connection");
                }
                incoming_utp = true;
            }
            if (const auto* error = lt::alert_cast<lt::torrent_error_alert>(alert)) {
                throw std::runtime_error(error->message());
            }
        }
        if (!ready && handle.status().is_seeding && session.listen_port() > 0) {
            ready = true;
            std::cout << "listening: " << (ipv6 ? "[::1]:" : "127.0.0.1:")
                << session.listen_port() << std::endl;
        }
    }
    throw std::runtime_error("ReferenceDeadline");
}

static unsigned short peer_port(const std::string& text, bool ipv6) {
    const std::string prefix = ipv6 ? "[::1]:" : "127.0.0.1:";
    if (text.compare(0, prefix.size(), prefix) != 0) {
        throw std::runtime_error("ExpectedLoopbackEndpoint");
    }
    unsigned int value = 0;
    const auto parsed = std::from_chars(text.data() + prefix.size(),
        text.data() + text.size(), value);
    if (parsed.ec != std::errc{} || parsed.ptr != text.data() + text.size()
        || value == 0 || value > 65535) throw std::runtime_error("InvalidPeerPort");
    return static_cast<unsigned short>(value);
}

static void drain_peers(lt::session& session, const lt::torrent_handle& handle) {
    const std::array<const char*, 4> names = {
        "utp.num_utp_syn_sent", "utp.num_utp_connected",
        "utp.num_utp_fin_sent", "utp.num_utp_close_wait"
    };
    std::array<int, 4> indices{};
    for (std::size_t i = 0; i < names.size(); ++i) {
        indices[i] = lt::find_metric_idx(names[i]);
        if (indices[i] < 0) throw std::runtime_error("MissingUtpGauge");
    }
    bool disconnected = handle.status().num_peers == 0;
    handle.pause();
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(5);
    auto next_stats = std::chrono::steady_clock::now();
    while (std::chrono::steady_clock::now() < deadline) {
        const auto now = std::chrono::steady_clock::now();
        if (now >= next_stats) {
            session.post_session_stats();
            next_stats = now + std::chrono::milliseconds(50);
        }
        session.wait_for_alert(std::chrono::milliseconds(20));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (lt::alert_cast<lt::peer_disconnected_alert>(alert)) disconnected = true;
            const auto* stats = lt::alert_cast<lt::session_stats_alert>(alert);
            if (!stats || !disconnected) continue;
            const auto counters = stats->counters();
            bool idle = true;
            for (const int index : indices) {
                if (index >= counters.size()) throw std::runtime_error("InvalidUtpGauge");
                idle = idle && counters[index] == 0;
            }
            if (idle) return;
        }
    }
    throw std::runtime_error("UtpDrainDeadline");
}

static void download(const char* torrent_path, const char* directory,
    const char* endpoint, bool ipv6) {
    const auto port = peer_port(endpoint, ipv6);
    lt::session session(settings(ipv6));
    auto params = lt::load_torrent_file(torrent_path);
    params.save_path = directory;
    params.trackers.clear();
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.max_connections = 1;
    const auto handle = session.add_torrent(params);
    handle.connect_peer({lt::make_address(ipv6 ? "::1" : "127.0.0.1"), port});
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    bool flushing = false;
    while (std::chrono::steady_clock::now() < deadline) {
        session.wait_for_alert(std::chrono::milliseconds(20));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (const auto* failure = lt::alert_cast<lt::torrent_error_alert>(alert)) {
                throw std::runtime_error(failure->message());
            }
            if (lt::alert_cast<lt::hash_failed_alert>(alert)) {
                throw std::runtime_error("PieceHashMismatch");
            }
            if (!flushing && lt::alert_cast<lt::torrent_finished_alert>(alert)) {
                handle.flush_cache();
                flushing = true;
            }
            if (flushing && lt::alert_cast<lt::cache_flushed_alert>(alert)) {
                const auto downloaded = handle.status().total_payload_download;
                drain_peers(session, handle);
                std::cout << "{\"utp_only\":true,\"downloaded_bytes\":" << downloaded
                    << ",\"utp_drained\":true";
                if (ipv6) std::cout << ",\"ipv6\":true";
                std::cout << "}\n";
                return;
            }
        }
    }
    throw std::runtime_error("DownloadDeadline");
}

int main(int argc, char** argv) {
    try {
        const std::string mode = argc >= 2 ? argv[1] : "";
        if (argc == 5 && (mode == "download" || mode == "download6")) {
            download(argv[2], argv[3], argv[4], mode == "download6");
            return 0;
        }
        if (argc != 4 || (mode != "seed" && mode != "seed6")) {
            throw std::runtime_error("Expected seed <torrent> <source-directory>");
        }
        seed(argv[2], argv[3], mode == "seed6");
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
