import assert from "node:assert/strict";
import { createSocket } from "node:dgram";
import { report_socket_errors } from "./udp_errors.ts";

const announced_port_pattern = /4:porti(?<port>\d{1,5})e/u;

export class Dht {
    readonly socket = createSocket("udp4");
    readonly good: string;
    readonly readonly_mode: boolean;
    lookups = 0;
    announces = 0;
    handoff_announces = 0;
    released = Boolean(false);
    publisher_port: number | undefined;
    readonly announced_ports = new Set<number>();
    failure: unknown = null;
    address = "";

    constructor(good: string, readonly_mode = false) {
        this.good = good;
        this.readonly_mode = readonly_mode;
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        this.socket.on("message", (bytes, remote) => {
            try {
                assert(bytes.length <= 1024);
                assert.equal(remote.address, "127.0.0.1");
                const marker = bytes.lastIndexOf("1:t4:");
                assert(marker > 0);
                const transaction = bytes.subarray(marker + 5, marker + 9);
                assert.equal(transaction.length, 4);
                assert.equal(bytes.subarray(marker + 9).toString(), "1:y1:qe");
                let body: Buffer = Buffer.alloc(0);
                if (bytes.includes(Buffer.from("1:q9:get_peers"))) {
                    if (this.readonly_mode) {
                        assert(bytes.includes(Buffer.from("2:roi1e")));
                    }
                    assert(++this.lookups <= 16);
                    body = this.contacts(remote.port);
                } else {
                    assert.equal(this.readonly_mode, false);
                    assert(bytes.includes(Buffer.from("1:q13:announce_peer")));
                    assert(bytes.includes(Buffer.from("5:token4:abcd")));
                    const port = announced_port_pattern.exec(bytes.toString("latin1"));
                    assert(port?.groups);
                    this.announced_ports.add(Number(port.groups.port));
                    this.publisher_port ??= remote.port;
                    if (remote.port === this.publisher_port) {
                        assert(++this.announces <= 8);
                    } else {
                        assert(this.released);
                        assert(++this.handoff_announces <= 8);
                    }
                }
                this.socket.send(
                    Buffer.concat([
                        Buffer.from("d1:rd2:id20:"),
                        Buffer.alloc(20, 0x31),
                        body,
                        Buffer.from("e1:t4:"),
                        transaction,
                        Buffer.from("1:y1:re"),
                    ]),
                    remote.port,
                    remote.address
                );
            } catch (error) {
                this.failure ??= error;
            }
        });
    }

    private contacts(port: number): Buffer {
        const token = Buffer.from("5:token4:abcd");
        if (!this.released || (!this.readonly_mode && port !== this.publisher_port)) {
            return Buffer.concat([Buffer.from("5:nodes0:"), token]);
        }
        const peer = Buffer.from([127, 0, 0, 1, 0, 0]);
        peer.writeUInt16BE(Number(this.good.split(":").at(-1)), 4);
        return Buffer.concat([token, Buffer.from("6:valuesl6:"), peer, Buffer.from("e")]);
    }

    async listen(): Promise<void> {
        await new Promise<void>((ready) => this.socket.bind(0, "127.0.0.1", ready));
        this.address = `127.0.0.1:${this.socket.address().port}`;
    }

    async close(): Promise<void> {
        await new Promise<void>((closed) => this.socket.close(closed));
    }
}
