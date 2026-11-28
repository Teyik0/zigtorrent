#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <charconv>
#include <chrono>
#include <fcntl.h>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

namespace lt = libtorrent;

static lt::settings_pack session_settings(bool utp, bool ipv6) {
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
    const auto categories = lt::alert_category::error | lt::alert_category::status
        | lt::alert_category::storage | lt::alert_category::peer | lt::alert_category::connect;
    settings.set_int(lt::settings_pack::alert_mask, int(static_cast<std::uint32_t>(categories)));
    return settings;
}

static lt::torrent_handle add_download(lt::session& session, const char* torrent_path,
                                       const char* output_path) {
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(torrent_path);
    params.save_path = output_path;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::sequential_download | lt::torrent_flags::disable_pex;
    params.max_connections = 2;
    return session.add_torrent(params);
}

static void wait_for_flush(lt::session& session, lt::torrent_handle handle) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(120);
    bool flushing = false;
    while (std::chrono::steady_clock::now() < deadline) {
        session.wait_for_alert(std::chrono::milliseconds(100));
        std::vector<lt::alert*> alerts;
        session.pop_alerts(&alerts);
        for (const auto* alert : alerts) {
            if (const auto* failure = lt::alert_cast<lt::torrent_error_alert>(alert))
                throw std::runtime_error(failure->message());
            if (lt::alert_cast<lt::hash_failed_alert>(alert))
                throw std::runtime_error("Piece hash mismatch");
            if (!flushing && lt::alert_cast<lt::torrent_finished_alert>(alert)) {
                handle.flush_cache();
                flushing = true;
            }
            if (flushing && lt::alert_cast<lt::cache_flushed_alert>(alert)) return;
        }
    }
    throw std::runtime_error("Download/flush deadline exceeded");
}

static void flush_files(const char* torrent_path, const char* output_path) {
    const auto info = lt::load_torrent_file(torrent_path).ti;
    const auto& files = info->layout();
    for (const auto index : files.file_range()) {
        if (files.pad_file_at(index)) continue;
        const std::string path = std::string(output_path) + "/" + files.file_path(index);
        const int descriptor = open(path.c_str(), O_RDWR);
        if (descriptor < 0) throw std::runtime_error("Cannot open downloaded file " + path);
        const int flush_result = fsync(descriptor);
        const int close_result = close(descriptor);
        if (flush_result != 0 || close_result != 0) throw std::runtime_error("Output flush failed");
    }
}

static int parse_port(const std::string& text) {
    int port = 0;
    const auto parsed = std::from_chars(text.data(), text.data() + text.size(), port);
    if (parsed.ec != std::errc{} || parsed.ptr != text.data() + text.size() || port < 1
        || port > 65535)
        throw std::runtime_error("Invalid port");
    return port;
}

static void dial_download(const char* torrent_path, const char* output_path, int port) {
    lt::session session(session_settings(false, false));
    const auto handle = add_download(session, torrent_path, output_path);
    handle.connect_peer({lt::make_address("127.0.0.1"), static_cast<unsigned short>(port)});
    wait_for_flush(session, handle);
    flush_files(torrent_path, output_path);
    std::cout << "{\"result\":\"downloaded\",\"received_bytes\":"
              << handle.status().total_payload_download << ",\"libtorrent\":\""
              << LIBTORRENT_VERSION << "\"}\n";
}

static void wait_incoming_ready(lt::session& session, lt::torrent_handle handle) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(5);
    while (std::chrono::steady_clock::now() < deadline) {
        const auto status = handle.status();
        if (status.errc) throw std::runtime_error(status.errc.message());
        const bool ready = status.state == lt::torrent_status::downloading
            || status.state == lt::torrent_status::finished
            || status.state == lt::torrent_status::seeding;
        if (ready && session.listen_port() != 0) return;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    throw std::runtime_error("Download torrent not ready for incoming peers");
}

static void listen_download(const char* torrent_path, const char* output_path, bool utp,
                            bool ipv6) {
    auto settings = session_settings(utp, ipv6);
    settings.set_bool(lt::settings_pack::enable_outgoing_tcp, false);
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    lt::session session(settings);
    const auto handle = add_download(session, torrent_path, output_path);
    wait_incoming_ready(session, handle);
    std::cout << "listening: " << (ipv6 ? "[::1]:" : "127.0.0.1:") << session.listen_port()
              << std::endl;
    wait_for_flush(session, handle);
    flush_files(torrent_path, output_path);
    std::cout << "{\"result\":\"downloaded\",\"received_bytes\":"
              << handle.status().total_payload_download << ",\"outgoing_tcp\":false,"
              << "\"outgoing_utp\":false,\"libtorrent\":\"" << LIBTORRENT_VERSION << "\"}\n";
}

int main(int argc, char** argv) {
    try {
        if (argc == 4) {
            dial_download(argv[1], argv[2], parse_port(argv[3]));
            return 0;
        }
        if (argc != 5) throw std::runtime_error("Expected torrent output port | tcp|utp ipv4|ipv6");
        const std::string transport = argv[3];
        const std::string family = argv[4];
        if (transport != "tcp" && transport != "utp") throw std::runtime_error("Invalid transport");
        if (family != "ipv4" && family != "ipv6") throw std::runtime_error("Invalid family");
        listen_download(argv[1], argv[2], transport == "utp", family == "ipv6");
        return 0;
    } catch (const std::exception& failure) {
        std::cerr << failure.what() << '\n';
        return 1;
    }
}
