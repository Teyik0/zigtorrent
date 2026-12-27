import { validate_bytes } from "./codec";
import type {
    CheckQueuePosition,
    ChokingOptions,
    IpFilterRule,
    IpFilterSnapshot,
    PeerClassInfo,
    PeerClassName,
    PeerClassOptions,
    PortFilterRule,
    SwarmOptions,
    TrackerOptions,
} from "./types";

const encoder = new TextEncoder();
const header_bytes = 40;
const ip_rule_bytes = 40;
const port_rule_bytes = 8;
const ip_rules_max = 25_000;
const port_rules_max = 256;
const check_entries_max = 16;
const extension_block_bytes = 64;
export const resume_header_bytes = 24;
export const resume_bytes_max = 512 * 1024;
export const control_request_bytes_max = header_bytes + ip_rules_max * ip_rule_bytes;
export const file_priorities_max = 65_536;
export const extension_overhead_bytes =
    header_bytes + extension_block_bytes + 128 + resume_bytes_max + file_priorities_max;
const path_bytes_max = 4096;
const peer_classes: readonly PeerClassName[] = ["global", "tcp", "utp", "local"];
const algorithms = ["fixed_slots", "rate_based"] as const;
const seed_algorithms = ["round_robin", "fastest_upload", "anti_leech"] as const;
const ipv4_component = /^(?:0|[1-9][0-9]{0,2})$/u;
const hex_group = /^[0-9a-fA-F]{1,4}$/u;

function is_object(value: unknown): boolean {
    return value !== null && typeof value === "object";
}

function header(operation: number, session: number, handle = 0, size = header_bytes) {
    if (!Number.isInteger(session) || session < 1 || session > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    const bytes = new Uint8Array(size);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(36, session, true);
    return { bytes, view };
}

function integer(value: unknown, minimum: number, maximum: number, error: string): number {
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < minimum ||
        value > maximum
    ) {
        throw new RangeError(error);
    }
    return value;
}

function boolean(value: unknown, fallback: boolean, error: string): boolean {
    if (value === undefined) {
        return fallback;
    }
    if (typeof value !== "boolean") {
        throw new TypeError(error);
    }
    return value;
}

function parse_ipv4(text: string): Uint8Array | null {
    const parts = text.split(".");
    if (
        parts.length !== 4 ||
        parts.some((part) => !ipv4_component.test(part) || Number(part) > 255)
    ) {
        return null;
    }
    return Uint8Array.from(parts, Number);
}

function parse_ipv6(text: string): Uint8Array | null {
    let source = text;
    let embedded: Uint8Array | null = null;
    const last_colon = source.lastIndexOf(":");
    if (source.slice(last_colon + 1).includes(".")) {
        embedded = parse_ipv4(source.slice(last_colon + 1));
        if (!embedded) {
            return null;
        }
        source = `${source.slice(0, last_colon + 1)}0:0`;
    }
    const halves = source.split("::");
    if (halves.length > 2) {
        return null;
    }
    const split = (part: string) => (part === "" ? [] : part.split(":"));
    const head = split(halves[0] ?? "");
    const tail = halves.length === 2 ? split(halves[1] ?? "") : [];
    const missing = 8 - head.length - tail.length;
    if (halves.length === 1 ? missing !== 0 : missing < 1) {
        return null;
    }
    const fill = new Array<string>(halves.length === 2 ? missing : 0).fill("0");
    const groups = [...head, ...fill, ...tail];
    if (!groups.every((group) => hex_group.test(group))) {
        return null;
    }
    const bytes = new Uint8Array(16);
    const view = new DataView(bytes.buffer);
    for (const [index, group] of groups.entries()) {
        view.setUint16(index * 2, Number.parseInt(group, 16), false);
    }
    if (embedded) {
        bytes.set(embedded, 12);
    }
    return bytes;
}

export function parse_ip(text: unknown): { family: 4 | 6; bytes: Uint8Array } {
    if (typeof text !== "string" || text.length === 0 || text.length > 64) {
        throw new TypeError("InvalidIpFilterRange");
    }
    const ipv4 = parse_ipv4(text);
    if (ipv4) {
        return { bytes: ipv4, family: 4 };
    }
    const bytes = text.includes(":") ? parse_ipv6(text) : null;
    if (!bytes) {
        throw new TypeError("InvalidIpFilterRange");
    }
    return { bytes, family: 6 };
}

