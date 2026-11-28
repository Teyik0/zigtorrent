#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/ip_filter.hpp>
#include <poll.h>
#include <charconv>
#include <chrono>
#include <fcntl.h>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <unistd.h>
#include <vector>

namespace lt = libtorrent;

static lt::settings_pack session_settings(bool utp, bool ipv6 = false) {
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, ipv6 ? "[::1]:0" : "127.0.0.1:0");
    settings.set_str(lt::settings_pack::outgoing_interfaces, ipv6 ? "::1" : "127.0.0.1");
    settings.set_bool(lt::settings_pack::enable_dht, false);
    settings.set_bool(lt::settings_pack::enable_lsd, false);
    settings.set_bool(lt::settings_pack::enable_upnp, false);
    settings.set_bool(lt::settings_pack::enable_natpmp, false);
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, utp);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, utp);
    settings.set_bool(lt::settings_pack::enable_outgoing_tcp, !utp);
    settings.set_bool(lt::settings_pack::enable_incoming_tcp, !utp);
    settings.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    settings.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_disabled);
    settings.set_int(lt::settings_pack::connections_limit, 8);
    const auto alert_categories = lt::alert_category::error | lt::alert_category::status
        | lt::alert_category::storage | lt::alert_category::peer | lt::alert_category::connect;
    settings.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(alert_categories)));
    return settings;
}

static void wait_for_flush(lt::session& session, lt::torrent_handle handle) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(120);
    bool flushing = false;
    while (std::chrono::steady_clock::now() < deadline) {
        session.wait_for_alert(std::chrono::milliseconds(100));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (const auto* failure = lt::alert_cast<lt::torrent_error_alert>(alert)) {
                throw std::runtime_error(failure->message());
            }
            if (lt::alert_cast<lt::hash_failed_alert>(alert)) {
                throw std::runtime_error("Piece hash mismatch");
            }
            if (!flushing && lt::alert_cast<lt::torrent_finished_alert>(alert)) {
                handle.flush_cache();
                flushing = true;
            }
            if (flushing && lt::alert_cast<lt::cache_flushed_alert>(alert)) return;
        }
    }
    throw std::runtime_error("Download/flush deadline exceeded");
}

static void download(
    const char* torrent_path, const char* output_path, int port, bool utp, bool ipv6 = false
) {
    lt::session session(session_settings(utp, ipv6));
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(torrent_path);
    params.save_path = output_path;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::sequential_download | lt::torrent_flags::disable_pex;
    params.max_connections = 2;
    const auto handle = session.add_torrent(params);
    const auto address = lt::make_address(ipv6 ? "::1" : "127.0.0.1");
    handle.connect_peer({address, static_cast<unsigned short>(port)});
    wait_for_flush(session, handle);
}

static void flush_files(const char* torrent_path, const char* output_path) {
    const auto info = lt::load_torrent_file(torrent_path).ti;
    const auto& files = info->layout();
    for (const auto index : files.file_range()) {
        const std::string path = std::string(output_path) + "/" + files.file_path(index);
        const int descriptor = open(path.c_str(), O_RDWR);
        if (descriptor < 0) throw std::runtime_error("Cannot open downloaded file");
        const int flush_result = fsync(descriptor);
        const int close_result = close(descriptor);
        if (flush_result != 0 || close_result != 0) throw std::runtime_error("Output flush failed");
    }
}

static void seed(
    const char* torrent_path, const char* source_directory, bool utp, bool steady = false
) {
    auto settings = session_settings(utp);
    if (steady) settings.set_int(lt::settings_pack::upload_rate_limit, 128 * 1024 * 1024);
    lt::session session(settings);
    if (steady) {
        lt::ip_filter filter;
        filter.add_rule(lt::make_address("0.0.0.0"), lt::make_address("255.255.255.255"), 1);
        session.set_peer_class_filter(filter);
    }
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(torrent_path);
    params.save_path = source_directory;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.max_connections = 2;
    const auto handle = session.add_torrent(params);
    wait_for_flush(session, handle);
    const int port = session.listen_port();
    if (port <= 0) throw std::runtime_error("Seeder listener unavailable");
    std::cout << "listening: 127.0.0.1:" << port << std::endl;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(120);
    while (std::chrono::steady_clock::now() < deadline) {
        pollfd input{STDIN_FILENO, POLLIN, 0};
        if (poll(&input, 1, 0) < 0) throw std::runtime_error("Control input failed");
        if (input.revents & POLLIN) {
            std::string line;
            std::getline(std::cin, line);
            if (line != "stop") throw std::runtime_error("Invalid seeder command");
            const auto status = handle.status();
            std::cerr << "{\"uploaded_bytes\":" << status.total_payload_upload << "}\n";
            return;
        }
        session.wait_for_alert(std::chrono::milliseconds(100));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (lt::alert_cast<lt::peer_disconnected_alert>(alert)
                || lt::alert_cast<lt::peer_error_alert>(alert)) {
                std::cerr << alert->message() << std::endl;
            }
            if (const auto* error = lt::alert_cast<lt::torrent_error_alert>(alert)) {
                throw std::runtime_error(error->message());
            }
        }
    }
    throw std::runtime_error("Seeder deadline exceeded");
}

#include "phases.hpp"

int main(int argc, char** argv) {
    try {
        if (argc == 4 && std::string(argv[1]) == "seed-steady") {
            seed(argv[2], argv[3], false, true);
            return 0;
        }
        if (argc == 4 && std::string(argv[1]) == "seed") {
            seed(argv[2], argv[3], false);
            return 0;
        }
        if (argc == 4 && std::string(argv[1]) == "seed-utp") {
            seed(argv[2], argv[3], true);
            return 0;
        }
        const std::string fourth = argc >= 5 ? std::string(argv[4]) : "";
        if (argc != 4 && !((argc == 5 || argc == 6) &&
                (fourth == "phases" || fourth == "utp-phases" ||
                    fourth == "utp" || fourth == "utp6"))) {
            throw std::runtime_error(
                "Expected torrent, output directory, peer port [phases|utp|utp-phases]");
        }
        const std::string port_text = argv[3];
        int port = 0;
        const auto parsed = std::from_chars(port_text.data(),
            port_text.data() + port_text.size(), port);
        if (parsed.ec != std::errc{} || parsed.ptr != port_text.data() + port_text.size()
            || port < 1 || port > 65535) throw std::runtime_error("Invalid port");
        if (fourth == "phases" || fourth == "utp-phases") {
            const int repeats = argc == 6 ? std::stoi(argv[5]) : 1;
            if (repeats < 1 || repeats > 128) throw std::runtime_error("Invalid repeats");
            phased_download(argv[1], argv[2], port, repeats, fourth == "utp-phases");
            return 0;
        }
        download(argv[1], argv[2], port, fourth == "utp" || fourth == "utp6", fourth == "utp6");
        flush_files(argv[1], argv[2]);
        std::cout << "{\"version\":\"" << LIBTORRENT_VERSION << "\"}\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
