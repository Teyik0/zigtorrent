import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { CreateTorrentOptions, Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { observe, Process } from "./v2_utp_fixture.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const root = await mkdtemp(join(tmpdir(), `zt-creation-${runtime}-`));
const reference = process.argv.find((arg) => arg.startsWith("--reference="))?.slice(12);
const cli_argument = process.argv.find((arg) => arg.startsWith("--cli="))?.slice(6);
const cli = cli_argument === undefined ? undefined : resolve(cli_argument);
console.log(JSON.stringify({ phase: "starting", root, runtime }));

async function listening(engine: Engine, handle: number): Promise<TransferSnapshot> {
    for (let attempt = 0; attempt < 2000; attempt += 1) {
        const value = unwrap(await engine.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.message ?? "SeedFailed");
        if (value.listening && value.bound_address) {
            return value;
        }
        await new Promise((done) => setTimeout(done, 5));
    }
    throw new Error("SeedListenerTimeout");
}

function expected_single_hash(data: Uint8Array, name: string): string {
    const hashes: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += 16_384) {
        hashes.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + 16_384))
                .digest()
        );
    }
    const pieces = Buffer.concat(hashes);
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${data.length}e4:name${Buffer.byteLength(name)}:${name}` +
                `12:piece lengthi16384e6:pieces${pieces.length}:`
        ),
        pieces,
        Buffer.from("e"),
    ]);
    return createHash("sha1").update(info).digest("hex");
}

async function full_input_budget(engine: Engine, options: CreateTorrentOptions): Promise<void> {
    const prefix = "http://127.0.0.1:1/";
    const trackers = Array.from({ length: 16 }, (_value, index) => {
        const start = `${prefix}${index}`;
        return start + "a".repeat(2048 - start.length);
    });
    const bytes = unwrap(
        await engine.create_torrent({
            ...options,
            comment: "漢".repeat(4096),
            created_by: "c".repeat(4096),
            trackers,
        })
    );
    assert(bytes.length > 48_000);
    assert.equal(
        unwrap(inspector.inspect(bytes)).info_hash,
        expected_single_hash(data, basename(options.path))
    );
    await writeFile(join(root, "full-input-budget.torrent"), bytes);
}

async function rejection_cases(engine: Engine, single: string): Promise<void> {
    assert.equal((await engine.create_torrent({ path: "relative" })).error?.code, "InvalidPath");
    assert.equal(
        (await engine.create_torrent({ path: `${single}.missing` })).error?.code,
        "FileNotFound"
    );
    assert.equal(
        (await engine.create_torrent({ path: single, private_torrent: true })).error?.code,
        "InvalidTrackerList"
    );
    const linked = join(root, "linked");
    await symlink(single, linked);
    assert.equal((await engine.create_torrent({ path: linked })).error?.code, "InvalidFileKind");
    const many = join(root, "many");
    await mkdir(many);
    for (let index = 0; index < 65; index += 1) {
        await writeFile(join(many, String(index)), "x");
    }
    const created = unwrap(await engine.create_torrent({ path: many }));
    assert.ok(created.byteLength > 65 * 10);
    unwrap(await engine.rate_limits());
}

async function exact_folder(directory: string, expected: Uint8Array): Promise<void> {
    assert.deepEqual(
        await readFile(join(directory, "a")),
        Buffer.from(expected.subarray(0, 65_537))
    );
    assert.deepEqual(
        await readFile(join(directory, "dir", "b")),
        Buffer.from(expected.subarray(65_537))
    );
    assert.equal((await readFile(join(directory, "dir", "empty"))).length, 0);
}

async function cli_command(binary: string, name: string, args: string[]): Promise<Process> {
    const child = new Process(binary, ["create", ...args], root);
    try {
        await bounded(child.closed, 12_000);
        return child;
    } finally {
        await writeFile(join(root, `cli-${name}.stdout.log`), child.output);
        await writeFile(join(root, `cli-${name}.stderr.log`), child.errors);
        await child.stop();
    }
}

async function cli_creation(engine: Engine, binary: string): Promise<void> {
    for (const kind of ["single", "folder", "default", "tracker"] as const) {
        const path = kind === "single" || kind === "default" ? single : source;
        const output = `cli-${kind}.torrent`;
        const args = [basename(path), output];
        const trackers = kind === "tracker" ? ["http://127.0.0.1:1/announce"] : undefined;
        if (kind !== "default") {
            args.push("16384");
        }
        if (trackers) {
            args.push(...trackers);
        }
        const child = await cli_command(binary, kind, args);
        assert.equal(child.child.exitCode, 0, child.errors);
        const expected = unwrap(
            await engine.create_torrent({
                path,
                piece_length_bytes: kind === "default" ? undefined : 16_384,
                trackers,
            })
        );
        assert.deepEqual(await readFile(join(root, output)), Buffer.from(expected));
        const duplicate = await cli_command(binary, `${kind}-existing`, args);
        assert.equal(duplicate.child.exitCode, 1);
        assert(duplicate.errors.includes("PathAlreadyExists"));
        assert.deepEqual(await readFile(join(root, output)), Buffer.from(expected));
    }
    const linked = await cli_command(binary, "link", ["linked", "cli-link.torrent"]);
    assert.equal(linked.child.exitCode, 1);
    assert(linked.errors.includes("InvalidFileKind"));
    await assert.rejects(() => readFile(join(root, "cli-link.torrent")), { code: "ENOENT" });
}

async function reference_download(binary: string, address: string, kind: string): Promise<void> {
    assert(address.startsWith("127.0.0.1:"));
    const output = join(root, `cpp-${kind}`);
    await mkdir(output);
    const child = new Process(binary, [
        join(root, `${kind}.torrent`),
        output,
        address.slice(address.lastIndexOf(":") + 1),
    ]);
    try {
        assert.equal(await bounded(child.closed, 20_000), 0, child.errors);
        await exact_folder(join(output, "source"), data);
    } finally {
        await writeFile(join(root, `cpp-${kind}.stdout.log`), child.output);
        await writeFile(join(root, `cpp-${kind}.stderr.log`), child.errors);
        await child.stop();
    }
}

async function reference_seed(engine: Engine, binary: string, torrent: Uint8Array): Promise<void> {
    const child = new Process(binary, ["seed", join(root, "folder.torrent"), root]);
    let handle = 0;
    try {
        const address = await child.address();
        const hash = unwrap(inspector.inspect(torrent)).info_hash;
        const output = join(root, "zig-download");
        handle = unwrap(
            await engine.start({
                magnet: `magnet:?xt=urn:btih:${hash}&x.pe=${address}`,
                output_path: output,
                timeout_ms: 20_000,
                torrent,
                transport: "tcp",
            })
        );
        const snapshot = await observe(
            engine,
            handle,
            (value) => value.state === "complete",
            20_000
        );
        assert.equal(snapshot.verified_bytes, BigInt(data.length));
        assert.equal(snapshot.written_bytes, BigInt(data.length));
        assert(snapshot.received_bytes !== null && snapshot.received_bytes > 0n);
        await exact_folder(output, data);
        assert(child.child.stdin);
        child.child.stdin.end("stop\n");
        assert.equal(await bounded(child.closed, 3000), 0, child.errors);
    } finally {
        if (handle !== 0) {
            unwrap(await engine.remove(handle));
        }
        await writeFile(join(root, "cpp-seed.stdout.log"), child.output);
        await writeFile(join(root, "cpp-seed.stderr.log"), child.errors);
        await child.stop();
    }
}

const source = join(root, "source");
await mkdir(join(source, "dir"), { recursive: true });
const single = join(root, "single.bin");
const data = new Uint8Array(131_089);
for (let index = 0; index < data.length; index += 1) {
    data[index] = (index * 37 + Math.floor(index / 251)) % 256;
}
await writeFile(single, data);
await writeFile(join(source, "a"), data.subarray(0, 65_537));
await writeFile(join(source, "dir", "b"), data.subarray(65_537));
await writeFile(join(source, "dir", "empty"), "");
const engine = unwrap(await module.create_engine({ native_path: addon, network_autostart: false }));
const inspector = unwrap(await module.create_inspector({ native_path: addon }));
const options: CreateTorrentOptions = {
    comment: "créé pour Tofu",
    created_by: "Tofu/integration",
    path: single,
    piece_length_bytes: 16_384,
};
let cpp_interop = false;
try {
    const bytes = unwrap(await engine.create_torrent(options));
    const metadata = unwrap(inspector.inspect(bytes));
    assert.equal(metadata.name, basename(single));
    assert.equal(metadata.info_hash, expected_single_hash(data, basename(single)));
    assert.equal(metadata.length_bytes, BigInt(data.length));
    assert.equal(metadata.piece_count, 9);
    await writeFile(join(root, "single.torrent"), bytes);
    await full_input_budget(engine, options);
    const folder_options = { ...options, path: source };
    const folder = unwrap(await engine.create_torrent(folder_options));
    const catalogue = unwrap(inspector.inspect(folder));
    assert.equal(catalogue.name, "source");
    assert.equal(catalogue.files.length, 3);
    assert.deepEqual(
        catalogue.files.map((file) => file.length_bytes),
        [65_537n, 65_552n, 0n]
    );
    assert.deepEqual(unwrap(await engine.create_torrent(folder_options)), folder);
    await writeFile(join(root, "folder.torrent"), folder);
    const private_torrent = unwrap(
        await engine.create_torrent({
            ...folder_options,
            private_torrent: true,
            trackers: ["http://127.0.0.1:1/announce"],
        })
    );
    assert.notEqual(unwrap(inspector.inspect(private_torrent)).info_hash, catalogue.info_hash);
    await writeFile(join(root, "private.torrent"), private_torrent);
    const concurrent = await Promise.all([
        engine.create_torrent(options),
        engine.create_torrent(options),
    ]);
    assert.equal(concurrent[0]?.error, null);
    assert.equal(concurrent[1]?.error, null);
    assert.deepEqual(concurrent[1]?.data, concurrent[0]?.data);
    await rejection_cases(engine, single);
    if (cli) {
        await cli_creation(engine, cli);
    }
    const first = unwrap(
        await engine.start_seed({ announce_trackers: false, source_path: source, torrent: folder })
    );
    const second = unwrap(
        await engine.start_seed({ announce_trackers: false, source_path: source, torrent: folder })
    );
    const first_ready = await listening(engine, first);
    await listening(engine, second);
    assert.deepEqual(unwrap(await engine.create_torrent(folder_options)), folder);
    if (reference) {
        assert(first_ready.bound_address);
        await reference_download(reference, first_ready.bound_address, "folder");
    }
    unwrap(await engine.remove(first));
    unwrap(await engine.remove(second));
    if (reference) {
        await reference_seed(engine, reference, folder);
        const private_seed = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                source_path: source,
                torrent: private_torrent,
            })
        );
        try {
            const ready = await listening(engine, private_seed);
            assert(ready.bound_address);
            await reference_download(reference, ready.bound_address, "private");
        } finally {
            unwrap(await engine.remove(private_seed));
        }
        cpp_interop = true;
    }
    assert.deepEqual(await readFile(single), Buffer.from(data));
    const pending = engine.create_torrent(folder_options);
    unwrap(await engine.close());
    assert.equal((await pending).error?.code, "EngineClosed");
    const replacement = unwrap(
        await module.create_engine({ native_path: addon, network_autostart: false })
    );
    try {
        assert.deepEqual(unwrap(await replacement.create_torrent(options)), bytes);
    } finally {
        unwrap(await replacement.close());
    }
    await writeFile(
        join(root, "outcome.json"),
        JSON.stringify(
            {
                cli_exact_sdk: cli !== undefined,
                close_reopen: true,
                concurrent_busy: true,
                cpp_interop,
                exact_bytes: data.length,
                result: "passed",
                runtime,
                single,
                source,
                two_seed_slots_creation: true,
            },
            null,
            2
        )
    );
    console.log(JSON.stringify({ result: "creation API passed", root, runtime }));
} finally {
    unwrap(await engine.close());
}