export function encode_ip_filter(session: number, rules: readonly IpFilterRule[]): Uint8Array {
    if (!Array.isArray(rules) || rules.length > ip_rules_max) {
        throw new RangeError("TooManyIpFilterRanges");
    }
    const { bytes, view } = header(61, session, 0, header_bytes + rules.length * ip_rule_bytes);
    view.setUint32(16, rules.length, true);
    rules.forEach((rule: IpFilterRule, index) => {
        if (!is_object(rule)) {
            throw new TypeError("InvalidIpFilterRange");
        }
        const first = parse_ip(rule.first);
        const last = parse_ip(rule.last);
        if (first.family !== last.family) {
            throw new TypeError("InvalidIpFilterRange");
        }
        const offset = header_bytes + index * ip_rule_bytes;
        view.setUint32(offset, first.family, true);
        view.setUint32(offset + 4, integer(rule.flags, 0, 1, "InvalidIpFilterFlags"), true);
        bytes.set(first.bytes, offset + 8);
        bytes.set(last.bytes, offset + 24);
    });
    return bytes;
}

export function encode_port_filter(session: number, rules: readonly PortFilterRule[]): Uint8Array {
    if (!Array.isArray(rules) || rules.length > port_rules_max) {
        throw new RangeError("TooManyPortFilterRules");
    }
    const { bytes, view } = header(61, session, 0, header_bytes + rules.length * port_rule_bytes);
    view.setUint32(12, 1, true);
    view.setUint32(16, rules.length, true);
    rules.forEach((rule: PortFilterRule, index) => {
        if (!is_object(rule)) {
            throw new TypeError("InvalidPortFilterRange");
        }
        const offset = header_bytes + index * port_rule_bytes;
        const first = integer(rule.first, 0, 65_535, "InvalidPortFilterRange");
        const last = integer(rule.last, first, 65_535, "InvalidPortFilterRange");
        view.setUint16(offset, first, true);
        view.setUint16(offset + 2, last, true);
        view.setUint32(offset + 4, integer(rule.flags, 0, 1, "InvalidPortFilterFlags"), true);
    });
    return bytes;
}

export function encode_ip_filter_snapshot(session: number): Uint8Array {
    return header(62, session).bytes;
}

function check_magic(bytes: Uint8Array, magic: string, length: number, error: string): DataView {
    validate_bytes(bytes, length);
    if (bytes.length !== length || new TextDecoder().decode(bytes.subarray(0, 4)) !== magic) {
        throw new Error(error);
    }
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

export function decode_ip_filter(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: IpFilterSnapshot;
}> {
    const view = check_magic(bytes, "ZTIF", 48, "InvalidIpFilterSnapshot");
    return Object.freeze({
        session_id: view.getUint32(4, true),
        snapshot: Object.freeze({
            denied_checks: view.getBigUint64(24, true),
            denied_ports: view.getBigUint64(32, true),
            pending_tcp_shutdowns: view.getUint32(44, true),
            port_rules_count: view.getUint32(20, true),
            ranges_count: view.getUint32(16, true),
            revision: view.getBigUint64(8, true),
            tcp_connections: view.getUint32(40, true),
        }),
    });
}

function class_index(name: unknown): number {
    const index = peer_classes.indexOf(name as PeerClassName);
    if (index < 0) {
        throw new TypeError("InvalidPeerClass");
    }
    return index;
}

export function encode_peer_class(
    session: number,
    name: PeerClassName,
    options?: PeerClassOptions
): Uint8Array {
    const { bytes, view } = header(options === undefined ? 64 : 63, session);
    view.setUint32(12, class_index(name), true);
    if (options === undefined) {
        return bytes;
    }
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidPeerClass");
    }
    const limit = (value: unknown) =>
        value === undefined ? -1 : integer(value, -1, 0x7f_ff_ff_ff, "InvalidPeerClass");
    view.setInt32(16, limit(options.upload_limit_bytes_s), true);
    view.setInt32(20, limit(options.download_limit_bytes_s), true);
    view.setUint32(
        24,
        boolean(options.ignore_unchoke_slots, name === "local", "InvalidPeerClass") ? 1 : 0,
        true
    );
    view.setUint32(
        28,
        integer(options.connection_limit_factor ?? 100, 1, 65_535, "InvalidPeerClass"),
        true
    );
    const upload = integer(options.upload_priority ?? 1, 1, 255, "InvalidPeerClass");
    const download = integer(options.download_priority ?? 1, 1, 255, "InvalidPeerClass");
    view.setUint32(32, upload + download * 256, true);
    return bytes;
}

