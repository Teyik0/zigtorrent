import { ipv6_text as format_ipv6, validate_bytes } from "./codec";
import type { SdkError } from "./result";
import { native_error } from "./result";
import type {
    PortMappingEntry,
    PortMappingOptions,
    PortMappingPhase,
    PortMappingProviderStatus,
    PortMappingSnapshot,
} from "./types";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["stopped", "mapping", "mapped", "failed"] as const;
const providers = ["natpmp", "pcp", "upnp", "pcp6"] as const;
const strategies = ["fallback", "parallel"] as const;
const providers_offset = 56;
const provider_bytes = 96;
const extension_offset = providers_offset + providers.length * provider_bytes;
const endpoints_offset = extension_offset + 32;
const endpoint_record_bytes = 24;
const endpoints_count = 4;
const header_bytes = endpoints_offset + endpoints_count * endpoint_record_bytes;
const start_header_bytes = 64;
const name_bytes_max = 128;
const output_bytes_max = header_bytes + (1 + 2 * providers.length) * name_bytes_max;
const url_bytes_max = 1024;
const endpoint_bytes_max = 128;
const gateway_absent = 65_536;
const probe_timeout_ms_default = 12_000;
const retry_interval_ms_default = 60_000;
const ipv4_component = /^(?:0|[1-9][0-9]{0,2})$/u;
const port_component = /^(?:0|[1-9][0-9]{0,4})$/u;
const ipv6_endpoint = /^\[(?<host>[0-9A-Fa-f:.]{2,45})\]:(?<port>0|[1-9][0-9]{0,4})$/u;
const ipv6_unroutable = /^(?:fe[89ab]|ff)/iu;

function invalid_options(): never {
    throw new TypeError("InvalidPortMappingOptions");
}

function invalid_snapshot(): never {
    throw new Error("InvalidPortMappingSnapshot");
}

function integer(value: unknown, maximum: number, minimum = 0): number {
    if (typeof value !== "number" || !Number.isInteger(value) || value < minimum) {
        invalid_options();
    }
    if (value > maximum) {
        invalid_options();
    }
    return value;
}

function flag(value: unknown, fallback: boolean): boolean {
    if (value === undefined) {
        return fallback;
    }
    if (typeof value !== "boolean") {
        invalid_options();
    }
    return value;
}

function endpoint(value: unknown, gateway: boolean): Uint8Array {
    if (value === undefined) {
        return new Uint8Array();
    }
    if (typeof value !== "string" || value.length > endpoint_bytes_max) {
        invalid_options();
    }
    const parts = value.split(":");
    const host = parts[0]?.split(".") ?? [];
    const port = parts[1] ?? "";
    if (
        parts.length !== 2 ||
        host.length !== 4 ||
        host.some((part) => !ipv4_component.test(part) || Number(part) > 255) ||
        !port_component.test(port) ||
        Number(port) > 65_535 ||
        (gateway && (Number(port) === 0 || Number(host[0]) === 0)) ||
        (Number(host[0]) === 0 && host.some((part) => part !== "0")) ||
        Number(host[0]) >= 224
    ) {
        invalid_options();
    }
    return encoder.encode(value);
}

function endpoint6(value: unknown, gateway: boolean, enabled: boolean): Uint8Array {
    if (value === undefined) {
        return new Uint8Array();
    }
    if (!enabled || typeof value !== "string" || value.length > endpoint_bytes_max) {
        invalid_options();
    }
    const groups = ipv6_endpoint.exec(value)?.groups;
    const host = groups?.host ?? "";
    const port = Number(groups?.port ?? Number.NaN);
    const routable = host.includes(":") && !ipv6_unroutable.test(host);
    if (!(routable && port <= 65_535) || (gateway && port === 0)) {
        invalid_options();
    }
    return encoder.encode(value);
}

function description_url(value: unknown, enabled: boolean): Uint8Array {
    if (value === undefined || value === "") {
        return new Uint8Array();
    }
    if (!enabled || typeof value !== "string" || !value.startsWith("http://")) {
        invalid_options();
    }
    for (let index = 0; index < value.length; index += 1) {
        const code = value.charCodeAt(index);
        if (code <= 32 || code >= 127) {
            invalid_options();
        }
    }
    const bytes = encoder.encode(value);
    if (bytes.length > url_bytes_max) {
        invalid_options();
    }
    return bytes;
}

