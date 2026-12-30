#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <pthread.h>
#include <fcntl.h>
#include <signal.h>
#include <errno.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/uio.h>
#ifdef __linux__
#include <sys/sendfile.h>
#endif
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
static int wire;
static int port;
static uint64_t piece;
static uint64_t total;
#define F (16384 + 13)
#define Q 65536
typedef struct {
    uint64_t at, end;
} run;
typedef struct {
    int fd;
    unsigned char in[Q];
    run q[Q];
} conn;
static int send_wire(int fd, off_t at, off_t *n) {
#ifdef __linux__
    ssize_t sent = sendfile(fd, wire, &at, *n);
    *n = sent > 0 ? sent : 0;
    return sent < 0 ? -1 : 0;
#else
    return sendfile(wire, fd, at, n, NULL, 0);
#endif
}
static void *serve(void *arg) {
    conn *c = arg;
    int fd = c->fd;
    unsigned char *in = c->in;
    run *q = c->q;
    size_t have = 0;
    int greeted = 0;
    unsigned char hello[78];
    uint16_t h = 0, t = 0;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    fcntl(fd, F_SETFL, O_NONBLOCK);
    for (;;) {
        struct pollfd p = {fd, POLLIN | (h != t ? POLLOUT : 0), 0};
        poll(&p, 1, -1);
        for (;;) {
            ssize_t n = recv(fd, in + have, Q - have, 0);
            if (n == 0) goto out;
            if (n < 0) {
                if (errno == EAGAIN) break;
                goto out;
            }
            have += n;
            size_t at = 0;
            if (!greeted) {
                if (have < 68) continue;
                memcpy(hello, in, 68);
                memset(hello + 20, 0, 8);
                hello[27] = 4;
                char id[21];
                snprintf(id, 21, "-FS0001-%012d", port);
                memcpy(hello + 48, id, 20);
                memcpy(hello + 68, "\0\0\0\1\x0e\0\0\0\1\1", 10);
                if (write(fd, hello, 78) != 78) goto out;
                greeted = 1;
                at = 68;
            }
            for (;;) {
                if (have - at < 4) break;
                uint32_t len;
                memcpy(&len, in + at, 4);
                len = ntohl(len);
                if (len > 60000) goto out;
                if (have - at < len + 4) break;
                if (len == 13 && in[at + 4] == 6) {
                    uint32_t i, b;
                    memcpy(&i, in + at + 5, 4);
                    memcpy(&b, in + at + 9, 4);
                    uint64_t a = (ntohl(i) * (piece / 16384) + ntohl(b) / 16384) * F;
                    if (a + F > total) goto out;
                    uint16_t last = t - 1;
                    if (h != t && q[last].end == a)
                        q[last].end += F;
                    else {
                        q[t].at = a;
                        q[t].end = a + F;
                        t++;
                    }
                }
                at += len + 4;
            }
            memmove(in, in + at, have - at);
            have -= at;
        }
        while (h != t) {
            run *r = &q[h];
            off_t n = r->end - r->at;
            if (n > 4194304) n = 4194304;
            int e = send_wire(fd, r->at, &n);
            if (e < 0 && errno != EAGAIN && errno != EINTR) goto out;
            r->at += n;
            if (r->at == r->end) h++;
            if (e < 0) break;
            struct pollfd p2 = {fd, POLLIN, 0};
            if (poll(&p2, 1, 0) > 0) break;
        }
    }
out:
    close(fd);
    free(c);
    return 0;
}
int main(int n, char **v) {
    signal(SIGPIPE, SIG_IGN);
    wire = open(v[1], O_RDONLY);
    total = lseek(wire, 0, SEEK_END);
    port = atoi(v[2]);
    piece = atoll(v[3]) * 1024;
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(port)};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (void *)&a, sizeof a)) {
        perror("bind");
        return 1;
    }
    listen(s, 64);
    puts("ready");
    fflush(stdout);
    for (;;) {
        int fd = accept(s, 0, 0);
        if (fd < 0) continue;
        conn *c = calloc(1, sizeof(conn));
        c->fd = fd;
        pthread_t th;
        pthread_create(&th, 0, serve, c);
        pthread_detach(th);
    }
}