export function decode_peer_class(bytes: Uint8Array): Readonly<{
    session_id: number;
    name: PeerClassName;
    info: PeerClassInfo;
}> {
    const view = check_magic(bytes, "ZTPC", 32, "InvalidPeerClassSnapshot");
    const name = peer_classes[view.getUint32(8, true)];
    const flags = view.getUint32(20, true);
    const priorities = view.getUint32(28, true);
    if (!name || flags > 1 || priorities > 0xff_ff) {
        throw new Error("InvalidPeerClassSnapshot");
    }
    return Object.freeze({
        info: Object.freeze({
            connection_limit_factor: view.getUint32(24, true),
            download_limit_bytes_s: view.getInt32(16, true),
            download_priority: Math.floor(priorities / 256),
            ignore_unchoke_slots: flags === 1,
            upload_limit_bytes_s: view.getInt32(12, true),
            upload_priority: priorities % 256,
        }),
        name,
        session_id: view.getUint32(4, true),
    });
}

export type CheckOperation = "force" | "position" | "cancel" | "pause" | "resume" | "limit";

export function encode_check(
    session: number,
    operation: CheckOperation,
    handle: number,
    value = 0
): Uint8Array {
    const codes = {
        cancel: 67,
        force: 65,
        limit: 69,
        pause: 68,
        position: 66,
        resume: 68,
    } as const;
    const { bytes, view } = header(codes[operation], session, operation === "limit" ? 0 : handle);
    if (operation === "force") {
        view.setUint32(12, integer(value, 0, 255, "InvalidCheckPriority"), true);
    } else if (operation === "pause") {
        view.setUint32(12, 1, true);
    } else if (operation === "limit") {
        view.setUint32(12, integer(value, 1, check_entries_max, "InvalidCheckQueueLimit"), true);
    }
    return bytes;
}

export function decode_check(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    present: boolean;
    cancelled: boolean;
    position: CheckQueuePosition | null;
}> {
    const view = check_magic(bytes, "ZTCQ", 32, "InvalidCheckQueueSnapshot");
    const present = view.getUint32(12, true);
    const state = view.getUint32(16, true);
    const paused = view.getUint32(28, true);
    if (present > 2 || state > 1 || paused > 1 || view.getUint32(24, true) > 255) {
        throw new Error("InvalidCheckQueueSnapshot");
    }
    return Object.freeze({
        cancelled: present === 2,
        handle: view.getUint32(8, true),
        position:
            present === 1
                ? Object.freeze({
                      paused: paused === 1,
                      position: view.getUint32(20, true),
                      priority: view.getUint32(24, true),
                      state: state === 0 ? ("queued" as const) : ("checking" as const),
                  })
                : null,
        present: present === 1,
        session_id: view.getUint32(4, true),
    });
}

export function encode_save_resume(session: number, handle: number): Uint8Array {
    return header(70, session, handle).bytes;
}

export function encode_resume_directory(session: number, path: string | null): Uint8Array {
    const text = path === null ? new Uint8Array() : encoder.encode(path);
    if (
        (path !== null && typeof path !== "string") ||
        text.length > path_bytes_max ||
        text.includes(0)
    ) {
        throw new TypeError("InvalidOutputPath");
    }
    const { bytes, view } = header(71, session, 0, header_bytes + text.length);
    view.setUint32(12, text.length, true);
    bytes.set(text, header_bytes);
    return bytes;
}

