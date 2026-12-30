#include <arpa/inet.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <vector>

namespace {

struct Packet {
    double due_ms;
    size_t client;
    std::vector<char> bytes;
};

struct Client {
    sockaddr_in address;
    int upstream;
};

double now_ms() {
    timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return value.tv_sec * 1e3 + value.tv_nsec / 1e6;
}

sockaddr_in loopback(int port) {
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    return address;
}

int open_socket(int port) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    for (int size = 8 << 20; size > 1 << 16; size = size * 3 / 4)
        if (setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, sizeof size) == 0) break;
    int size = 4 << 20;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, sizeof size);
    sockaddr_in address = loopback(port);
    if (bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof address)) std::exit(3);
    return fd;
}

double wait_until(const std::deque<Packet>& up, const std::deque<Packet>& down) {
    double wait_ms = 1000;
    const double now = now_ms();
    if (!up.empty()) wait_ms = std::min(wait_ms, up.front().due_ms - now);
    if (!down.empty()) wait_ms = std::min(wait_ms, down.front().due_ms - now);
    return wait_ms;
}

}  // namespace

int main(int argc, char** argv) {
    const int listener = open_socket(std::atoi(argv[1]));
    const sockaddr_in target = loopback(std::atoi(argv[2]));
    const double half_trip_ms = std::atof(argv[3]) / 2;
    const double bytes_per_ms = argc > 4 ? std::atof(argv[4]) * 1048.576 : 0;
    const double queue_ms = argc > 5 ? std::atof(argv[5]) : 100;
    std::vector<Client> clients;
    std::deque<Packet> up, down;
    double last_ms = 0;
    char buffer[4096];
    std::puts("ready");
    std::fflush(stdout);
    for (;;) {
        std::vector<pollfd> polled{{listener, POLLIN, 0}};
        for (const Client& client : clients) polled.push_back({client.upstream, POLLIN, 0});
        const double wait_ms = wait_until(up, down);
        if (wait_ms > 0 && wait_ms < 1) usleep(static_cast<useconds_t>(wait_ms * 600));
        poll(polled.data(), polled.size(), wait_ms < 1 ? 0 : static_cast<int>(wait_ms));
        for (int count = 0; polled[0].revents && count < 64; ++count) {
            sockaddr_in address;
            socklen_t length = sizeof address;
            const ssize_t received = recvfrom(listener, buffer, sizeof buffer, MSG_DONTWAIT,
                                              reinterpret_cast<sockaddr*>(&address), &length);
            if (received < 0) break;
            size_t index = 0;
            while (index < clients.size() && clients[index].address.sin_port != address.sin_port)
                ++index;
            if (index == clients.size()) clients.push_back({address, open_socket(0)});
            up.push_back({now_ms() + half_trip_ms, index, {buffer, buffer + received}});
        }
        for (size_t index = 0; index + 1 < polled.size(); ++index) {
            for (int count = 0; polled[index + 1].revents && count < 64; ++count) {
                const ssize_t received =
                    recv(clients[index].upstream, buffer, sizeof buffer, MSG_DONTWAIT);
                if (received < 0) break;
                const double now = now_ms();
                last_ms = std::max(last_ms, now);
                if (bytes_per_ms != 0) {
                    if (last_ms - now > queue_ms) continue;
                    last_ms += received / bytes_per_ms;
                }
                down.push_back({last_ms + half_trip_ms, index, {buffer, buffer + received}});
            }
        }
        const double now = now_ms();
        for (; !up.empty() && up.front().due_ms <= now; up.pop_front())
            sendto(clients[up.front().client].upstream, up.front().bytes.data(),
                   up.front().bytes.size(), 0, reinterpret_cast<const sockaddr*>(&target),
                   sizeof target);
        for (; !down.empty() && down.front().due_ms <= now; down.pop_front())
            sendto(listener, down.front().bytes.data(), down.front().bytes.size(), 0,
                   reinterpret_cast<const sockaddr*>(&clients[down.front().client].address),
                   sizeof target);
    }
}
