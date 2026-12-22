import { randomInt } from "node:crypto";
import { createSocket } from "node:dgram";
import { createServer } from "node:net";

const attempts_max = 64;
const dynamic_port_first = 49_152;
const dynamic_ports = 16_384;

async function tcp_free(host: string, port: number): Promise<boolean> {
    const server = createServer();
    const free = await new Promise<boolean>((settle) => {
        server.once("error", () => settle(false));
        server.listen({ host, ipv6Only: host === "::1", port }, () => settle(true));
    });
    if (free) {
        await new Promise<void>((closed) => server.close(() => closed()));
    }
    return free;
}

async function udp_free(host: string, port: number): Promise<boolean> {
    const socket = createSocket(
        host === "::1" ? { ipv6Only: true, type: "udp6" } : { type: "udp4" }
    );
    const free = await new Promise<boolean>((settle) => {
        socket.once("error", () => settle(false));
        socket.bind(port, host, () => settle(true));
    });
    await new Promise<void>((closed) => socket.close(closed));
    return free;
}

export async function shared_port(): Promise<number> {
    return process.platform === "win32" ? await random_shared_port() : 0;
}

export async function random_shared_port(): Promise<number> {
    for (let attempts = 0; attempts < attempts_max; attempts += 1) {
        const port = dynamic_port_first + randomInt(dynamic_ports);
        const checks = ["127.0.0.1", "::1"].flatMap((host) => [
            tcp_free(host, port),
            udp_free(host, port),
        ]);
        const free = await Promise.all(checks);
        if (free.every(Boolean)) {
            return port;
        }
    }
    throw new Error("SharedPortUnavailable");
}
