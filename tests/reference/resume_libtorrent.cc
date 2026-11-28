#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <chrono>
#include <cstdio>
#include <thread>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <sys/stat.h>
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

static void write_payload(std::string const& root) {
    mkdir(root.c_str(), 0755);
    mkdir((root + "/payload").c_str(), 0755);
    std::vector<char> first(40000);
    std::vector<char> second(20000);
    for (std::size_t index = 0; index < first.size(); ++index)
        first[index] = static_cast<char>(index * 7 + 3);
    for (std::size_t index = 0; index < second.size(); ++index)
        second[index] = static_cast<char>(index * 11 + 5);
    write_file(root + "/payload/a.bin", first);
    write_file(root + "/payload/b.bin", second);
}

static std::shared_ptr<lt::torrent_info> make_hybrid(std::string const& root) {
    lt::create_torrent creator(lt::list_files(root + "/payload"), 16384);
    creator.add_tracker("udp://tier0.example:6969/announce", 0);
    creator.add_url_seed("http://seed.example/files/");
    lt::set_piece_hashes(creator, root);
    std::vector<char> bytes;
    lt::bencode(std::back_inserter(bytes), creator.generate());
    write_file(root + "/hybrid.torrent", bytes);
    return std::make_shared<lt::torrent_info>(bytes, lt::from_span);
}

static lt::add_torrent_params resume_params(std::shared_ptr<lt::torrent_info> info,
    std::string const& root) {
    lt::add_torrent_params params;
    params.ti = info;
    params.info_hashes = info->info_hashes();
    params.name = info->name();
    params.save_path = root;
    params.flags = lt::torrent_flags::paused | lt::torrent_flags::upload_mode
        | lt::torrent_flags::share_mode | lt::torrent_flags::super_seeding
        | lt::torrent_flags::sequential_download;
    params.flags &= ~lt::torrent_flags::auto_managed;
    params.trackers = {"udp://tier0.example:6969/announce", "http://tier1.example/announce",
        "http://tier1b.example/announce"};
    params.tracker_tiers = {0, 1, 1};
    params.url_seeds = {"http://seed.example/files/"};
    params.file_priorities = {lt::download_priority_t{4}, lt::download_priority_t{1}};
    int const pieces = info->num_pieces();
    params.piece_priorities.assign(static_cast<std::size_t>(pieces), lt::download_priority_t{4});
    params.piece_priorities[1] = lt::download_priority_t{7};
    params.have_pieces.resize(pieces, false);
    params.have_pieces.set_bit(lt::piece_index_t{0});
    lt::bitfield blocks(1, true);
    params.unfinished_pieces[lt::piece_index_t{2}] = blocks;
    params.peers.emplace_back(lt::make_address("10.0.0.1"), 6881);
    params.peers.emplace_back(lt::make_address("2001:db8::1"), 6882);
    params.total_uploaded = 1024;
    params.total_downloaded = 65536;
    params.active_time = 3600;
    params.finished_time = 120;
    params.seeding_time = 60;
    params.added_time = 1699000000;
    params.completed_time = 1699000500;
    params.last_download = 1699000400;
    params.last_upload = 1699000450;
    params.upload_limit = 1000;
    params.download_limit = 2000;
    params.max_connections = 50;
    params.max_uploads = 4;
    return params;
}

static std::string hex(char const* bytes, std::size_t length) {
    static char const digits[] = "0123456789abcdef";
    std::string output;
    for (std::size_t index = 0; index < length; ++index) {
        auto const byte = static_cast<unsigned char>(bytes[index]);
        output += digits[byte >> 4];
        output += digits[byte & 15];
    }
    return output;
}

static void print_params(lt::add_torrent_params const& params) {
    std::ostringstream out;
    auto const flag = [&](char const* name, lt::torrent_flags_t bit) {
        out << "\"" << name << "\":" << (((params.flags & bit) == bit) ? "true" : "false") << ",";
    };
    out << "{\"libtorrent\":\"" << lt::version() << "\",";
    out << "\"v1\":\"" << (params.info_hashes.has_v1()
        ? hex(params.info_hashes.v1.data(), 20) : std::string()) << "\",";
    out << "\"v2\":\"" << (params.info_hashes.has_v2()
        ? hex(params.info_hashes.v2.data(), 32) : std::string()) << "\",";
    out << "\"name\":\"" << params.name << "\",";
    out << "\"save_path\":\"" << params.save_path << "\",";
    out << "\"has_info\":" << (params.ti ? "true" : "false") << ",";
    out << "\"info_valid\":" << (params.ti && params.ti->is_valid() ? "true" : "false") << ",";
    flag("paused", lt::torrent_flags::paused);
    flag("auto_managed", lt::torrent_flags::auto_managed);
    flag("upload_mode", lt::torrent_flags::upload_mode);
    flag("share_mode", lt::torrent_flags::share_mode);
    flag("super_seeding", lt::torrent_flags::super_seeding);
    flag("seed_mode", lt::torrent_flags::seed_mode);
    flag("sequential_download", lt::torrent_flags::sequential_download);
    flag("disable_dht", lt::torrent_flags::disable_dht);
    flag("disable_lsd", lt::torrent_flags::disable_lsd);
    flag("disable_pex", lt::torrent_flags::disable_pex);
    out << "\"banned_peers\":" << params.banned_peers.size() << ",";
    out << "\"trees\":" << params.merkle_trees.size() << ",";
    out << "\"file_priorities\":[";
    for (std::size_t index = 0; index < params.file_priorities.size(); ++index)
        out << (index ? "," : "") << int(static_cast<std::uint8_t>(params.file_priorities[index]));
    out << "],\"piece_priorities\":[";
    for (std::size_t index = 0; index < params.piece_priorities.size(); ++index)
        out << (index ? "," : "")
            << int(static_cast<std::uint8_t>(params.piece_priorities[index]));
    out << "],\"trackers\":[";
    for (std::size_t index = 0; index < params.trackers.size(); ++index) {
        int const tier = index < params.tracker_tiers.size() ? params.tracker_tiers[index] : 0;
        out << (index ? "," : "") << "[\"" << params.trackers[index] << "\"," << tier << "]";
    }
    out << "],\"url_seeds\":" << params.url_seeds.size() << ",";
    out << "\"peers\":" << params.peers.size() << ",";
    out << "\"have_pieces\":" << params.have_pieces.count() << ",";
    out << "\"unfinished\":" << params.unfinished_pieces.size() << ",";
    out << "\"merkle_trees\":" << params.merkle_trees.size() << ",";
    out << "\"total_uploaded\":" << params.total_uploaded << ",";
    out << "\"total_downloaded\":" << params.total_downloaded << ",";
    out << "\"active_time\":" << params.active_time << ",";
    out << "\"finished_time\":" << params.finished_time << ",";
    out << "\"seeding_time\":" << params.seeding_time << ",";
    out << "\"last_download\":" << params.last_download << ",";
    out << "\"last_upload\":" << params.last_upload << ",";
    out << "\"upload_limit\":" << params.upload_limit << ",";
    out << "\"download_limit\":" << params.download_limit << ",";
    out << "\"max_connections\":" << params.max_connections << ",";
    out << "\"max_uploads\":" << params.max_uploads << "}";
    std::cout << out.str() << std::endl;
}

