#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/address.hpp>
#include <chrono>
#include <iostream>
#include <memory>
#include <poll.h>
#include <stdexcept>
#include <string>
#include <unistd.h>
#include <vector>

namespace lt = libtorrent;

static lt::settings_pack session_settings() {
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    settings.set_str(lt::settings_pack::outgoing_interfaces, "127.0.0.1");
    settings.set_bool(lt::settings_pack::enable_dht, false);
    settings.set_bool(lt::settings_pack::enable_lsd, false);
    settings.set_bool(lt::settings_pack::enable_upnp, false);
    settings.set_bool(lt::settings_pack::enable_natpmp, false);
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, false);
    settings.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    settings.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_disabled);
    settings.set_int(lt::settings_pack::connections_limit, 8);
    settings.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::all)));
    return settings;
}

static void check_alerts(lt::session& session) {
    session.wait_for_alert(std::chrono::milliseconds(25));
    std::vector<lt::alert*> alerts;
    session.pop_alerts(&alerts);
    for (const auto* alert : alerts) {
        if (const auto* failure = lt::alert_cast<lt::torrent_error_alert>(alert)) {
            throw std::runtime_error(failure->message());
        }
        if (lt::alert_cast<lt::peer_error_alert>(alert)
            || lt::alert_cast<lt::peer_disconnected_alert>(alert)) {
            std::cerr << alert->message() << std::endl;
        }
    }
}

static bool path_ends_with(const std::string& path, const std::string& suffix) {
    return path.size() >= suffix.size()
        && path.compare(path.size() - suffix.size(), suffix.size(), suffix) == 0;
}

static void seed(const char* torrent, const char* source, bool hybrid = false) {
    lt::session session(session_settings());
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(torrent);
    if (!params.ti->info_hashes().has_v2() || params.ti->info_hashes().has_v1() != hybrid) {
        throw std::runtime_error("Unexpected fixture hash versions");
    }
    params.save_path = source;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex | lt::torrent_flags::seed_mode;
    params.max_connections = 8;
    const auto& layout = params.ti->layout();
    for (const auto index : layout.file_range()) {
        const std::string path = layout.file_path(index);
        std::cerr << "file: " << path << std::endl;
        if (layout.pad_file_at(index)) continue;
        if (path_ends_with(path, "/a") || path == "a") params.renamed_files[index] = "a";
        else if (path_ends_with(path, "/nested/c")) params.renamed_files[index] = "nested/c";
        else if (path_ends_with(path, "/nested/empty")) params.renamed_files[index] = "nested/empty";
        else throw std::runtime_error("Unexpected fixture file");
    }
    const auto handle = session.add_torrent(params);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (session.listen_port() == 0) {
        if (std::chrono::steady_clock::now() >= deadline) {
            throw std::runtime_error("Listen timeout");
        }
        check_alerts(session);
    }
    std::cout << "listening: 127.0.0.1:" << session.listen_port() << std::endl;
    while (std::chrono::steady_clock::now() < deadline) {
        pollfd input{STDIN_FILENO, POLLIN, 0};
        if (poll(&input, 1, 0) < 0) throw std::runtime_error("Control input failed");
        if (input.revents & (POLLIN | POLLHUP)) {
            std::string line;
            std::getline(std::cin, line);
            if (line != "stop") throw std::runtime_error("Expected stop command");
            std::cerr << "uploaded_bytes: " << handle.status().total_payload_upload << std::endl;
            return;
        }
        check_alerts(session);
    }
    throw std::runtime_error("Seeder deadline exceeded");
}

static void download(const char* torrent, const char* target, const char* port_text,
    bool hybrid = false, bool v1 = false) {
    lt::session session(session_settings());
    const auto input = std::make_shared<lt::torrent_info>(torrent);
    if (!input->info_hashes().has_v2() || input->info_hashes().has_v1() != hybrid) {
        throw std::runtime_error("Unexpected fixture hash versions");
    }
    const auto port = std::stoul(port_text);
    if (port == 0 || port > 65535) throw std::runtime_error("Invalid peer port");
    lt::add_torrent_params params;
    params.info_hashes = hybrid ? lt::info_hash_t(input->info_hashes().v2) : input->info_hashes();
    if (v1) params.info_hashes = lt::info_hash_t(input->info_hashes().v1);
    params.save_path = target;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.max_connections = 8;
    const auto handle = session.add_torrent(params);
    handle.connect_peer(lt::tcp::endpoint(lt::make_address("127.0.0.1"),
        static_cast<unsigned short>(port)));
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(15);
    while (std::chrono::steady_clock::now() < deadline) {
        check_alerts(session);
        const auto status = handle.status();
        if (status.is_seeding) {
            std::cout << "downloaded_bytes: " << status.total_payload_download << std::endl;
            std::cout << "metadata: " << status.has_metadata << std::endl;
            if (hybrid) {
                if (!status.info_hashes.has_v1() || !status.info_hashes.has_v2()) {
                    throw std::runtime_error("Missing hybrid metadata identifiers");
                }
                std::cout << "hybrid: 1" << std::endl;
            }
            return;
        }
    }
    throw std::runtime_error("Downloader deadline exceeded");
}

int main(int argc, char** argv) {
    try {
        std::cerr << "libtorrent: " << LIBTORRENT_VERSION << std::endl;
        if (argc == 5 && (std::string(argv[1]) == "download" ||
            std::string(argv[1]) == "download-hybrid" ||
            std::string(argv[1]) == "download-hybrid-v1")) {
            const bool v1 = std::string(argv[1]) == "download-hybrid-v1";
            download(argv[2], argv[3], argv[4], std::string(argv[1]) != "download", v1);
        } else if (argc == 4 && std::string(argv[1]) == "hybrid") {
            seed(argv[2], argv[3], true);
        } else if (argc == 3) {
            seed(argv[1], argv[2]);
        } else throw std::runtime_error("Expected torrent/source or download/torrent/target/port");
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << std::endl;
        return 1;
    }
}