function strategy_code(value: unknown): number {
    if (value === undefined) {
        return 0;
    }
    const index = strategies.indexOf(value as (typeof strategies)[number]);
    if (index < 0) {
        invalid_options();
    }
    return index;
}

type StartFields = {
    flags: number;
    gateway: Uint8Array;
    gateway6: Uint8Array;
    lifetime: number;
    local: Uint8Array;
    local6: Uint8Array;
    probe_timeout: number;
    retry_interval: number;
    strategy: number;
    tcp: number;
    udp: number;
    url: Uint8Array;
};

const empty_fields: StartFields = {
    flags: 0,
    gateway: new Uint8Array(),
    gateway6: new Uint8Array(),
    lifetime: 0,
    local: new Uint8Array(),
    local6: new Uint8Array(),
    probe_timeout: 0,
    retry_interval: 0,
    strategy: 0,
    tcp: 0,
    udp: 0,
    url: new Uint8Array(),
};

function start_fields(options: unknown): StartFields {
    if (options === null || typeof options !== "object" || Array.isArray(options)) {
        invalid_options();
    }
    const value = options as PortMappingOptions;
    const natpmp = flag(value.enable_natpmp, true);
    const pcp = flag(value.enable_pcp, true);
    const upnp = flag(value.enable_upnp, true);
    const ipv6 = flag(value.enable_ipv6, true);
    const fields: StartFields = {
        flags: (natpmp ? 1 : 0) + (pcp ? 2 : 0) + (upnp ? 4 : 0) + (ipv6 ? 8 : 0),
        gateway: endpoint(value.gateway, true),
        gateway6: endpoint6(value.gateway6, true, ipv6),
        lifetime: integer(value.lifetime_seconds ?? 3600, 0xff_ff_ff_ff, 1),
        local: endpoint(value.local_address, false),
        local6: endpoint6(value.local_address6, false, ipv6),
        probe_timeout: integer(
            value.probe_timeout_ms ?? probe_timeout_ms_default,
            0xff_ff_ff_ff,
            1
        ),
        retry_interval: integer(
            value.retry_interval_ms ?? retry_interval_ms_default,
            0xff_ff_ff_ff,
            1
        ),
        strategy: strategy_code(value.strategy),
        tcp: integer(value.tcp_port ?? 0, 65_535),
        udp: integer(value.udp_port ?? 0, 65_535),
        url: description_url(value.upnp_description_url, upnp),
    };
    if (!(natpmp || pcp || upnp) || (fields.tcp === 0 && fields.udp === 0)) {
        invalid_options();
    }
    return fields;
}

export function encode_port_mapping_command(
    operation: 58 | 59 | 60,
    session_id: number,
    options?: PortMappingOptions
): Uint8Array {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    if (operation !== 58 && operation !== 59 && operation !== 60) {
        throw new Error("InvalidEngineOperation");
    }
    if (operation !== 58 && options !== undefined) {
        invalid_options();
    }
    if (operation !== 58) {
        return control_bytes(operation, session_id);
    }
    const fields = start_fields(options);
    const parts = [fields.gateway, fields.local, fields.gateway6, fields.local6, fields.url];
    const bytes = new Uint8Array(
        parts.reduce((total, part) => total + part.length, start_header_bytes)
    );
    write_header(bytes, operation, session_id, fields);
    let cursor = start_header_bytes;
    for (const part of parts) {
        bytes.set(part, cursor);
        cursor += part.length;
    }
    return bytes;
}

function control_bytes(operation: 59 | 60, session_id: number): Uint8Array {
    const bytes = new Uint8Array(40);
    write_header(bytes, operation, session_id, empty_fields);
    return bytes;
}

function write_header(
    bytes: Uint8Array,
    operation: number,
    session_id: number,
    fields: StartFields
): void {
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    const base: [number, number][] = [
        [4, operation],
        [8, fields.flags],
        [12, fields.gateway.length],
        [16, fields.local.length],
        [20, fields.tcp],
        [24, fields.udp],
        [28, fields.lifetime],
        [32, fields.url.length],
        [36, session_id],
    ];
    const extension: [number, number][] =
        bytes.length >= start_header_bytes
            ? [
                  [40, fields.strategy],
                  [44, fields.gateway6.length],
                  [48, fields.local6.length],
                  [52, fields.probe_timeout],
                  [56, fields.retry_interval],
              ]
            : [];
    for (const [offset, value] of [...base, ...extension]) {
        view.setUint32(offset, value, true);
    }
}