export function decode_resume(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    data: Uint8Array<ArrayBuffer>;
}> {
    validate_bytes(bytes, resume_header_bytes + resume_bytes_max);
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (
        bytes.length < resume_header_bytes ||
        new TextDecoder().decode(bytes.subarray(0, 4)) !== "ZTRD"
    ) {
        throw new Error("InvalidResumeSnapshot");
    }
    const length = view.getUint32(12, true);
    if (bytes.length !== resume_header_bytes + length || view.getBigUint64(16, true) !== 0n) {
        throw new Error("InvalidResumeSnapshot");
    }
    return Object.freeze({
        data: new Uint8Array(bytes.subarray(resume_header_bytes)),
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
    });
}

export type StartExtensions = Readonly<{
    tracker?: TrackerOptions;
    swarm?: SwarmOptions;
    seed_mode?: boolean;
    choking?: ChokingOptions;
    resume_data?: Uint8Array;
    file_priorities?: readonly number[];
    sequential_download?: boolean;
}>;

function priority_bytes(values: readonly number[] | undefined): Uint8Array {
    if (values === undefined) {
        return new Uint8Array();
    }
    if (!Array.isArray(values) || values.length < 1 || values.length > file_priorities_max) {
        throw new RangeError("FilePriorityCountMismatch");
    }
    const bytes = new Uint8Array(values.length);
    for (let index = 0; index < values.length; index += 1) {
        const value = values[index];
        if (typeof value !== "number" || !Number.isInteger(value) || value < 0 || value > 7) {
            throw new RangeError("InvalidFilePriority");
        }
        bytes[index] = value;
    }
    return bytes;
}

function write_choker(view: DataView, options: ChokingOptions): void {
    if (!is_object(options)) {
        throw new TypeError("InvalidChokerConfig");
    }
    const algorithm = algorithms.indexOf(options.algorithm ?? "fixed_slots");
    const seed_algorithm = seed_algorithms.indexOf(options.seed_algorithm ?? "round_robin");
    if (algorithm < 0 || seed_algorithm < 0) {
        throw new TypeError("InvalidChokerConfig");
    }
    const slots = options.unchoke_slots_limit === undefined ? 8 : options.unchoke_slots_limit;
    view.setUint8(header_bytes + 24, algorithm);
    view.setUint8(header_bytes + 25, seed_algorithm);
    view.setUint16(
        header_bytes + 26,
        slots === null ? 0xff_ff : integer(slots, 0, 128, "InvalidChokerConfig"),
        true
    );
    view.setUint16(
        header_bytes + 28,
        integer(options.optimistic_slots ?? 0, 0, 128, "InvalidChokerConfig"),
        true
    );
    const interval = (value: unknown, fallback: number) =>
        integer(value ?? fallback, 1, 0xff_ff_ff_ff, "InvalidChokerConfig");
    view.setUint32(header_bytes + 32, interval(options.unchoke_interval_ms, 15_000), true);
    view.setUint32(header_bytes + 36, interval(options.optimistic_interval_ms, 30_000), true);
    view.setUint32(header_bytes + 40, interval(options.seeding_piece_quota, 20), true);
}

function write_tracker(view: DataView, tracker: TrackerOptions): Uint8Array {
    if (!is_object(tracker)) {
        throw new TypeError("InvalidTrackerOptions");
    }
    const flags =
        (boolean(tracker.announce_to_all_tiers, false, "InvalidTrackerOptions") ? 1 : 0) +
        (boolean(tracker.announce_to_all_trackers, false, "InvalidTrackerOptions") ? 2 : 0) +
        (boolean(tracker.dns_policy, false, "InvalidTrackerOptions") ? 4 : 0);
    view.setUint32(header_bytes, flags, true);
    view.setUint32(
        header_bytes + 4,
        integer(tracker.scrape_interval_ms ?? 0, 0, 0xff_ff_ff_ff, "InvalidTimeout"),
        true
    );
    if (tracker.dns_policy_server === undefined) {
        return new Uint8Array();
    }
    if (typeof tracker.dns_policy_server !== "string" || tracker.dns_policy_server.length > 128) {
        throw new TypeError("InvalidTrackerOptions");
    }
    return encoder.encode(tracker.dns_policy_server);
}

