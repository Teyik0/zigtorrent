import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { resolve, join, basename } from "node:path";

const [source_arg, binary_arg, report_arg] = process.argv.slice(2);
if (!source_arg || !binary_arg || !report_arg) {
    throw new Error("Usage: bun bench/upstream/corpus.ts UPSTREAM_SOURCE CORPUS_BINARY REPORT");
}
const source = resolve(source_arg);
const binary = resolve(binary_arg);
const specification = readFileSync(join(source, "test/test_torrent_info.cpp"), "utf8");
const success_start = specification.indexOf("static test_torrent_t const test_torrents[]");
const failure_start = specification.indexOf("test_failing_torrent_t test_error_torrents[]");
if (success_start < 0 || failure_start < success_start) throw new Error("Unknown upstream layout");
const sections = [
    { expected: true, text: specification.slice(success_start, failure_start) },
    {
        expected: false,
        text: specification.slice(
            failure_start,
            specification.indexOf("} // anonymous namespace", failure_start),
        ),
    },
];
const records = [];
for (const section of sections) {
    for (const match of section.text.matchAll(/^\s*\{\s*"([^"\n]+\.torrent)"/gm)) {
        const name = match[1];
        if (basename(name) !== name) throw new Error("Unsafe fixture filename");
        const path = join(source, "test/test_torrents", name);
        const process = Bun.spawn([binary, path], {
            stdout: "pipe",
            stderr: "pipe",
            timeout: 5000,
        });
        const [stdout, stderr, code] = await Promise.all([
            new Response(process.stdout).text(),
            new Response(process.stderr).text(),
            process.exited,
        ]);
        const actual = code === 0 ? JSON.parse(stdout) : null;
        const errors = [actual?.v1_error, actual?.v2_error];
        let difference = null;
        if (actual && actual.accepted !== section.expected) {
            if (actual.accepted && actual.length_bytes === "0") difference = "empty-data-policy";
            else if (actual.accepted) difference = "unexpected-acceptance";
            else if (errors.some((error) => ["InvalidPath", "InvalidText"].includes(error))) {
                difference = "strict-path-policy";
            } else if (errors.includes("UnsortedKeys")) difference = "strict-bencode-order";
            else if (
                errors.includes("UnsupportedFileAttributes") ||
                name === "symlink_zero_size.torrent"
            ) {
                difference = "unsupported-file-attributes";
            } else if (
                errors.some((error) => ["MissingPieceLayers", "MissingPieceLayer"].includes(error))
            ) {
                difference = "complete-layer-admission-required";
            } else if (errors.includes("InvalidFormat") && readFileSync(path).at(-1) === 10) {
                difference = "strict-trailing-data";
            } else difference = "unclassified-rejection";
        }
        records.push({
            difference,
            name,
            expected_accepted: section.expected,
            actual,
            exit_code: code,
            stderr,
            agrees: actual !== null && actual.accepted === section.expected,
            fixture_sha256: createHash("sha256").update(readFileSync(path)).digest("hex"),
        });
    }
}
if (records.length < 50) throw new Error("Upstream corpus unexpectedly incomplete");
writeFileSync(
    resolve(report_arg),
    JSON.stringify(
        {
            classification:
                "adapted acceptance corpus, not execution of C++ unit tests against Zig",
            binary_sha256: createHash("sha256").update(readFileSync(binary)).digest("hex"),
            specification_sha256: createHash("sha256").update(specification).digest("hex"),
            total: records.length,
            agreements: records.filter((record) => record.agrees).length,
            records,
        },
        null,
        2,
    ) + "\n",
);
console.log(
    JSON.stringify({
        total: records.length,
        agreements: records.filter((record) => record.agrees).length,
        mismatches: records.filter((record) => !record.agrees).map((record) => record.name),
    }),
);
