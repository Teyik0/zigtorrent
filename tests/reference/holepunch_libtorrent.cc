#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/address.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace lt = libtorrent;
using Bytes = std::vector<unsigned char>;

static lt::settings_pack settings() {
    lt::settings_pack value;
    value.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    value.set_str(lt::settings_pack::outgoing_interfaces, "127.0.0.1");
    value.set_bool(lt::settings_pack::enable_dht, false);
    value.set_bool(lt::settings_pack::enable_lsd, false);
    value.set_bool(lt::settings_pack::enable_upnp, false);
    value.set_bool(lt::settings_pack::enable_natpmp, false);
    value.set_bool(lt::settings_pack::enable_incoming_utp, false);
    value.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    value.set_bool(lt::settings_pack::allow_multiple_connections_per_ip, true);
    value.set_bool(lt::settings_pack::close_redundant_connections, false);
    value.set_int(lt::settings_pack::in_enc_policy, lt::settings_pack::pe_enabled);
    return value;
}

static Bytes from_hex(std::string const& text) {
    if (text.size() % 2 != 0) throw std::runtime_error("Odd hex length");
    Bytes bytes;
    for (std::size_t index = 0; index < text.size(); index += 2)
        bytes.push_back(static_cast<unsigned char>(std::stoul(text.substr(index, 2), nullptr, 16)));
    return bytes;
}

static std::string to_hex(Bytes const& bytes) {
    static char const digits[] = "0123456789abcdef";
    std::string text;
    for (auto byte : bytes) {
        text.push_back(digits[byte >> 4]);
        text.push_back(digits[byte & 15]);
    }
    return text;
}

static std::vector<Bytes> read_frames(std::string const& path) {
    std::ifstream input(path);
    if (!input) throw std::runtime_error("Cannot read frames");
    std::vector<Bytes> frames;
    std::string line;
    while (std::getline(input, line))
        if (!line.empty()) frames.push_back(from_hex(line));
    if (frames.size() != 3) throw std::runtime_error("Expected three Zig frames");
    return frames;
}

static std::shared_ptr<lt::torrent_info> make_torrent(std::filesystem::path const& directory) {
    std::filesystem::create_directories(directory);
    std::ofstream(directory / "payload.bin", std::ios::binary) << std::string(16384, 'z');
    lt::file_storage files;
    lt::add_files(files, (directory / "payload.bin").string());
    lt::create_torrent creator(files, 16384, lt::create_torrent::v1_only);
    lt::set_piece_hashes(creator, directory.string());
    std::vector<char> buffer;
    lt::bencode(std::back_inserter(buffer), creator.generate());
    return std::make_shared<lt::torrent_info>(buffer, lt::from_span);
}

struct Peer {
    int socket = -1;
    int extension_id = 0;
    ~Peer() { if (socket >= 0) close(socket); }

    void send_all(Bytes const& bytes) const {
        std::size_t offset = 0;
        while (offset < bytes.size()) {
            auto const sent = ::send(socket, bytes.data() + offset, bytes.size() - offset, 0);
            if (sent <= 0) throw std::runtime_error("Send failed");
            offset += static_cast<std::size_t>(sent);
        }
    }

    Bytes read_exact(std::size_t count) const {
        Bytes bytes(count);
        std::size_t offset = 0;
        while (offset < count) {
            auto const got = ::recv(socket, bytes.data() + offset, count - offset, 0);
            if (got <= 0) throw std::runtime_error("Receive failed or timed out");
            offset += static_cast<std::size_t>(got);
        }
        return bytes;
    }

    Bytes read_message() const {
        auto const header = read_exact(4);
        std::uint32_t const length = (std::uint32_t(header[0]) << 24)
            | (std::uint32_t(header[1]) << 16) | (std::uint32_t(header[2]) << 8) | header[3];
        if (length > 1 << 20) throw std::runtime_error("Oversized message");
        return read_exact(length);
    }

