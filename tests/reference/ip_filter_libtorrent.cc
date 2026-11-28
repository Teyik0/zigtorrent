#include <libtorrent/address.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/version.hpp>
#include <array>
#include <exception>
#include <iostream>

namespace lt = libtorrent;

struct Case {
    char const* name;
    char const* first;
    char const* last;
};

constexpr std::array<char const*, 4> queries = {
    "192.0.2.1", "::ffff:192.0.2.1", "2001:db8::1", "192.0.3.1",
};
constexpr std::array<Case, 4> cases = {{
    {"ipv4_subnet", "192.0.2.0", "192.0.2.255"},
    {"ipv6_all", "::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"},
    {"mapped_subnet", "::ffff:192.0.2.0", "::ffff:192.0.2.255"},
    {"ipv6_subnet", "2001:db8::", "2001:db8:ffff:ffff:ffff:ffff:ffff:ffff"},
}};

void write_case(Case const& value) {
    lt::ip_filter filter;
    filter.add_rule(lt::make_address(value.first), lt::make_address(value.last),
        lt::ip_filter::blocked);
    std::cout << "{\"name\":\"" << value.name << "\",\"first\":\"" << value.first
        << "\",\"last\":\"" << value.last << "\",\"queries\":[";
    for (std::size_t index = 0; index < queries.size(); ++index) {
        if (index != 0) std::cout << ',';
        std::cout << '"' << queries[index] << '"';
    }
    std::cout << "],\"blocked\":[";
    for (std::size_t index = 0; index < queries.size(); ++index) {
        if (index != 0) std::cout << ',';
        auto const flags = filter.access(lt::make_address(queries[index]));
        std::cout << ((flags & lt::ip_filter::blocked) != 0 ? "true" : "false");
    }
    std::cout << "]}";
}

int main() {
    try {
        std::cout << "{\"implementation\":\"libtorrent\",\"version\":\""
            << LIBTORRENT_VERSION << "\",\"cases\":[";
        for (std::size_t index = 0; index < cases.size(); ++index) {
            if (index != 0) std::cout << ',';
            write_case(cases[index]);
        }
        std::cout << "]}\n";
        return 0;
    } catch (std::exception const& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
