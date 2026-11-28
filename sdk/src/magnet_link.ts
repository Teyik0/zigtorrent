const btpk_prefix = "urn:btpk:";
const btih_prefix = "urn:btih:";
const carried_keys = new Set(["tr", "dn", "x.pe", "ws"]);
const indexed_tracker = /^tr\.\d+$/u;
const info_hash_pattern = /^[0-9a-f]{40}$/u;

export type MagnetParameter = readonly [key: string, value: string];

function decoded(text: string): string {
    try {
        return decodeURIComponent(text.replaceAll("+", " "));
    } catch (cause) {
        throw new TypeError("InvalidEscape", { cause });
    }
}

export function magnet_parameters(uri: string): readonly MagnetParameter[] {
    if (typeof uri !== "string" || !uri.toLowerCase().startsWith("magnet:?")) {
        throw new TypeError("InvalidScheme");
    }
    const fragment = uri.indexOf("#");
    const query = uri.slice(8, fragment === -1 ? uri.length : fragment);
    const result: MagnetParameter[] = [];
    for (const field of query.split("&")) {
        if (field.length === 0) {
            continue;
        }
        const separator = field.indexOf("=");
        if (separator < 1) {
            throw new TypeError("InvalidParameter");
        }
        result.push([field.slice(0, separator), field.slice(separator + 1)]);
    }
    return result;
}

function exact_topic(parameters: readonly MagnetParameter[]): boolean {
    return parameters.some(([key]) => key === "xt");
}

function public_key_source(parameters: readonly MagnetParameter[]): string | null {
    for (const [key, value] of parameters) {
        if (key === "xs" && decoded(value).toLowerCase().startsWith(btpk_prefix)) {
            return value;
        }
    }
    return null;
}

export function is_mutable_magnet(uri: string): boolean {
    const parameters = magnet_parameters(uri);
    return !exact_topic(parameters) && public_key_source(parameters) !== null;
}

export function mutable_source_link(uri: string): string {
    const parameters = magnet_parameters(uri);
    const source = public_key_source(parameters);
    if (source === null) {
        throw new TypeError("MissingPublicKey");
    }
    const salts = parameters.filter(([key]) => key === "s").map(([, value]) => value);
    return `magnet:?xs=${source}${salts.map((salt) => `&s=${salt}`).join("")}`;
}

export function btih_magnet(uri: string, info_hash: string): string {
    if (typeof info_hash !== "string" || !info_hash_pattern.test(info_hash)) {
        throw new TypeError("InvalidInfoHash");
    }
    const carried = magnet_parameters(uri).filter(
        ([key]) => carried_keys.has(key) || indexed_tracker.test(key)
    );
    const tail = carried.map(([key, value]) => `&${key}=${value}`).join("");
    return `magnet:?xt=${btih_prefix}${info_hash}${tail}`;
}
