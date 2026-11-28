#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <chrono>
#include <fstream>
#include <filesystem>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace lt = libtorrent;

static lt::settings_pack settings(bool utp) {
    lt::settings_pack value;
    value.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    value.set_str(lt::settings_pack::outgoing_interfaces, "127.0.0.1");
    value.set_bool(lt::settings_pack::enable_dht, false);
    value.set_bool(lt::settings_pack::enable_lsd, false);
    value.set_bool(lt::settings_pack::enable_upnp, false);
    value.set_bool(lt::settings_pack::enable_natpmp, false);
    value.set_bool(lt::settings_pack::enable_incoming_utp, utp);
    value.set_bool(lt::settings_pack::enable_outgoing_utp, utp);
    value.set_bool(lt::settings_pack::enable_incoming_tcp, !utp);
    value.set_bool(lt::settings_pack::enable_outgoing_tcp, !utp);
    value.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_forced);
    value.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_forced);
    value.set_int(lt::settings_pack::allowed_enc_level, lt::settings_pack::pe_rc4);
    value.set_bool(lt::settings_pack::prefer_rc4, true);
    value.set_bool(lt::settings_pack::send_redundant_have, true);
    value.set_bool(lt::settings_pack::close_redundant_connections, false);
    value.set_int(lt::settings_pack::connections_limit, 2);
    value.set_int(lt::settings_pack::alert_mask,
        int(static_cast<std::uint32_t>(lt::alert_category::all)));
    return value;
}

static std::string read_payload(std::string const& path) {
    std::ifstream input(path, std::ios::binary | std::ios::ate);
    if (!input) throw std::runtime_error("Cannot read payload");
    auto const length = input.tellg();
    if (length <= 0 || length > 65536) throw std::runtime_error("Invalid payload size");
    input.seekg(0);
    std::string bytes(static_cast<std::size_t>(length), '\0');
    if (!input.read(bytes.data(), length)) throw std::runtime_error("Truncated payload");
    return bytes;
}

struct Observation {
    bool rc4 = false;
    bool flushed = false;
    bool remote_seed = false;
    bool utp = false;
    bool tcp = false;
};

static void observe(lt::session& session, lt::torrent_handle handle, Observation& state) {
    std::vector<lt::peer_info> peers;
    handle.get_peer_info(peers);
    for (auto const& peer : peers) {
        if (peer.flags & lt::peer_info::plaintext_encrypted)
            throw std::runtime_error("Negotiated plaintext");
        if (peer.flags & lt::peer_info::rc4_encrypted) state.rc4 = true;
        if (peer.flags & lt::peer_info::seed) state.remote_seed = true;
        if (peer.flags & lt::peer_info::utp_socket) state.utp = true;
        else state.tcp = true;
    }
    std::vector<lt::alert*> alerts;
    session.pop_alerts(&alerts);
    for (auto const* alert : alerts) {
        if (lt::alert_cast<lt::torrent_error_alert>(alert)
            || lt::alert_cast<lt::hash_failed_alert>(alert))
            throw std::runtime_error(alert->message());
        if (lt::alert_cast<lt::cache_flushed_alert>(alert)) state.flushed = true;
        std::cerr << alert->message() << '\n';
    }
}

struct Transfer {
    bool seed;
    bool utp;
    int port;
};

