#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace lt = libtorrent;

static std::string read_file(std::string const& path, std::size_t limit) {
    std::ifstream input(path, std::ios::binary | std::ios::ate);
    if (!input) throw std::runtime_error("Cannot read " + path);
    auto const length = input.tellg();
    if (length <= 0 || static_cast<std::size_t>(length) > limit)
        throw std::runtime_error("Invalid size: " + path);
    input.seekg(0);
    std::string bytes(static_cast<std::size_t>(length), '\0');
    if (!input.read(bytes.data(), length)) throw std::runtime_error("Truncated " + path);
    return bytes;
}

static std::string hex(lt::sha1_hash const& hash) {
    static char const digits[] = "0123456789abcdef";
    std::string text;
    for (auto const byte : hash) {
        auto const value = static_cast<unsigned char>(byte);
        text += digits[value >> 4];
        text += digits[value & 15];
    }
    return text;
}

static std::string hash_json(lt::info_hash_t const& hashes) {
    std::string v1 = hashes.has_v1() ? "\"" + hex(hashes.v1) + "\"" : "null";
    std::string v2 = hashes.has_v2()
        ? "\"" + hex(hashes.get(lt::protocol_version::V2)) + "\""
        : "null";
    return "\"v1\":" + v1 + ",\"v2_truncated\":" + v2;
}

static void create(int argc, char** argv) {
    if (argc != 7) throw std::runtime_error("Expected create payload root mode piece output");
    std::string const payload = argv[2];
    std::string const mode = argv[4];
    lt::create_flags_t flags{};
    if (mode == "v1") flags = lt::create_torrent::v1_only;
    else if (mode == "v2") flags = lt::create_torrent::v2_only;
    else if (mode != "hybrid") throw std::runtime_error("Invalid mode");
    auto const size = static_cast<std::int64_t>(std::filesystem::file_size(payload));
    std::vector<lt::create_file_entry> files;
    files.emplace_back(std::filesystem::path(payload).filename().string(), size);
    lt::create_torrent torrent(std::move(files), std::stoi(argv[5]), flags);
    torrent.set_root_cert(read_file(argv[3], 65536));
    lt::set_piece_hashes(torrent, std::filesystem::path(payload).parent_path().string());
    auto const bytes = torrent.generate_buf();
    std::ofstream output(argv[6], std::ios::binary);
    output.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    if (!output) throw std::runtime_error("Cannot write torrent");
    output.close();
    lt::torrent_info const info{std::string(argv[6])};
    if (info.ssl_cert().empty()) throw std::runtime_error("Torrent lacks ssl-cert");
    std::cout << "{\"verdict\":\"passed\"," << hash_json(info.info_hashes())
        << ",\"name\":\"" << info.name() << "\"}" << std::endl;
}

static lt::settings_pack settings() {
    lt::settings_pack value;
    value.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0,127.0.0.1:0s");
    value.set_str(lt::settings_pack::outgoing_interfaces, "127.0.0.1");
    value.set_bool(lt::settings_pack::enable_dht, false);
    value.set_bool(lt::settings_pack::enable_lsd, false);
    value.set_bool(lt::settings_pack::enable_upnp, false);
    value.set_bool(lt::settings_pack::enable_natpmp, false);
    value.set_bool(lt::settings_pack::enable_incoming_utp, false);
    value.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    value.set_bool(lt::settings_pack::enable_incoming_tcp, true);
    value.set_bool(lt::settings_pack::enable_outgoing_tcp, true);
    value.set_bool(lt::settings_pack::send_redundant_have, true);
    value.set_bool(lt::settings_pack::close_redundant_connections, false);
    value.set_int(lt::settings_pack::connections_limit, 4);
    value.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::all)));
    return value;
}

struct Observation {
    bool ssl = false;
    bool remote_seed = false;
    bool flushed = false;
    bool need_cert = false;
};

