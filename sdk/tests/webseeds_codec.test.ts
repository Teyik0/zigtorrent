import { expect, test } from "bun:test";
import { encode_file_paths } from "../src/file_paths_codec";
import { encode_webseeds } from "../src/webseeds_codec";

function command(): Uint8Array {
    const bytes = new Uint8Array(72);
    bytes.set(new TextEncoder().encode("ZTE1"));
    new DataView(bytes.buffer).setUint32(4, 31, true);
    new DataView(bytes.buffer).setUint32(36, 7, true);
    return bytes;
}

test("webseed codec owns nested mapping and keeps absent sources unchanged", () => {
    const source = command();
    expect(encode_webseeds(source)).toBe(source);
    expect(encode_webseeds(source, [])).toBe(source);
    const mapped = encode_file_paths(source, [{ file_index: 0, path: "renamed" }]);
    const output = encode_webseeds(mapped, [{ address: "127.0.0.1:1", url: "http://localhost/x" }]);
    const view = new DataView(output.buffer);
    expect(view.getUint32(4, true)).toBe(51);
    expect(view.getUint32(12, true)).toBe(1);
    expect(view.getUint32(36, true)).toBe(7);
    expect(view.getUint32(40 + view.getUint32(16, true) + 4, true)).toBe(42);
    mapped.fill(0);
    expect(view.getUint32(40 + view.getUint32(16, true) + 4, true)).toBe(42);
});

test("webseed codec bounds sources and rejects hostname endpoints and credentials", () => {
    const good = { address: "[::1]:443", url: "https://localhost/x" };
    expect(encode_webseeds(command(), [good]).length).toBeGreaterThan(72);
    expect(() => encode_webseeds(command(), new Array(33).fill(good))).toThrow();
    for (const address of ["localhost:80", "127.0.0.1:0", "[::xyz]:1", "1.1.1.256:1"]) {
        expect(() => encode_webseeds(command(), [{ ...good, address }])).toThrow();
    }
    for (const url of [
        "ftp://localhost/x",
        "http://a:b@localhost/x",
        "http://localhost/x?a",
        "x".repeat(2049),
    ]) {
        expect(() => encode_webseeds(command(), [{ ...good, url }])).toThrow();
    }
});

test("webseed codec captures hostile getters once before bounded encoding", () => {
    const source = command();
    let urls = 0;
    let addresses = 0;
    let lengths = 0;
    const entries = new Proxy(
        [
            {
                get address() {
                    addresses += 1;
                    return "127.0.0.1:1";
                },
                get url() {
                    urls += 1;
                    source.fill(0);
                    return "http://localhost/x";
                },
            },
        ],
        {
            get(target, key, receiver) {
                if (key === "length") {
                    lengths += 1;
                    return lengths === 1 ? 1 : 33;
                }
                return Reflect.get(target, key, receiver);
            },
        }
    );
    const output = encode_webseeds(source, entries);
    const view = new DataView(output.buffer);
    expect(urls).toBe(1);
    expect(addresses).toBe(1);
    expect(lengths).toBe(1);
    expect(view.getUint32(40 + view.getUint32(16, true) + 4, true)).toBe(31);
});

test("webseed codec carries BEP 17 http seed kinds only when requested", () => {
    const plain = encode_webseeds(command(), [{ address: "127.0.0.1:1", url: "http://a/x" }]);
    expect(new DataView(plain.buffer).getUint32(8, true)).toBe(0);
    const typed = encode_webseeds(command(), [
        { address: "127.0.0.1:1", url: "http://a/x" },
        { address: "127.0.0.1:2", kind: "http_seed", url: "http://b/seed" },
    ]);
    const view = new DataView(typed.buffer);
    expect(view.getUint32(8, true)).toBe(1);
    expect(view.getUint32(48, true)).toBe(0);
    const second = 40 + 12 + "http://a/x".length + "127.0.0.1:1".length;
    expect(view.getUint32(second + 8, true)).toBe(1);
    expect(view.getUint32(16, true)).toBe(second - 40 + 12 + 13 + 11);
    expect(() =>
        encode_webseeds(command(), [
            { address: "127.0.0.1:1", kind: "bogus" as "http_seed", url: "http://a/x" },
        ])
    ).toThrow("InvalidWebseedKind");
});

test("webseed codec omits the endpoint so the Engine or proxy resolves the URL host", () => {
    const url = "http://seed.example/x";
    const output = encode_webseeds(command(), [{ url }]);
    const view = new DataView(output.buffer);
    expect(view.getUint32(12, true)).toBe(1);
    expect(view.getUint32(16, true)).toBe(8 + url.length);
    expect(view.getUint32(40, true)).toBe(url.length);
    expect(view.getUint32(44, true)).toBe(0);
    const mixed = encode_webseeds(command(), [{ url }, { address: "127.0.0.1:1", url }]);
    expect(new DataView(mixed.buffer).getUint32(12, true)).toBe(2);
    expect(() => encode_webseeds(command(), [{ address: "", url }])).toThrow();
});