type Cursor = { next: number };

function read_failure(
    bytes: Uint8Array,
    view: DataView,
    offset: number,
    cursor: Cursor
): SdkError | null {
    const code = view.getUint32(offset, true);
    const length = view.getUint32(offset + 4, true);
    if (
        length > name_bytes_max ||
        cursor.next + length > bytes.length ||
        (code === 0) !== (length === 0)
    ) {
        invalid_snapshot();
    }
    if (code === 0) {
        return null;
    }
    const text = decoder.decode(bytes.subarray(cursor.next, cursor.next + length));
    if (text.includes("\0")) {
        invalid_snapshot();
    }
    cursor.next += length;
    return native_error(code, text);
}

function read_address(bytes: Uint8Array, view: DataView, offset: number): string | null {
    const present = view.getUint32(offset, true);
    const address = bytes.subarray(offset + 4, offset + 8);
    if (present > 1 || (present === 0 && address.some((value) => value !== 0))) {
        invalid_snapshot();
    }
    return present === 0 ? null : Array.from(address).join(".");
}

function read_mapping(view: DataView, offset: number, index: number): PortMappingEntry | null {
    const present = view.getUint32(offset, true);
    const internal_port = view.getUint32(offset + 4, true);
    const external_port = view.getUint32(offset + 8, true);
    const reserved = view.getUint32(offset + 12, true);
    const expiry = view.getBigInt64(offset + 16, true);
    if (present > 1 || reserved !== 0 || expiry < 0n) {
        invalid_snapshot();
    }
    if (present === 0) {
        if (internal_port !== 0 || external_port !== 0 || expiry !== 0n) {
            invalid_snapshot();
        }
        return null;
    }
    if (
        internal_port === 0 ||
        external_port === 0 ||
        internal_port > 65_535 ||
        external_port > 65_535
    ) {
        invalid_snapshot();
    }
    return Object.freeze({
        expires_at_boot_ms: expiry,
        external_port,
        internal_port,
        protocol: index === 0 ? "udp" : "tcp",
    });
}

function validate_provider(status: PortMappingProviderStatus): void {
    const visible = status.mappings.length !== 0 || status.external_address !== null;
    if (
        (!status.enabled &&
            (status.phase !== "stopped" ||
                visible ||
                status.error !== null ||
                status.cleanup_error !== null)) ||
        ((status.phase === "stopped" || status.phase === "failed") && visible) ||
        (status.phase === "mapped" && status.mappings.length === 0) ||
        (status.phase === "failed" && status.error === null)
    ) {
        invalid_snapshot();
    }
}

function read_provider(
    bytes: Uint8Array,
    view: DataView,
    index: number,
    cursor: Cursor
): PortMappingProviderStatus {
    const base = providers_offset + index * provider_bytes;
    const enabled = view.getUint32(base, true);
    const phase = phases[view.getUint32(base + 4, true)];
    const gateway = view.getUint32(base + 16, true);
    if (
        enabled > 1 ||
        !phase ||
        gateway > gateway_absent ||
        view.getUint32(base + 36, true) !== 0 ||
        bytes.subarray(base + 88, base + provider_bytes).some((value) => value !== 0)
    ) {
        invalid_snapshot();
    }
    const external_address = read_address(bytes, view, base + 8);
    const error = read_failure(bytes, view, base + 20, cursor);
    const cleanup_error = read_failure(bytes, view, base + 28, cursor);
    const mappings = [read_mapping(view, base + 40, 0), read_mapping(view, base + 64, 1)].filter(
        (value): value is PortMappingEntry => value !== null
    );
    const status: PortMappingProviderStatus = Object.freeze({
        cleanup_error,
        enabled: enabled === 1,
        error,
        external_address,
        gateway_result: gateway === gateway_absent ? null : gateway,
        mappings: Object.freeze(mappings),
        phase,
        provider: providers[index] ?? invalid_snapshot(),
    });
    validate_provider(status);
    return status;
}

