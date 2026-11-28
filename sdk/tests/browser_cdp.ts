import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { access, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { bounded } from "./v2_peer_fixture.ts";

type Message = {
    id?: number;
    method?: string;
    params?: unknown;
    result?: unknown;
    error?: { message: string };
};
type Pending = { resolve: (value: unknown) => void; reject: (error: Error) => void };
const endpoint_pattern = /DevTools listening on (?<endpoint>ws:\/\/[^\s]+)/u;

export class Cdp {
    readonly socket: WebSocket;
    readonly pending = new Map<number, Pending>();
    id = 0;

    constructor(socket: WebSocket) {
        this.socket = socket;
        socket.addEventListener("message", (event) => {
            assert(typeof event.data === "string" && event.data.length <= 1_048_576);
            const message = JSON.parse(event.data) as Message;
            if (message.id === undefined) {
                return;
            }
            const pending = this.pending.get(message.id);
            assert(pending);
            this.pending.delete(message.id);
            if (message.error) {
                pending.reject(new Error(message.error.message));
            } else {
                pending.resolve(message.result);
            }
        });
        socket.addEventListener("close", () => {
            for (const value of this.pending.values()) {
                value.reject(new Error("DevToolsClosed"));
            }
            this.pending.clear();
        });
    }

    static async open(url: string): Promise<Cdp> {
        const socket = new WebSocket(url);
        try {
            await bounded(
                new Promise<void>((resolve, reject) => {
                    socket.addEventListener("open", () => resolve(), { once: true });
                    socket.addEventListener(
                        "error",
                        () => reject(new Error("DevToolsConnectFailed")),
                        { once: true }
                    );
                })
            );
            return new Cdp(socket);
        } catch (error) {
            socket.close();
            throw error;
        }
    }

    call(method: string, params: object = {}, timeout_ms = 6000): Promise<unknown> {
        assert(this.pending.size < 8);
        const id = ++this.id;
        const response = new Promise<unknown>((resolve, reject) =>
            this.pending.set(id, { reject, resolve })
        );
        this.socket.send(JSON.stringify({ id, method, params }));
        return bounded(response, timeout_ms).catch((error: Error) => {
            throw new Error(`DevTools:${method}:${error.message}`);
        });
    }

    close(): void {
        this.socket.close();
    }
}

export class Browser {
    readonly child: ChildProcess;
    readonly closed: Promise<number | null>;
    readonly directory: string;
    readonly endpoint: string;
    readonly cdp: Cdp;

    constructor(
        child: ChildProcess,
        closed: Promise<number | null>,
        directory: string,
        endpoint: string,
        cdp: Cdp
    ) {
        this.child = child;
        this.closed = closed;
        this.directory = directory;
        this.endpoint = endpoint;
        this.cdp = cdp;
    }

    static async start(binary: string): Promise<Browser> {
        await access(binary).catch(() => {
            throw new Error(`BrowserExecutableUnavailable:${binary}`);
        });
        const directory = await mkdtemp("/tmp/zigtorrent-browser-");
        await mkdir(`${directory}/Default`);
        await writeFile(
            `${directory}/Default/Preferences`,
            JSON.stringify({
                webrtc: { ip_handling_policy: "default" },
            })
        );
        const child = spawn(
            binary,
            [
                "--headless=new",
                "--disable-gpu",
                "--disable-background-networking",
                "--disable-component-update",
                "--disable-extensions",
                "--disable-sync",
                "--no-first-run",
                "--no-default-browser-check",
                "--remote-debugging-port=0",
                "--remote-debugging-address=127.0.0.1",
                `--user-data-dir=${directory}`,
                "about:blank",
            ],
            {
                detached: true,
                stdio: ["ignore", "ignore", "pipe"],
            }
        );
        const closed = new Promise<number | null>((resolve, reject) => {
            child.once("error", reject);
            child.once("close", resolve);
        });
        let stderr = "";
        try {
            const endpoint = await bounded(
                new Promise<string>((resolve, reject) => {
                    child.once("error", reject);
                    child.once("exit", () => reject(new Error(`BrowserExited:${stderr}`)));
                    child.stderr?.on("data", (bytes: Buffer) => {
                        stderr += bytes.toString();
                        if (stderr.length > 65_536) {
                            reject(new Error("BrowserOutputTooLarge"));
                            return;
                        }
                        const match = endpoint_pattern.exec(stderr)?.groups?.endpoint;
                        if (match) {
                            resolve(match);
                        }
                    });
                }),
                10_000
            );
            const cdp = await Cdp.open(endpoint);
            return new Browser(child, closed, directory, endpoint, cdp);
        } catch (error) {
            if (child.pid) {
                process.kill(-child.pid, "SIGKILL");
            }
            await bounded(closed);
            await rm(directory, { force: true, recursive: true });
            throw error;
        }
    }

    async visit(url: string): Promise<void> {
        await this.cdp.call("Target.createTarget", { url });
    }

    async close(): Promise<void> {
        try {
            await this.cdp.call("Browser.close").catch(() => undefined);
            await bounded(this.closed, 3000);
        } catch {
            if (this.child.pid) {
                process.kill(-this.child.pid, "SIGKILL");
            }
            await bounded(this.closed);
        } finally {
            this.cdp.close();
            await rm(this.directory, { force: true, recursive: true });
        }
    }
}
