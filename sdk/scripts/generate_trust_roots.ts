import { dlopen, ptr, toArrayBuffer } from "bun:ffi";
import { decode_snapshot, encode_command, encode_engine_open } from "../src/engine_codec.ts";
import { decode_trust, encode_trust } from "../src/trust_codec.ts";

const usage = "Usage: bun scripts/generate_trust_roots.ts ZIGTORRENT_NODE ROOTS_PEM [OUTPUT_DER]";
const default_output = "../../src/crypto/roots/bundled.der";
const [addon_path, pem_path, output_path = default_output] = process.argv.slice(2);
if (!(addon_path && pem_path)) {
    throw new Error(usage);
}
const library = dlopen(addon_path, {
    zt_engine_begin: { args: ["ptr", "usize"], returns: "u32" },
    zt_engine_release: { args: ["u32"], returns: "u32" },
    zt_engine_result_len: { args: ["u32"], returns: "u32" },
    zt_engine_result_ptr: { args: ["u32"], returns: "usize" },
    zt_engine_status: { args: ["u32"], returns: "u32" },
});

function call(request: Uint8Array): Uint8Array {
    const lease = library.symbols.zt_engine_begin(ptr(request), request.byteLength);
    try {
        if (lease === 0 || library.symbols.zt_engine_status(lease) !== 0) {
            throw new Error("NativeFailure");
        }
        const length = library.symbols.zt_engine_result_len(lease);
        const address = Number(library.symbols.zt_engine_result_ptr(lease));
        return new Uint8Array(toArrayBuffer(address, 0, length)).slice();
    } finally {
        library.symbols.zt_engine_release(lease);
    }
}

function pem_certificates(text: string): Buffer[] {
    const pattern = /-----BEGIN CERTIFICATE-----(?<body>[^-]+)-----END CERTIFICATE-----/gu;
    return [...text.matchAll(pattern)].map((match) =>
        Buffer.from((match.groups?.body ?? "").replace(/\s+/gu, ""), "base64")
    );
}

const certificates = pem_certificates(await Bun.file(pem_path).text());
const source = Buffer.concat(certificates);
const { session_id } = decode_snapshot(call(encode_engine_open({ network_autostart: false })));
try {
    const inspected = decode_trust(call(encode_trust(session_id, source)), source);
    const accepted = inspected.records
        .filter((record) => record.error === null)
        .map((record) => source.subarray(record.start, record.start + record.length));
    const bundle = Buffer.concat(accepted);
    const output = Bun.fileURLToPath(new URL(output_path, import.meta.url));
    await Bun.write(output, bundle);
    const digest = new Bun.CryptoHasher("sha256").update(bundle).digest("hex");
    process.stdout.write(
        `${accepted.length} of ${certificates.length} roots, ${bundle.byteLength} bytes, sha256 ${digest}\n`
    );
} finally {
    const close = encode_command(6, session_id);
    library.symbols.zt_engine_release(
        library.symbols.zt_engine_begin(ptr(close), close.byteLength)
    );
}
