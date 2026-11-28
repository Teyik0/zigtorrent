#include <libtorrent/hasher.hpp>
#include <libtorrent/version.hpp>
#include <array>
#include <charconv>
#include <chrono>
#include <cstring>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <sys/resource.h>

static double cpu_seconds() {
    rusage usage{};
    if (getrusage(RUSAGE_SELF, &usage) != 0) throw std::runtime_error("ResourceUsageFailed");
    return usage.ru_utime.tv_sec + usage.ru_stime.tv_sec
        + (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6;
}

int main(int argc, char** argv) {
    if (argc != 2) return 1;
    unsigned int repeats = 0;
    const char* end = argv[1] + std::strlen(argv[1]);
    const auto parsed = std::from_chars(argv[1], end, repeats);
    if (parsed.ec != std::errc{} || parsed.ptr != end || repeats == 0 || repeats > 65536)
        return 1;
    std::array<char, 65536> input{};
    for (std::size_t i = 0; i < input.size(); ++i)
        input[i] = static_cast<char>((i * 17 + i / 31) & 255);
    const auto start = std::chrono::steady_clock::now();
    const double cpu_start = cpu_seconds();
    libtorrent::hasher hash;
    for (unsigned int i = 0; i < repeats; ++i) hash.update(input.data(), input.size());
    const auto digest = hash.final();
    const double cpu_s = cpu_seconds() - cpu_start;
    const double wall_s = std::chrono::duration<double>(
        std::chrono::steady_clock::now() - start).count();
    std::cout << "{\"version\":\"" << LIBTORRENT_VERSION << "\",\"sha1\":\"";
    for (unsigned char byte : digest)
        std::cout << std::hex << std::setw(2) << std::setfill('0') << unsigned(byte);
    std::cout << std::dec << "\",\"bytes\":" << std::uint64_t(repeats) * input.size()
        << ",\"cpu_s\":" << cpu_s << ",\"wall_s\":" << wall_s << "}\n";
}