static void observe(lt::session& session, lt::torrent_handle handle, Observation& state) {
    std::vector<lt::peer_info> peers;
    handle.get_peer_info(peers);
    for (auto const& peer : peers) {
        if (!(peer.flags & lt::peer_info::ssl_socket))
            throw std::runtime_error("Peer connected without SSL");
        state.ssl = true;
        if (peer.flags & lt::peer_info::seed) state.remote_seed = true;
    }
    std::vector<lt::alert*> alerts;
    session.pop_alerts(&alerts);
    for (auto const* alert : alerts) {
        if (lt::alert_cast<lt::torrent_error_alert>(alert)
            || lt::alert_cast<lt::hash_failed_alert>(alert))
            throw std::runtime_error(alert->message());
        if (lt::alert_cast<lt::torrent_need_cert_alert>(alert)) state.need_cert = true;
        if (lt::alert_cast<lt::cache_flushed_alert>(alert)) state.flushed = true;
        std::cerr << alert->message() << '\n';
    }
}

struct Transfer {
    bool seed;
    int port;
    std::string expected;
    std::string actual;
};

static void transfer(lt::session& session, lt::torrent_handle handle, Transfer const& job) {
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(40);
    Observation state;
    bool announced = false;
    bool flush_requested = false;
    while (std::chrono::steady_clock::now() < deadline) {
        observe(session, handle, state);
        auto const status = handle.status();
        if (!announced && (!job.seed || status.is_seeding)) {
            std::cout << "{\"event\":\"ready\",\"port\":" << session.ssl_listen_port()
                << ",\"plain_port\":" << session.listen_port() << ",\"need_cert\":"
                << (state.need_cert ? "true" : "false") << ",\"libtorrent\":\""
                << lt::version() << "\"}" << std::endl;
            if (job.port != 0) handle.connect_peer({lt::make_address("127.0.0.1"),
                static_cast<unsigned short>(job.port)});
            announced = true;
        }
        if (!job.seed && status.is_seeding && !flush_requested) {
            handle.flush_cache();
            flush_requested = true;
        }
        auto const bytes = static_cast<std::int64_t>(job.expected.size());
        bool const complete = job.seed
            ? status.total_payload_upload >= bytes && state.remote_seed
            : status.is_seeding && state.flushed && status.total_payload_download >= bytes;
        if (complete && state.ssl) {
            if (!job.seed && read_file(job.actual, 65536) != job.expected)
                throw std::runtime_error("Payload bytes differ");
            std::cout << "{\"verdict\":\"passed\",\"observed_ssl\":true,\"bytes\":"
                << job.expected.size() << "}" << std::endl;
            return;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    throw std::runtime_error("Transfer or SSL observation deadline");
}

static void serve(int argc, char** argv) {
    if (argc != 9)
        throw std::runtime_error("Expected role torrent dir cert key dh port expected");
    bool const seed = std::string(argv[1]) == "seed";
    if (!seed && std::string(argv[1]) != "download") throw std::runtime_error("Invalid role");
    auto info = std::make_shared<lt::torrent_info>(std::string(argv[2]));
    if (info->ssl_cert().empty()) throw std::runtime_error("Expected an SSL torrent");
    Transfer job{seed, std::stoi(argv[7]), read_file(argv[8], 65536), ""};
    if (job.port < 0 || job.port > 65535) throw std::runtime_error("Invalid peer port");
    job.actual = std::string(argv[3]) + "/" + info->layout().file_path(lt::file_index_t{0});
    if (seed && read_file(job.actual, 65536) != job.expected)
        throw std::runtime_error("Seed differs");
    lt::session session(settings());
    lt::add_torrent_params params;
    params.ti = info;
    params.save_path = argv[3];
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.max_connections = 4;
    auto handle = session.add_torrent(params);
    handle.set_ssl_certificate(argv[4], argv[5], argv[6]);
    transfer(session, handle, job);
}

static void execute(int argc, char** argv) {
    if (LIBTORRENT_VERSION_MAJOR != 2 || LIBTORRENT_VERSION_MINOR != 1
        || LIBTORRENT_VERSION_TINY != 2)
        throw std::runtime_error("Reference must be libtorrent2.1.2");
    if (std::string(lt::version()) != LIBTORRENT_VERSION)
        throw std::runtime_error("Runtime/header version mismatch");
    if (argc < 2) throw std::runtime_error("Expected a role");
    if (std::string(argv[1]) == "create") return create(argc, argv);
    serve(argc, argv);
}

int main(int argc, char** argv) {
    try {
        execute(argc, argv);
        return 0;
    } catch (std::exception const& error) {
        std::cerr << "reference failure: " << error.what() << '\n';
        std::cout << "{\"verdict\":\"failed\"}" << std::endl;
        return 1;
    }
}
