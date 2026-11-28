#include <iostream>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/version.hpp>

int main(int argc, char** argv) try {
    if (argc != 3) return 2;
    libtorrent::error_code error;
    auto loaded = libtorrent::load_torrent_file(argv[1]);
    auto const& info = *loaded.ti;
    auto params = libtorrent::parse_magnet_uri(argv[2], error);
    if (error || info.num_files() > 8192) return 4;
    std::cout << "libtorrent: " << LIBTORRENT_VERSION << '\n';
    auto const& files = info.layout();
    for (auto index : files.file_range()) {
        auto const position = static_cast<int>(index);
        auto const selected = position < static_cast<int>(params.file_priorities.size())
            ? params.file_priorities[position] != libtorrent::dont_download
            : !(params.flags & libtorrent::torrent_flags::default_dont_download);
        std::cout << position << '\t' << files.pad_file_at(index) << '\t'
            << selected << '\t' << files.file_path(index) << '\n';
    }
} catch (std::exception const& error) {
    std::cerr << error.what() << '\n';
    return 3;
}