function write_swarm(view: DataView, swarm: SwarmOptions): void {
    if (!is_object(swarm)) {
        throw new TypeError("InvalidSwarmOptions");
    }
    const share = swarm.share_mode === undefined ? false : swarm.share_mode;
    const flags =
        (boolean(swarm.send_redundant_have, true, "InvalidSwarmOptions") ? 1 : 0) +
        (share === false ? 0 : 2) +
        (swarm.choking === undefined ? 0 : 4) +
        (swarm.peers_max === undefined ? 0 : 8) +
        (boolean(swarm.enable_holepunch, true, "InvalidSwarmOptions") ? 0 : 16);
    view.setUint32(header_bytes + 8, flags, true);
    if (swarm.peers_max !== undefined) {
        view.setUint32(
            header_bytes + 48,
            integer(swarm.peers_max, 1, 255, "InvalidPeerLimit"),
            true
        );
    }
    view.setUint32(
        header_bytes + 12,
        integer(swarm.request_queue_time_ms ?? 3000, 1, 0xff_ff_ff_ff, "InvalidSwarmOptions"),
        true
    );
    view.setUint32(
        header_bytes + 16,
        integer(swarm.max_out_request_queue ?? 2000, 2, 2048, "InvalidSwarmOptions"),
        true
    );
    if (share !== false) {
        const target = share === true ? 3 : share.ratio_target;
        view.setUint32(
            header_bytes + 20,
            integer(target ?? 3, 0, 0xff_ff_ff_ff, "InvalidSwarmOptions"),
            true
        );
    }
    if (swarm.choking !== undefined) {
        write_choker(view, swarm.choking);
    }
}

function start_flags(options: StartExtensions): number {
    return boolean(options.sequential_download, false, "InvalidEngineRequest") ? 1 : 0;
}

function extension_mask(options: StartExtensions, seed: boolean, priorities: number): number {
    return (
        (options.tracker === undefined ? 0 : 1) +
        (options.swarm === undefined ? 0 : 2) +
        (seed ? 4 : 0) +
        (options.resume_data === undefined ? 0 : 8) +
        (priorities === 0 ? 0 : 16) +
        (start_flags(options) === 0 ? 0 : 32)
    );
}

export function encode_start_extensions(
    inner: Uint8Array,
    session: number,
    options: StartExtensions
): Uint8Array {
    const seed = options.seed_mode !== undefined || options.choking !== undefined;
    const resume = options.resume_data;
    const priorities = priority_bytes(options.file_priorities);
    const mask = extension_mask(options, seed, priorities.length);
    if (mask === 0) {
        return inner;
    }
    if (
        resume !== undefined &&
        (!(resume instanceof Uint8Array) || resume.length === 0 || resume.length > resume_bytes_max)
    ) {
        throw new TypeError("InvalidResumeData");
    }
    const block = header(72, session, 0, header_bytes + extension_block_bytes).view;
    const dns =
        options.tracker === undefined ? new Uint8Array() : write_tracker(block, options.tracker);
    if (options.swarm !== undefined) {
        write_swarm(block, options.swarm);
    }
    if (seed) {
        if (options.choking !== undefined) {
            write_choker(block, options.choking);
        }
        const flags =
            (boolean(options.seed_mode, false, "InvalidSeedOptions") ? 1 : 0) +
            (options.choking === undefined ? 0 : 2);
        block.setUint32(header_bytes + 44, flags, true);
    }
    block.setUint32(header_bytes + 56, start_flags(options), true);
    const resume_bytes = resume ?? new Uint8Array();
    const fixed = header_bytes + extension_block_bytes;
    const tail = dns.length + resume_bytes.length + priorities.length;
    const bytes = new Uint8Array(fixed + tail + inner.length);
    bytes.set(new Uint8Array(block.buffer), 0);
    const view = new DataView(bytes.buffer);
    view.setUint32(8, mask, true);
    view.setUint32(12, inner.length, true);
    view.setUint32(16, resume_bytes.length, true);
    view.setUint32(20, dns.length, true);
    view.setUint32(header_bytes + 52, priorities.length, true);
    bytes.set(dns, fixed);
    bytes.set(resume_bytes, fixed + dns.length);
    bytes.set(priorities, fixed + dns.length + resume_bytes.length);
    bytes.set(inner, fixed + tail);
    return bytes;
}
