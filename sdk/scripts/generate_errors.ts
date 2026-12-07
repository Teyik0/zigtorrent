import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const errors_url = new URL("../../src/bindings/errors.zig", import.meta.url);
const source_root = fileURLToPath(new URL("../../src/", import.meta.url));
const enum_open = "pub const Code = enum(u32) {";
const name_pattern = /\berror\.(?<name>[A-Z][A-Za-z0-9_]+)\b/gu;
const set_pattern = /\berror\s*\{(?<body>[^{}]*)\}/gu;
const member_pattern = /^\s*(?<name>[A-Z][A-Za-z0-9_]+)\s*$/u;
const std_dir_pattern = /\.std_dir = (?<path>"(?:[^"\\]|\\.)+")/u;

function enum_body(source: string): string {
    const body = source.split(enum_open, 2)[1]?.split("};", 1)[0];
    if (!body) {
        throw new Error("MissingNativeErrorCodes");
    }
    return body;
}

function parse_codes(source: string): string[] {
    const matches = Array.from(
        enum_body(source).matchAll(/^ {4}(?<code>\w+) = (?<index>\d+),$/gmu)
    );
    const codes = matches.map((match, index) => {
        const code = match.groups?.code;
        if (code === undefined || Number(match.groups?.index) !== index) {
            throw new Error("NonContiguousNativeErrorCodes");
        }
        return code;
    });
    if (codes.length === 0 || codes[0] !== "NativeFailure") {
        throw new Error("InvalidNativeErrorCodes");
    }
    return codes;
}

function zig_files(root: string): string[] {
    const files: string[] = [];
    const pending = [root];
    while (pending.length > 0) {
        const directory = pending.pop() as string;
        for (const entry of readdirSync(directory, { withFileTypes: true })) {
            const path = join(directory, entry.name);
            if (entry.isDirectory()) {
                pending.push(path);
            } else if (entry.isFile() && entry.name.endsWith(".zig")) {
                files.push(path);
            }
        }
    }
    return files.sort();
}

function std_directory(): string {
    const result = Bun.spawnSync(["zig", "env"], { stderr: "pipe", stdout: "pipe" });
    const output = result.stdout.toString();
    const match = std_dir_pattern.exec(output);
    const path = match?.groups?.path;
    if (result.exitCode !== 0 || path === undefined) {
        throw new Error("ZigStdDirectoryUnavailable");
    }
    return JSON.parse(path) as string;
}

function collect_names(roots: readonly string[]): Set<string> {
    const names = new Set<string>();
    for (const root of roots) {
        for (const file of zig_files(root)) {
            const text = readFileSync(file, "utf8");
            for (const match of text.matchAll(name_pattern)) {
                names.add(match.groups?.name as string);
            }
            for (const match of text.matchAll(set_pattern)) {
                for (const member of (match.groups?.body ?? "").split(",")) {
                    const found = member_pattern.exec(member.replace(/\/\/[^\n]*/gu, ""));
                    const name = found?.groups?.name;
                    if (name !== undefined) {
                        names.add(name);
                    }
                }
            }
        }
    }
    return names;
}

function append_codes(
    source: string,
    codes: readonly string[],
    missing: readonly string[]
): string {
    const start = source.indexOf(enum_open) + enum_open.length;
    const end = source.indexOf("};", start);
    const appended = missing.map((name, offset) => `    ${name} = ${codes.length + offset},\n`);
    return source.slice(0, end) + appended.join("") + source.slice(end);
}

async function discover_codes(checking: boolean): Promise<string[]> {
    const errors_source = await Bun.file(errors_url).text();
    const existing = parse_codes(errors_source);
    const known = new Set(existing);
    const discovered = collect_names([source_root, std_directory()]);
    const missing = Array.from(discovered)
        .filter((name) => !known.has(name))
        .sort();
    if (missing.length > 0) {
        if (checking) {
            throw new Error(`NativeErrorNamesWithoutCodes: ${missing.slice(0, 20).join(", ")}`);
        }
        await Bun.write(errors_url, append_codes(errors_source, existing, missing));
    }
    return [...existing, ...missing];
}

function generated_outputs(codes: readonly string[]) {
    const union = codes.map((code) => `    | "${code}"`).join("\n");
    const lines = codes.join("\n");
    const runtime = `export type ErrorCode =
${union};

const names_text = \`${lines}\`;
let names: readonly ErrorCode[] | null = null;

export function error_code_names(): readonly ErrorCode[] {
    names ??= Object.freeze(names_text.split("\\n") as ErrorCode[]);
    return names;
}

export function error_code_at(status: number): ErrorCode | undefined {
    return error_code_names()[status - 1];
}

export function error_code_named(value: unknown): ErrorCode | undefined {
    return error_code_names().find((name) => name === value);
}
`;
    const declarations = `export type ErrorCode =
${union};

export declare function error_code_names(): readonly ErrorCode[];
export declare function error_code_at(status: number): ErrorCode | undefined;
export declare function error_code_named(value: unknown): ErrorCode | undefined;
`;
    return [
        { path: new URL("../src/error_codes.ts", import.meta.url), text: runtime },
        { path: new URL("../types/error_codes.d.ts", import.meta.url), text: declarations },
    ];
}

export async function generate_error_codes(checking: boolean): Promise<void> {
    const outputs = generated_outputs(await discover_codes(checking));
    await Promise.all(
        outputs.map(async (output) => {
            if (checking) {
                const file = Bun.file(output.path);
                if (!(await file.exists()) || (await file.text()) !== output.text) {
                    throw new Error(`GeneratedErrorCodesOutOfDate: ${output.path.pathname}`);
                }
            } else {
                await Bun.write(output.path, output.text);
            }
        })
    );
}

if (import.meta.main) {
    await generate_error_codes(process.argv.includes("--check"));
}