static void make_v2(std::string const& root) {
    lt::create_torrent creator(lt::list_files(root + "/payload"), 16384,
        lt::create_torrent::v2_only);
    lt::set_piece_hashes(creator, root);
    std::vector<char> bytes;
    lt::bencode(std::back_inserter(bytes), creator.generate());
    write_file(root + "/v2.torrent", bytes);
}

static int write_mode(std::string const& root) {
    write_payload(root);
    make_v2(root);
    auto info = make_hybrid(root);
    lt::add_torrent_params params = resume_params(info, root);
    write_file(root + "/libtorrent.resume", lt::write_resume_data_buf(params));
    print_params(params);
    return 0;
}

static int read_mode(std::string const& path) {
    std::vector<char> bytes = read_file(path);
    lt::error_code error;
    lt::add_torrent_params params = lt::read_resume_data(bytes, error);
    if (error) {
        std::cout << "{\"error\":\"" << error.message() << "\"}" << std::endl;
        return 1;
    }
    print_params(params);
    return 0;
}

static bool tree_valid(lt::add_torrent_params const& params, lt::file_index_t index) {
    auto const& files = params.ti->files();
    auto const& tree = params.merkle_trees[index];
    if (files.pad_file_at(index) || files.file_size(index) == 0) return tree.empty();
    std::int64_t const blocks = (files.file_size(index) + 16383) / 16384;
    if (blocks == 1) return tree.empty();
    if (index >= params.merkle_tree_mask.end_index()) return false;
    auto const& mask = params.merkle_tree_mask[index];
    std::int64_t leaves = 1;
    while (leaves < blocks) leaves *= 2;
    if (mask.size() != 2 * leaves - 1) return false;
    if (static_cast<std::size_t>(mask.count()) != tree.size()) return false;
    return !tree.empty() && mask.get_bit(0) && tree[0] == files.root(index);
}

static bool trees_valid(lt::add_torrent_params const& params) {
    if (!params.ti || !params.ti->info_hashes().has_v2()) return params.merkle_trees.empty();
    auto const& files = params.ti->files();
    if (params.merkle_trees.end_index() != files.end_file()) return false;
    for (auto const index : files.file_range())
        if (!tree_valid(params, index)) return false;
    return true;
}

static bool seeds(lt::add_torrent_params params) {
    lt::settings_pack pack;
    pack.set_bool(lt::settings_pack::enable_dht, false);
    pack.set_bool(lt::settings_pack::enable_lsd, false);
    pack.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    lt::session session(pack);
    params.flags &= ~lt::torrent_flags::paused;
    params.flags &= ~lt::torrent_flags::auto_managed;
    lt::error_code error;
    lt::torrent_handle handle = session.add_torrent(std::move(params), error);
    if (error) return false;
    for (int attempt = 0; attempt < 200; ++attempt) {
        lt::torrent_status status = handle.status();
        if (status.errc) return false;
        if (status.is_seeding) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    return false;
}

static int verify_mode(std::string const& path) {
    std::vector<char> bytes = read_file(path);
    lt::error_code error;
    lt::add_torrent_params params = lt::read_resume_data(bytes, error);
    if (error) {
        std::cout << "{\"error\":\"" << error.message() << "\"}" << std::endl;
        return 1;
    }
    bool const valid = trees_valid(params);
    bool const seeding = seeds(params);
    std::cout << "{\"trees_valid\":" << (valid ? "true" : "false")
              << ",\"seeding\":" << (seeding ? "true" : "false") << "}" << std::endl;
    return 0;
}

int main(int argc, char** argv) {
    if (argc != 3) {
        std::cerr << "usage: resume_libtorrent write|read PATH" << std::endl;
        return 2;
    }
    try {
        std::string const mode = argv[1];
        if (mode == "write") return write_mode(argv[2]);
        if (mode == "read") return read_mode(argv[2]);
        if (mode == "verify") return verify_mode(argv[2]);
    } catch (std::exception const& failure) {
        std::cerr << failure.what() << std::endl;
        return 1;
    }
    std::cerr << "unknown mode" << std::endl;
    return 2;
}