function ipv6_text(bytes: Uint8Array): string {
    const groups: number[] = [];
    for (let index = 0; index < 16; index += 2) {
        groups.push((bytes[index] ?? 0) * 256 + (bytes[index + 1] ?? 0));
    }
    return format_ipv6(groups);
}

function read_endpoint(bytes: Uint8Array, view: DataView, offset: number): string | null {
    const family = view.getUint32(offset, true);
    const port = view.getUint32(offset + 4, true);
    const address = bytes.subarray(offset + 8, offset + endpoint_record_bytes);
    if (port > 65_535) {
        invalid_snapshot();
    }
    if (family === 0) {
        if (port !== 0 || address.some((value) => value !== 0)) {
            invalid_snapshot();
        }
        return null;
    }
    if (family === 4) {
        if (address.subarray(4).some((value) => value !== 0)) {
            invalid_snapshot();
        }
        return `${Array.from(address.subarray(0, 4)).join(".")}:${port}`;
    }
    if (family !== 6) {
        invalid_snapshot();
    }
    return `[${ipv6_text(address)}]:${port}`;
}

type Extension = Pick<
    PortMappingSnapshot,
    | "active"
    | "external_address6"
    | "gateway"
    | "gateway6"
    | "local_address"
    | "strategy"
    | "upnp_gateway"
>;

function read_extension(bytes: Uint8Array, view: DataView): Extension {
    const strategy = strategies[view.getUint32(extension_offset, true)];
    const active_code = view.getUint32(extension_offset + 4, true);
    const present6 = view.getUint32(extension_offset + 8, true);
    const address6 = bytes.subarray(extension_offset + 16, extension_offset + 32);
    if (
        !strategy ||
        active_code > 3 ||
        present6 > 1 ||
        view.getUint32(extension_offset + 12, true) !== 0 ||
        (present6 === 0 && address6.some((value) => value !== 0))
    ) {
        invalid_snapshot();
    }
    const endpoint_at = (index: number) =>
        read_endpoint(bytes, view, endpoints_offset + index * endpoint_record_bytes);
    return {
        active: active_code === 0 ? null : (providers[active_code - 1] as Extension["active"]),
        external_address6: present6 === 1 ? ipv6_text(address6) : null,
        gateway: endpoint_at(0),
        gateway6: endpoint_at(2),
        local_address: endpoint_at(1),
        strategy,
        upnp_gateway: endpoint_at(3),
    };
}

export function decode_port_mapping_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: PortMappingSnapshot;
}> {
    validate_bytes(bytes, output_bytes_max);
    if (bytes.length < header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTPM") {
        invalid_snapshot();
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    const phase: PortMappingPhase | undefined = phases[view.getUint32(8, true)];
    if (session_id === 0 || !phase || view.getUint32(20, true) !== 0) {
        invalid_snapshot();
    }
    const external_address = read_address(bytes, view, 12);
    const cursor: Cursor = { next: header_bytes };
    const vote_error = read_failure(bytes, view, 48, cursor);
    const lanes = providers.map((_, index) => read_provider(bytes, view, index, cursor));
    const statuses = lanes.slice(0, 3);
    const ipv6 = lanes[3] ?? invalid_snapshot();
    const extension = read_extension(bytes, view);
    const mapped = statuses.some((status) => status.phase === "mapped");
    const active_enabled =
        extension.active === null ||
        statuses.some((status) => status.provider === extension.active && status.enabled);
    if (
        cursor.next !== bytes.length ||
        ((phase === "stopped" || phase === "failed") && external_address !== null) ||
        (phase === "mapped" && !mapped) ||
        ipv6.external_address !== null ||
        (extension.external_address6 !== null) !== (ipv6.phase === "mapped") ||
        !active_enabled
    ) {
        invalid_snapshot();
    }
    return Object.freeze({
        session_id,
        snapshot: Object.freeze({
            ...extension,
            external_address,
            ipv6,
            phase,
            providers: Object.freeze(statuses),
            renewals: view.getBigUint64(40, true),
            vote_error,
            vote_failures: view.getBigUint64(32, true),
            votes_published: view.getBigUint64(24, true),
        }),
    });
}