    Bytes await_holepunch(int local_id) const {
        for (int count = 0; count < 64; ++count) {
            auto const message = read_message();
            if (message.size() >= 2 && message[0] == 20 && message[1] == local_id)
                return Bytes(message.begin() + 2, message.end());
        }
        throw std::runtime_error("No holepunch message");
    }
};

static void open_peer(Peer& peer, int local_port, int remote_port, int local_id,
    lt::sha1_hash const& info_hash, char tag) {
    peer.socket = ::socket(AF_INET, SOCK_STREAM, 0);
    int enable = 1;
    setsockopt(peer.socket, SOL_SOCKET, SO_REUSEADDR, &enable, sizeof(enable));
    timeval timeout{5, 0};
    setsockopt(peer.socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<std::uint16_t>(local_port));
    if (bind(peer.socket, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0)
        throw std::runtime_error("Bind failed");
    address.sin_port = htons(static_cast<std::uint16_t>(remote_port));
    if (connect(peer.socket, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0)
        throw std::runtime_error("Connect failed");
    Bytes handshake{19};
    std::string const protocol = "BitTorrent protocol";
    handshake.insert(handshake.end(), protocol.begin(), protocol.end());
    Bytes reserved(8, 0);
    reserved[5] = 0x10;
    handshake.insert(handshake.end(), reserved.begin(), reserved.end());
    handshake.insert(handshake.end(), info_hash.begin(), info_hash.end());
    std::string peer_id = "-ZT0001-holepunch000";
    peer_id[19] = tag;
    handshake.insert(handshake.end(), peer_id.begin(), peer_id.end());
    peer.send_all(handshake);
    std::string const dictionary =
        "d1:md12:ut_holepunchi" + std::to_string(local_id) + "eee";
    Bytes extended{0, 0, 0, static_cast<unsigned char>(dictionary.size() + 2), 20, 0};
    extended.insert(extended.end(), dictionary.begin(), dictionary.end());
    peer.send_all(extended);
    auto const reply = peer.read_exact(68);
    if ((reply[25] & 0x10) == 0) throw std::runtime_error("Relay lacks BEP10");
    for (int count = 0; count < 16 && peer.extension_id == 0; ++count) {
        auto const message = peer.read_message();
        if (message.size() < 2 || message[0] != 20 || message[1] != 0) continue;
        std::string const text(message.begin() + 2, message.end());
        auto const key = text.find("12:ut_holepunchi");
        if (key == std::string::npos) throw std::runtime_error("Relay lacks ut_holepunch");
        peer.extension_id = std::stoi(text.substr(key + 16));
    }
    if (peer.extension_id == 0) throw std::runtime_error("Missing extension handshake");
}

static void expect(std::string const& name, Bytes const& actual, std::string const& hex) {
    std::cout << "{\"event\":\"" << name << "\",\"payload\":\"" << to_hex(actual) << "\"}"
        << std::endl;
    if (to_hex(actual) != hex) throw std::runtime_error("Unexpected " + name);
}

static lt::torrent_handle start_seed(lt::session& session, std::string const& directory) {
    auto const info = make_torrent(directory);
    lt::add_torrent_params params;
    params.ti = info;
    params.save_path = directory;
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    auto const handle = session.add_torrent(params);
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!handle.status().is_seeding || session.listen_port() == 0) {
        if (std::chrono::steady_clock::now() > deadline) throw std::runtime_error("Not seeding");
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return handle;
}

static bool holepunched_utp_peer(lt::torrent_handle const& handle, int port) {
    std::vector<lt::peer_info> peers;
    handle.get_peer_info(peers);
    for (auto const& peer : peers)
        if ((peer.flags & lt::peer_info::utp_socket) && peer.ip.port() == port) return true;
    return false;
}

static void execute_utp_target(int argc, char** argv) {
    if (argc != 5) throw std::runtime_error("Expected utp-target relay_port initiator_port dir");
    int const relay_port = std::stoi(argv[2]);
    int const initiator_port = std::stoi(argv[3]);
    auto pack = settings();
    pack.set_bool(lt::settings_pack::enable_incoming_utp, true);
    pack.set_bool(lt::settings_pack::enable_outgoing_utp, true);
    pack.set_int(lt::settings_pack::out_enc_policy, lt::settings_pack::pe_disabled);
    lt::session session(pack);
    auto const handle = start_seed(session, argv[4]);
    std::cout << "{\"event\":\"ready\",\"libtorrent\":\"" << lt::version()
        << "\",\"port\":" << session.listen_port() << "}" << std::endl;
    lt::tcp::endpoint const relay(lt::make_address_v4("127.0.0.1"),
        static_cast<std::uint16_t>(relay_port));
    handle.connect_peer(relay, {}, lt::pex_holepunch);
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(25);
    while (!holepunched_utp_peer(handle, initiator_port)) {
        if (std::chrono::steady_clock::now() > deadline)
            throw std::runtime_error("libtorrent target never dialed the initiator over uTP");
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    std::cout << "{\"event\":\"utp_target_dialed\",\"initiator_port\":" << initiator_port
        << "}" << std::endl;
    std::cout << "{\"verdict\":\"passed\"}" << std::endl;
}

static lt::settings_pack swarm_settings(bool incoming_utp) {
    auto pack = settings();
    pack.set_bool(lt::settings_pack::enable_incoming_utp, incoming_utp);
    pack.set_bool(lt::settings_pack::enable_outgoing_utp, true);
    pack.set_bool(lt::settings_pack::enable_incoming_tcp, false);
    pack.set_bool(lt::settings_pack::enable_outgoing_tcp, false);
    pack.set_int(lt::settings_pack::utp_connect_timeout, 1500);
    pack.set_int(lt::settings_pack::alert_mask, int(static_cast<std::uint32_t>(
        lt::alert_category::peer_log | lt::alert_category::connect
        | lt::alert_category::error)));
    return pack;
}

struct SwarmObservation {
    bool rendezvous_sent = false;
    bool connect_received = false;
    int peer_port = 0;
    bool holepunched = false;
};

static void observe_swarm(lt::session& session, lt::torrent_handle const& handle,
    int relay_port, int expected_port, SwarmObservation& state) {
    std::vector<lt::alert*> alerts;
    session.pop_alerts(&alerts);
    for (auto const* alert : alerts) {
        auto const text = alert->message();
        if (text.find("HOLEPUNCH") == std::string::npos) continue;
        std::cerr << text << '\n';
        if (text.find("==> HOLEPUNCH") != std::string::npos
            && text.find("rendezvous") != std::string::npos)
            state.rendezvous_sent = true;
        if (text.find("<== HOLEPUNCH") != std::string::npos
            && text.find("connect") != std::string::npos)
            state.connect_received = true;
    }
    std::vector<lt::peer_info> peers;
    handle.get_peer_info(peers);
    for (auto const& peer : peers) {
        int const port = peer.ip.port();
        if (!(peer.flags & lt::peer_info::utp_socket) || port == relay_port) continue;
        if (expected_port != 0 && port != expected_port) continue;
        if (peer.flags & (lt::peer_info::connecting | lt::peer_info::handshake)) continue;
        state.peer_port = port;
        if (peer.flags & lt::peer_info::holepunched) state.holepunched = true;
    }
}

static void execute_swarm(int argc, char** argv) {
    if (argc != 6) throw std::runtime_error("Expected role torrent dir relay_port peer_port");
    bool const initiator = std::string(argv[1]) == "lt-initiator";
    int const relay_port = std::stoi(argv[4]);
    int const peer_port = std::stoi(argv[5]);
    lt::session session(swarm_settings(initiator));
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(std::string(argv[2]));
    params.save_path = argv[3];
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    params.download_limit = 2000;
    if (!initiator) params.flags |= lt::torrent_flags::disable_pex;
    auto const handle = session.add_torrent(params);
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(45);
    while (session.listen_port() == 0) {
        if (std::chrono::steady_clock::now() > deadline) throw std::runtime_error("No port");
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    std::cout << "{\"event\":\"ready\",\"libtorrent\":\"" << lt::version()
        << "\",\"port\":" << session.listen_port() << "}" << std::endl;
    handle.connect_peer({lt::make_address_v4("127.0.0.1"),
        static_cast<std::uint16_t>(relay_port)}, {}, lt::pex_utp | lt::pex_holepunch);
    SwarmObservation state;
    while (true) {
        observe_swarm(session, handle, relay_port, peer_port, state);
        bool const done = initiator ? state.peer_port != 0 : state.holepunched;
        if (done) break;
        if (std::chrono::steady_clock::now() > deadline)
            throw std::runtime_error(initiator ? "Initiator never reached the target"
                : "Target never holepunched the initiator");
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    if (handle.status().is_seeding) throw std::runtime_error("Download completed too early");
    std::cout << "{\"event\":\"" << (initiator ? "initiator_reached" : "target_holepunched")
        << "\",\"peer_port\":" << state.peer_port << ",\"rendezvous_sent\":"
        << (state.rendezvous_sent ? "true" : "false") << ",\"connect_received\":"
        << (state.connect_received ? "true" : "false") << ",\"holepunched\":"
        << (state.holepunched ? "true" : "false") << "}" << std::endl;
    std::this_thread::sleep_for(std::chrono::milliseconds(1500));
    std::cout << "{\"verdict\":\"passed\"}" << std::endl;
}

static void execute(int argc, char** argv) {
    if (LIBTORRENT_VERSION_MAJOR != 2 || LIBTORRENT_VERSION_MINOR != 1
        || LIBTORRENT_VERSION_TINY != 2)
        throw std::runtime_error("Reference must be libtorrent2.1.2");
    if (argc > 1 && std::string(argv[1]) == "utp-target") return execute_utp_target(argc, argv);
    if (argc > 1 && (std::string(argv[1]) == "lt-initiator" || std::string(argv[1]) == "lt-target"))
        return execute_swarm(argc, argv);
    if (argc != 5) throw std::runtime_error("Expected initiator_port target_port frames dir");
    int const initiator_port = std::stoi(argv[1]);
    int const target_port = std::stoi(argv[2]);
    auto const frames = read_frames(argv[3]);
    auto const info = make_torrent(argv[4]);
    lt::session session(settings());
    lt::add_torrent_params params;
    params.ti = info;
    params.save_path = argv[4];
    params.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    auto const handle = session.add_torrent(params);
    auto const deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!handle.status().is_seeding || session.listen_port() == 0) {
        if (std::chrono::steady_clock::now() > deadline) throw std::runtime_error("Not seeding");
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    std::cout << "{\"event\":\"ready\",\"libtorrent\":\"" << lt::version()
        << "\",\"port\":" << session.listen_port() << "}" << std::endl;
    auto const hash = info->info_hashes().v1;
    Peer initiator;
    Peer target;
    open_peer(target, target_port, session.listen_port(), 7, hash, 'C');
    open_peer(initiator, initiator_port, session.listen_port(), 9, hash, 'A');
    if (initiator.extension_id != 4 || target.extension_id != 4)
        throw std::runtime_error("Unexpected libtorrent ut_holepunch id");
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    char port_hex[8];
    std::snprintf(port_hex, sizeof(port_hex), "%04x", target_port);
    char initiator_hex[8];
    std::snprintf(initiator_hex, sizeof(initiator_hex), "%04x", initiator_port);
    initiator.send_all(frames[0]);
    expect("initiator_connect", initiator.await_holepunch(9),
        std::string("01007f000001") + port_hex);
    expect("target_connect", target.await_holepunch(7),
        std::string("01007f000001") + initiator_hex);
    initiator.send_all(frames[1]);
    expect("not_connected", initiator.await_holepunch(9), "02007f000001000100000002");
    initiator.send_all(frames[2]);
    expect("no_self", initiator.await_holepunch(9),
        std::string("02007f000001") + initiator_hex + "00000004");
    std::cout << "{\"verdict\":\"passed\"}" << std::endl;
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