static void transfer(lt::session& session, lt::torrent_handle handle, Transfer const& role,
    std::string const& expected, std::string const& actual) {
    bool const seed = role.seed;
    int const port = role.port;
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
    Observation state;
    bool connected = false;
    bool flush_requested = false;
    while (std::chrono::steady_clock::now() < deadline) {
        observe(session, handle, state);
        auto const status = handle.status();
        if (!connected && (!seed || status.is_seeding)) {
            std::cout << "{\"event\":\"ready\",\"port\":" << session.listen_port()
                << ",\"required_rc4\":true,\"libtorrent\":\"" << lt::version()
                << "\",\"revision\":\"" << LIBTORRENT_REVISION << "\"}" << std::endl;
            if (port != 0) handle.connect_peer({lt::make_address("127.0.0.1"),
                static_cast<unsigned short>(port)});
            connected = true;
        }
        if (!seed && status.is_seeding && !flush_requested) {
            handle.flush_cache();
            flush_requested = true;
        }
        bool const complete = seed
            ? status.total_payload_upload >= static_cast<std::int64_t>(expected.size())
                && state.remote_seed
            : status.is_seeding && state.flushed
                && status.total_payload_download >= static_cast<std::int64_t>(expected.size());
        if (role.utp ? state.tcp : state.utp)
            throw std::runtime_error("Peer used the wrong transport");
        bool const transport = role.utp ? state.utp : state.tcp;
        if (complete && state.rc4 && transport) {
            if (!seed && read_payload(actual) != expected)
                throw std::runtime_error("Payload bytes differ");
            std::cout << "{\"verdict\":\"passed\",\"required_rc4\":true,"
                << "\"observed_rc4\":true,\"transport\":\""
                << (role.utp ? "utp" : "tcp") << "\",\"bytes\":" << expected.size() << "}"
                << std::endl;
            return;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw std::runtime_error("Transfer or RC4 observation deadline");
}

static void execute(int argc, char** argv) {
    if (argc != 6 && argc != 7)
        throw std::runtime_error("Expected role torrent directory port expected [transport]");
    std::string const transport = argc == 7 ? argv[6] : "tcp";
    if (transport != "tcp" && transport != "utp") throw std::runtime_error("Invalid transport");
    bool const utp = transport == "utp";
    if (LIBTORRENT_VERSION_MAJOR != 2 || LIBTORRENT_VERSION_MINOR != 1
        || LIBTORRENT_VERSION_TINY != 2)
        throw std::runtime_error("Reference must be libtorrent2.1.2");
    if (std::string(lt::version()) != LIBTORRENT_VERSION)
        throw std::runtime_error("Runtime/header version mismatch");
    bool const seed = std::string(argv[1]) == "seed";
    if (!seed && std::string(argv[1]) != "download") throw std::runtime_error("Invalid role");
    std::size_t parsed = 0;
    int const port = std::stoi(argv[4], &parsed);
    if (parsed != std::string(argv[4]).size() || port < 0 || port > 65535)
        throw std::runtime_error("Invalid peer port");
    auto const expected = read_payload(argv[5]);
    auto info = std::make_shared<lt::torrent_info>(argv[2]);
    if (info->num_files() != 1 || info->num_pieces() != 1 || info->total_size() <= 0
        || info->total_size() != static_cast<std::int64_t>(expected.size())
        || !info->info_hashes().has_v1() || info->info_hashes().has_v2())
        throw std::runtime_error("Expected single-piece single-file v1 torrent");
    if (!info->trackers().empty() || !info->web_seeds().empty())
        throw std::runtime_error("Fixture must not contain trackers or web seeds");
    auto const relative = info->layout().file_path(lt::file_index_t{0});
    if (relative.empty() || relative == "." || relative == ".."
        || relative.find_first_of("/\\") != std::string::npos)
        throw std::runtime_error("Expected plain single-file fixture name");
    std::string const actual = std::string(argv[3]) + "/" + relative;
    if (seed && read_payload(actual) != expected) throw std::runtime_error("Seed differs");
    if (!seed && (!std::filesystem::is_directory(argv[3])
        || !std::filesystem::is_empty(argv[3])))
        throw std::runtime_error("Download requires a dedicated empty directory");
    lt::session session(settings(utp));
    lt::add_torrent_params params;
    params.ti = info;
    params.save_path = argv[3];
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.flags |= lt::torrent_flags::disable_pex;
    params.trackers.clear();
    params.max_connections = 2;
    auto const handle = session.add_torrent(params);
    transfer(session, handle, Transfer{seed, utp, port}, expected, actual);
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
