const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp_deadline = @import("../net/tcp_deadline.zig");
const url_module = @import("http_url.zig");
const framing = @import("http_framing.zig");
const response = @import("http_response.zig");
const bencode = @import("../bencode.zig");
const udp = @import("udp.zig");
const tls_client = @import("../tls/client.zig");
const chain = @import("../crypto/chain.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const http_encoding = @import("http_encoding.zig");
const scrape_module = @import("http_scrape.zig");
const schedule_module = @import("schedule.zig");
const proxy = @import("../net/proxy/root.zig");
const obfuscation = @import("obfuscation.zig");
const http_gate = @import("http_gate.zig");
const reputation = @import("reputation.zig");
const ssrf = @import("ssrf.zig");

pub const decoded_bytes_max = 16384;
pub const user_agent_bytes_max = 128;
pub const user_agent_default = "ZigTorrent";
pub const response_bytes_max_default = 1024 * 1024;

pub const Gate = http_gate.Gate;

pub fn idna_host(host: []const u8) bool {
    for (host) |byte| if (byte >= 0x80) return true;
    var labels = std.mem.splitScalar(u8, host, '.');
    while (labels.next()) |label| {
        if (std.ascii.startsWithIgnoreCase(label, "xn--")) return true;
    }
    return false;
}

pub const Limits = struct {
    user_agent: [user_agent_bytes_max]u8 = default_agent(),
    user_agent_len: u8 = user_agent_default.len,
    response_bytes_max: u32 = response_bytes_max_default,
    gate: ?*Gate = null,
    allow_idna: bool = true,
    ssrf_mitigation: bool = true,

    pub fn admit_host(self: *const Limits, host: []const u8) !void {
        if (!self.allow_idna and idna_host(host)) return error.IdnaHostnameRejected;
    }

    pub fn admit_address(self: *const Limits, address: Io.net.IpAddress, target: []const u8) !void {
        return ssrf.admit_tracker(.{
            .address = address,
            .target = target,
            .mitigation = self.ssrf_mitigation,
        });
    }

    pub fn agent(self: *const Limits) []const u8 {
        return self.user_agent[0..self.user_agent_len];
    }

    pub fn set_agent(self: *Limits, text: []const u8) !void {
        if (text.len > user_agent_bytes_max) return error.InvalidUserAgent;
        for (text) |byte| if (byte < 0x20 or byte == 0x7f) return error.InvalidUserAgent;
        @memcpy(self.user_agent[0..text.len], text);
        self.user_agent_len = @intCast(text.len);
    }

    fn decoder(self: *const Limits) framing.Decoder {
        return .{ .content_encoding_allowed = true, .body_bytes_limit = self.response_bytes_max };
    }
};

fn default_agent() [user_agent_bytes_max]u8 {
    var bytes: [user_agent_bytes_max]u8 = @splat(0);
    @memcpy(bytes[0..user_agent_default.len], user_agent_default);
    return bytes;
}
pub const peers_max = 256;

pub const Workspace = struct {
    decoder: framing.Decoder = .{},
    request: [8192]u8 = undefined,
    incoming: [4096]u8 = undefined,
    decoded: [decoded_bytes_max]u8 = undefined,
    scrape_target: [url_module.target_bytes_max]u8 = undefined,
    nodes: [2048]bencode.Node = undefined,
    peers: [peers_max]udp.Peer = undefined,
    announce_attempted: bool = false,
    retry_hint: schedule_module.RetryHint = .unspecified,
    tls: tls_client.Workspace = undefined,
};

pub const Options = struct {
    address: Io.net.IpAddress,
    url: url_module.Http,
    info_hash: [20]u8,
    peer_id: [20]u8,
    port: u16,
    left_bytes: u64,
    key: u32,
    downloaded_bytes: u64 = 0,
    uploaded_bytes: u64 = 0,
    event: udp.Event = .started,
    num_want: i32 = 64,
    addresses: url_module.AddressParameters = .{},
    timeout_ms: u32 = 3000,
    deadline: ?Io.Clock.Timestamp = null,
    tls_root_der: []const u8 = &.{},
    tls_root_cache: ?*trust_bundle.Cache = null,
    proxy: ?proxy.Config = null,
    obfuscated: bool = false,
    ssl_port: ?u16 = null,
    i2p_destination: []const u8 = &.{},
    tracker_id: []const u8 = &.{},
    place_wait_ms: ?i64 = null,
    limits: Limits = .{},
};

pub const ScrapeOptions = struct {
    address: Io.net.IpAddress,
    url: url_module.Http,
    info_hashes: []const [20]u8,
    timeout_ms: u32 = 3000,
    deadline: ?Io.Clock.Timestamp = null,
    tls_root_der: []const u8 = &.{},
    tls_root_cache: ?*trust_bundle.Cache = null,
    proxy: ?proxy.Config = null,
    limits: Limits = .{},
};

const Transport = struct {
    address: Io.net.IpAddress,
    url: url_module.Http,
    timeout: Io.Timeout,
    tls_root_der: []const u8,
    tls_root_cache: ?*trust_bundle.Cache,
    proxy: ?proxy.Config = null,
};

pub fn announce(io: Io, options: Options, workspace: *Workspace) !udp.AnnounceResponse {
    workspace.announce_attempted = false;
    workspace.retry_hint = .unspecified;
    workspace.decoder = options.limits.decoder();
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    if (options.address.getPort() == 0 or options.port == 0) return error.InvalidPort;
    if (options.address.getPort() != options.url.port) return error.InvalidTrackerAddress;
    if (options.num_want < -1) return error.InvalidNumWant;
    try options.limits.admit_host(options.url.host);
    const request = try encode_request(options, &workspace.request);
    try options.limits.admit_address(options.address, options.url.target);
    const body = try transfer_admitted(io, options, workspace, request);
    const plain = if (options.obfuscated)
        try unmask_peers(options.info_hash, body, workspace)
    else
        body;
    const parsed = try response.parse_detailed(plain, &workspace.nodes, &workspace.peers);
    workspace.retry_hint = parsed.retry;
    return parsed.response;
}

fn transfer_admitted(
    io: Io,
    options: Options,
    workspace: *Workspace,
    request: []const u8,
) ![]const u8 {
    var transport: Transport = .{
        .address = options.address,
        .url = options.url,
        .timeout = try deadline(io, options.timeout_ms, options.deadline),
        .tls_root_der = options.tls_root_der,
        .tls_root_cache = options.tls_root_cache,
        .proxy = options.proxy,
    };
    const gate = options.limits.gate orelse return transfer(io, transport, workspace, request);
    if (options.event == .stopped and gate.closing.load(.acquire))
        return transfer(io, transport, workspace, request);
    const tracker = reputation.of_http(options.url);
    const place = if (options.place_wait_ms) |wait_ms|
        try gate.enter_shared(io, tracker, wait_ms)
    else
        try gate.enter(io, tracker, transport.timeout);
    var outcome: http_gate.Outcome = .unclear;
    defer gate.leave(io, place, outcome);
    if (options.event != .stopped) transport.timeout.deadline.raw = .fromNanoseconds(
        transport.timeout.deadline.raw.nanoseconds + place.waited_ms * std.time.ns_per_ms,
    );
    const sent: http_gate.Sent = .{
        .start_ms = place.start_ms,
        .timeout_ms = options.timeout_ms,
        .proxied = if (options.proxy) |config| config.route(.tracker_http) != .direct else false,
    };
    const body = transfer(io, transport, workspace, request) catch |err| {
        outcome = sent.outcome(io, err);
        return err;
    };
    outcome = .answered;
    return body;
}

pub fn scrape(
    io: Io,
    options: ScrapeOptions,
    workspace: *Workspace,
    files: []scrape_module.File,
) !scrape_module.Response {
    workspace.announce_attempted = false;
    workspace.decoder = options.limits.decoder();
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    if (options.address.getPort() == 0) return error.InvalidPort;
    if (options.address.getPort() != options.url.port) return error.InvalidTrackerAddress;
    try options.limits.admit_host(options.url.host);
    const request = try encode_scrape_request(options, workspace);
    try options.limits.admit_address(options.address, options.url.target);
    const body = try transfer(io, .{
        .address = options.address,
        .url = options.url,
        .timeout = try deadline(io, options.timeout_ms, options.deadline),
        .tls_root_der = options.tls_root_der,
        .tls_root_cache = options.tls_root_cache,
        .proxy = options.proxy,
    }, workspace, request);
    return scrape_module.parse(body, &workspace.nodes, files);
}

fn unmask_peers(info_hash: [20]u8, body: []const u8, workspace: *Workspace) ![]const u8 {
    if (body.len > workspace.decoded.len) return error.HttpResponseTooLarge;
    const owned = workspace.decoded[0..body.len];
    if (owned.ptr != body.ptr) std.mem.copyForwards(u8, owned, body);
    const fields = obfuscation.parse_fields(owned, &workspace.nodes) catch
        return error.HttpInvalidResponse;
    const masking: obfuscation.Response = .{
        .info_hash = info_hash,
        .iv = fields.iv,
        .i = fields.i,
        .n = fields.n,
    };
    if (fields.peers) |peers| try unmask_span(masking, .ip4, owned, peers);
    if (fields.peers6) |peers| try unmask_span(masking, .ip6, owned, peers);
    return owned;
}

fn unmask_span(
    masking: obfuscation.Response,
    family: obfuscation.Family,
    owned: []u8,
    span: []const u8,
) !void {
    const offset = @intFromPtr(span.ptr) - @intFromPtr(owned.ptr);
    if (offset > owned.len or span.len > owned.len - offset) return error.HttpInvalidResponse;
    obfuscation.decode_peers(masking, family, owned[offset..][0..span.len]) catch
        return error.HttpInvalidResponse;
}

fn transfer(
    io: Io,
    transport: Transport,
    workspace: *Workspace,
    request: []const u8,
) ![]const u8 {
    if (transport.url.secure) {
        try transfer_secure(io, transport, workspace, request);
    } else {
        try transfer_plain(io, transport, workspace, request);
    }
    const raw = try workspace.decoder.finish();
    return http_encoding.decode(.{
        .encoding = workspace.decoder.content_encoding,
        .decoded_bytes_max = framing.body_bytes_max,
    }, raw, &workspace.decoded);
}

fn transfer_plain(
    io: Io,
    transport: Transport,
    workspace: *Workspace,
    request: []const u8,
) !void {
    const stream = try connect_stream(io, transport);
    defer stream.close(io);
    workspace.announce_attempted = true;
    try write_all(io, stream, transport.timeout, request);
    while (!workspace.decoder.finished()) {
        var slices = [_][]u8{&workspace.incoming};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, transport.timeout);
        const received = try result.net_read;
        if (received.data_len == 0) break;
        try workspace.decoder.feed(workspace.incoming[0..received.data_len]);
    }
}

fn transfer_secure(
    io: Io,
    transport: Transport,
    workspace: *Workspace,
    request: []const u8,
) !void {
    if (transport.proxy == null and proxy.route.unresolved(transport.address))
        return error.UnresolvedAddress;
    if (transport.tls_root_der.len == 0) return error.TlsTrustRequired;
    if (transport.tls_root_der.len > trust_bundle.bytes_max) {
        return error.CertificateInputTooLarge;
    }
    var spans: [chain.roots_max]chain.Span = undefined;
    const roots = if (transport.tls_root_cache) |cache|
        try cache.prepare(transport.tls_root_der)
    else
        try trust_bundle.parse(transport.tls_root_der, &spans);
    const secure: tls_client.Options = .{
        .address = transport.address,
        .hostname = transport.url.host,
        .roots = roots,
        .timeout = transport.timeout,
    };
    var connection = if (transport.proxy == null)
        try tls_client.Connection.connect(io, secure, &workspace.tls)
    else
        try tls_client.Connection.adopt_stream(
            io,
            try connect_stream(io, transport),
            secure,
            &workspace.tls,
        );
    defer connection.close();
    workspace.announce_attempted = true;
    try connection.write(request);
    while (!workspace.decoder.finished()) {
        const count = try connection.read(&workspace.incoming);
        if (count == 0) break;
        try workspace.decoder.feed(workspace.incoming[0..count]);
    }
    if (workspace.decoder.finished()) connection.shutdown() catch {};
}

fn connect_stream(io: Io, transport: Transport) !Io.net.Stream {
    return proxy.route.connect(io, .{
        .config = transport.proxy,
        .use = .tracker_http,
        .address = transport.address,
        .hostname = transport.url.host,
        .timeout = transport.timeout,
    });
}

fn deadline(io: Io, timeout_ms: u32, bound_deadline: ?Io.Clock.Timestamp) !Io.Timeout {
    var finish = Io.Clock.awake.now(io).nanoseconds +
        @as(i96, timeout_ms) * std.time.ns_per_ms;
    if (bound_deadline) |bound| {
        if (bound.clock != .awake) return error.InvalidDeadline;
        finish = @min(finish, bound.raw.nanoseconds);
    }
    if (finish <= Io.Clock.awake.now(io).nanoseconds) return error.Timeout;
    return .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) } };
}

fn write_all(io: Io, stream: Io.net.Stream, timeout: Io.Timeout, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

pub fn retryable(err: anyerror) bool {
    if (retryable_tls(err) or retryable_certificate(err)) return true;
    return switch (err) {
        error.TrackerBlocked,
        error.HttpInvalidResponse,
        error.HttpStatusRejected,
        error.HttpHeaderTooLarge,
        error.HttpBodyTooLarge,
        error.HttpResponseTooLarge,
        error.HttpTruncatedResponse,
        error.HttpContentEncodingUnsupported,
        error.HttpContentDecodingFailed,
        error.HttpDecodedBodyTooLarge,
        => true,
        else => false,
    };
}

fn retryable_tls(err: anyerror) bool {
    return switch (err) {
        error.TlsPeerAlert,
        error.TlsUnexpectedMessage,
        error.TlsInvalidKeyShare,
        error.TlsFinishedInvalid,
        error.TlsRecordLimit,
        error.TlsInvalidRecord,
        error.TlsConnectionTruncated,
        error.TlsAuthenticationFailed,
        error.TlsInvalidContentType,
        error.TlsRecordTooLarge,
        error.TlsTruncatedRecord,
        error.TlsHandshakeTooLarge,
        error.TlsInvalidHandshake,
        error.TlsRetryUnsupported,
        error.TlsUnsupportedNegotiation,
        error.SignatureVerificationFailed,
        error.WeakPublicKey,
        error.NonCanonical,
        error.InvalidEncoding,
        error.IdentityElement,
        => true,
        else => false,
    };
}

fn retryable_certificate(err: anyerror) bool {
    return switch (err) {
        error.CertificateChainLoop,
        error.CertificateServerIsAuthority,
        error.CertificateKeyUsageInvalid,
        error.CertificateChainEmpty,
        error.TooManyCertificates,
        error.CertificateInputTooLarge,
        error.CertificateNotYetValid,
        error.CertificateExpired,
        error.CertificatePurposeInvalid,
        error.CertificateAuthorityRequired,
        error.CertificatePathTooLong,
        error.CertificatePublicKeyInvalid,
        error.CertificateIssuerMismatch,
        error.CertificateSignatureInvalid,
        error.CertificateUntrusted,
        error.CertificateHostMismatch,
        error.InvalidCertificate,
        error.UnsupportedCertificateVersion,
        error.UnsupportedCertificateConstraint,
        error.UnsupportedCertificateAlgorithm,
        error.UnsupportedCertificateName,
        error.InvalidCertificateTime,
        error.TooManyCertificateExtensions,
        error.DuplicateCertificateExtension,
        error.UnsupportedCriticalCertificateExtension,
        error.TooManyCertificateNames,
        error.CertificateNamesTooLarge,
        error.InvalidCertificateName,
        error.InvalidDer,
        error.UnsupportedDerTag,
        error.DerTooLarge,
        error.NestingTooDeep,
        error.TooManyDerNodes,
        => true,
        else => false,
    };
}

pub fn encode_request(options: Options, output: []u8) ![]const u8 {
    try options.url.validate();
    return write_request(options, output) catch |err| {
        return if (err == error.WriteFailed) error.BufferTooSmall else err;
    };
}

fn write_request(options: Options, output: []u8) ![]const u8 {
    if (options.port == 0) return error.InvalidPort;
    if (options.num_want < -1) return error.InvalidNumWant;
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("GET ");
    if (options.url.target.len == 0 or options.url.target[0] != '/') try writer.writeByte('/');
    try writer.writeAll(options.url.target);
    const query = std.mem.indexOfScalar(u8, options.url.target, '?');
    if (query == null) {
        try writer.writeByte('?');
    } else if (!std.mem.endsWith(u8, options.url.target, "?") and
        !std.mem.endsWith(u8, options.url.target, "&")) try writer.writeByte('&');
    try write_identity(&writer, options);
    try writer.print("&uploaded={d}&downloaded={d}&left={d}" ++
        "&compact=1&no_peer_id=1&key={d}&numwant={d}", .{
        options.uploaded_bytes, options.downloaded_bytes, options.left_bytes,
        options.key,            options.num_want,
    });
    if (options.event != .none) try writer.print("&event={s}", .{@tagName(options.event)});
    if (options.tracker_id.len > response.tracker_id_bytes_max) return error.InvalidTrackerId;
    if (options.tracker_id.len != 0) {
        try writer.writeAll("&trackerid=");
        try escaped_parameter(&writer, options.tracker_id);
    }
    if (options.ssl_port) |port| {
        if (port == 0) return error.InvalidPort;
        try writer.print("&ssl_port={d}", .{port});
    }
    if (!options.obfuscated) try url_module.write_address_parameters(&writer, options.addresses);
    if (options.i2p_destination.len != 0) {
        if (options.obfuscated) return error.InvalidAnnounceIp;
        try writer.writeAll("&ip=");
        try escaped_parameter(&writer, options.i2p_destination);
        try writer.writeAll(".i2p");
    }
    if (options.obfuscated) try validate_obfuscated(writer.buffered());
    try write_headers(&writer, options.url.authority, options.limits.agent());
    return writer.buffered();
}

fn write_identity(writer: *Io.Writer, options: Options) !void {
    if (options.obfuscated) {
        var parameters: [128]u8 = undefined;
        try writer.writeAll(try obfuscation.encode_announce_parameters(.{
            .info_hash = options.info_hash,
            .port = options.port,
        }, &parameters));
        try writer.writeAll("&peer_id=");
        try binary_parameter(writer, &options.peer_id);
        return;
    }
    try writer.writeAll("info_hash=");
    try binary_parameter(writer, &options.info_hash);
    try writer.writeAll("&peer_id=");
    try binary_parameter(writer, &options.peer_id);
    try writer.print("&port={d}", .{options.port});
}

fn validate_obfuscated(request_line: []const u8) !void {
    const separator = std.mem.indexOfScalar(u8, request_line, '?') orelse
        return error.MissingObfuscatedInfoHash;
    try obfuscation.validate_query(request_line[separator + 1 ..]);
}

fn escaped_parameter(writer: *Io.Writer, bytes: []const u8) !void {
    for (bytes) |byte| {
        const unreserved = std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '.' or
            byte == '_' or byte == '~';
        if (unreserved) try writer.writeByte(byte) else try writer.print("%{X:0>2}", .{byte});
    }
}

fn write_headers(writer: *Io.Writer, authority: []const u8, agent: []const u8) !void {
    try writer.print(" HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\n" ++
        "Accept-Encoding: " ++ accept_encoding ++ "\r\n", .{authority});
    if (agent.len != 0) try writer.print("User-Agent: {s}\r\n", .{agent});
    try writer.writeAll("\r\n");
}

pub const accept_encoding = "gzip, deflate";

pub fn encode_scrape_request(options: ScrapeOptions, workspace: *Workspace) ![]const u8 {
    try options.url.validate();
    const target = try scrape_module.derive_target(options.url.target, &workspace.scrape_target);
    var writer: Io.Writer = .fixed(&workspace.request);
    write_scrape_request(&writer, target, options) catch |err| {
        return if (err == error.WriteFailed) error.BufferTooSmall else err;
    };
    return writer.buffered();
}

fn write_scrape_request(writer: *Io.Writer, target: []const u8, options: ScrapeOptions) !void {
    try writer.writeAll("GET ");
    try scrape_module.write_query(writer, target, options.info_hashes);
    try write_headers(writer, options.url.authority, options.limits.agent());
}

fn binary_parameter(writer: *Io.Writer, bytes: []const u8) !void {
    for (bytes) |byte| try writer.print("%{X:0>2}", .{byte});
}

test "HTTP client: request preserves binary bytes counters query event and authority" {
    var output: [8192]u8 = undefined;
    const options: Options = .{
        .address = .{ .ip6 = .loopback(8080) },
        .url = try url_module.parse("http://[::1]:8080?pass=x%2By"),
        .info_hash = @splat(0),
        .peer_id = @splat(255),
        .port = 6881,
        .left_bytes = 9007199254740993,
        .uploaded_bytes = 9007199254740995,
        .downloaded_bytes = 9007199254740997,
        .key = 17,
        .event = .completed,
    };
    const request = try encode_request(options, &output);
    try std.testing.expect(std.mem.startsWith(u8, request, "GET /?pass=x%2By&info_hash=%00"));
    for ([_][]const u8{
        "peer_id=%FF%FF",              "left=9007199254740993", "uploaded=9007199254740995",
        "downloaded=9007199254740997", "event=completed",       "Host: [::1]:8080\r\n",
    }) |needle| try std.testing.expect(std.mem.indexOf(u8, request, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, request, "User-Agent: ZigTorrent\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, request, "&compact=1&no_peer_id=1&key=17") != null);
    const accept = "Accept-Encoding: gzip, deflate\r\n";
    try std.testing.expect(std.mem.indexOf(u8, request, accept) != null);
    var periodic = options;
    periodic.event = .none;
    const periodic_request = try encode_request(periodic, &output);
    try std.testing.expect(std.mem.indexOf(u8, periodic_request, "event=") == null);
    try std.testing.expect(std.mem.indexOf(u8, periodic_request, "trackerid=") == null);
    try std.testing.expect(@sizeOf(Workspace) <= 512 * 1024);
}

test "HTTP client: BEP 3 tracker id is echoed escaped and bounded" {
    var output: [8192]u8 = undefined;
    var options: Options = .{
        .address = .{ .ip4 = .loopback(8080) },
        .url = try url_module.parse("http://127.0.0.1:8080/announce"),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 1,
        .key = 3,
        .event = .none,
        .tracker_id = "id 7&x",
    };
    const request = try encode_request(options, &output);
    try std.testing.expect(std.mem.indexOf(u8, request, "&trackerid=id%207%26x") != null);
    const oversized: [response.tracker_id_bytes_max + 1]u8 = @splat('t');
    options.tracker_id = &oversized;
    try std.testing.expectError(error.InvalidTrackerId, encode_request(options, &output));
}

test {
    _ = url_module;
    _ = framing;
    _ = response;
    _ = http_encoding;
    _ = scrape_module;
    _ = ssrf;
}

test "HTTP client: SSRF mitigation refuses local non-announce targets before any I/O" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options: Options = .{
        .address = .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 1 }, .port = 9091 } },
        .url = try url_module.parse("http://192.168.1.1:9091/transmission/rpc?x="),
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .port = 6881,
        .left_bytes = 1,
        .key = 0,
    };
    try std.testing.expectError(error.SsrfRejected, announce(testing_io, options, workspace));
    try std.testing.expect(!workspace.announce_attempted);
    const hashes = [_][20]u8{@splat(1)};
    var files: [1]scrape_module.File = undefined;
    try std.testing.expectError(error.SsrfRejected, scrape(testing_io, .{
        .address = options.address,
        .url = try url_module.parse("http://192.168.1.1:9091/announce.php"),
        .info_hashes = &hashes,
    }, workspace, &files));
    options.limits.ssrf_mitigation = false;
    try options.limits.admit_address(options.address, options.url.target);
}

test "HTTP client: unspecified tracker addresses are never dialed directly" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    for ([_][]const u8{ "http://0.0.0.0:6969/announce", "https://0.0.0.0:6969/announce" }) |url| {
        const options: Options = .{
            .address = .{ .ip4 = .{ .bytes = @splat(0), .port = 6969 } },
            .url = try url_module.parse(url),
            .info_hash = @splat(0),
            .peer_id = @splat(0),
            .port = 6881,
            .left_bytes = 1,
            .key = 0,
        };
        workspace.announce_attempted = false;
        const result = announce(testing_io, options, workspace);
        try std.testing.expectError(error.UnresolvedAddress, result);
        try std.testing.expect(!workspace.announce_attempted);
    }
}

test "HTTP client: invalid output forged URL and failed attempts never expose a response" {
    var output: [8]u8 = undefined;
    var options: Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try url_module.parse("http://localhost/a"),
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .port = 6881,
        .left_bytes = 1,
        .key = 0,
    };
    try std.testing.expectError(error.BufferTooSmall, encode_request(options, &output));
    options.url.authority = "localhost\r\nInjected: true";
    try std.testing.expectError(error.InvalidTrackerUrl, encode_request(options, &output));
    options.url = try url_module.parse("http://localhost/a");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.announce_attempted = true;
    options.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, announce(testing_io, options, workspace));
    try std.testing.expect(!workspace.announce_attempted);
}

test "HTTP client: HTTPS requires bounded valid explicit trust before opening a connection" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options: Options = .{
        .address = .{ .ip4 = .loopback(443) },
        .url = try url_module.parse("https://localhost/announce"),
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .port = 6881,
        .left_bytes = 1,
        .key = 0,
    };
    workspace.announce_attempted = true;
    try std.testing.expectError(
        error.TlsTrustRequired,
        announce(testing_io, options, workspace),
    );
    try std.testing.expect(!workspace.announce_attempted);
    const oversized: [trust_bundle.bytes_max + 1]u8 = @splat(0);
    options.tls_root_der = &oversized;
    try std.testing.expectError(
        error.CertificateInputTooLarge,
        announce(testing_io, options, workspace),
    );
    try std.testing.expect(!workspace.announce_attempted);
    options.tls_root_der = "invalid";
    try std.testing.expectError(error.InvalidDer, announce(testing_io, options, workspace));
    try std.testing.expect(!workspace.announce_attempted);
}

test "HTTP client: hostile TLS peer permits alternate trackers but local failures propagate" {
    for ([_]anyerror{
        error.TlsAuthenticationFailed,
        error.TlsConnectionTruncated,
        error.TlsUnsupportedNegotiation,
        error.CertificateHostMismatch,
        error.CertificateExpired,
        error.UnsupportedCertificateAlgorithm,
        error.InvalidDer,
        error.SignatureVerificationFailed,
    }) |err| try std.testing.expect(retryable(err));
    for ([_]anyerror{
        error.Canceled,
        error.SystemResources,
        error.BufferTooSmall,
        error.TlsTrustRequired,
        error.TlsHandshakeBusy,
        error.InvalidCertificateSpan,
    }) |err| try std.testing.expect(!retryable(err));
}

const test_gzip_announce =
    "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x4b\xb1\xb0\x4a\xce\xcf\x2d\xc8\x49\x2d" ++
    "\x49\xcd\x34\x4e\x35\x34\xb4\x4a\xad\x28\x49\x2d\xca\x4b\xcc\x51\xc8\x2c\x30\xb1" ++
    "\x3a\xc0\xc0\xc4\x69\x61\x95\x99\x07\x14\x2a\x4b\xcc\xc9\xb4\x34\x30\x48\x35\xb5" ++
    "\x2a\x48\x4d\x2d\x2a\x36\xb3\xaa\x67\x60\x60\x94\x7a\x98\x0a\x00\x75\x4b\xf1\x09" ++
    "\x41\x00\x00\x00";

const TestTracker = struct {
    server: *Io.net.Server,
    bodies: []const []const u8,
    encodings: []const []const u8,
    requests: u32 = 0,
    request_bytes: [8192]u8 = undefined,
    request_len: usize = 0,

    fn serve(self: *TestTracker, io: Io) !void {
        for (self.bodies, self.encodings) |body, encoding| {
            const stream = try tcp_deadline.accept(io, self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            defer stream.close(io);
            self.request_len = try test_read_request(io, stream, &self.request_bytes);
            self.requests += 1;
            var header: [256]u8 = undefined;
            const head = try std.fmt.bufPrint(
                &header,
                "HTTP/1.1 200 OK\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n",
                .{ encoding, body.len },
            );
            const timeout: Io.Timeout = .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            };
            try write_all(io, stream, timeout, head);
            try write_all(io, stream, timeout, body);
        }
    }

    fn request(self: *const TestTracker) []const u8 {
        return self.request_bytes[0..self.request_len];
    }
};

fn test_read_request(io: Io, stream: Io.net.Stream, output: []u8) !usize {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) } });
        const received = try result.net_read;
        if (received.data_len == 0) return error.EndOfStream;
        count += received.data_len;
        if (std.mem.indexOf(u8, output[0..count], "\r\n\r\n") != null) return count;
    }
    return error.BufferTooSmall;
}

test "HTTP client: gzip announce scrape and retry hints traverse a loopback tracker" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 1,
    });
    defer server.deinit(io);
    const hash: [20]u8 = @splat('h');
    var remote: TestTracker = .{
        .server = &server,
        .bodies = &.{
            test_gzip_announce,
            "d5:filesd20:hhhhhhhhhhhhhhhhhhhhd8:completei4e10:incompletei2eeee",
            "d14:failure reason4:busy8:retry ini7ee",
        },
        .encodings = &.{ "Content-Encoding: gzip\r\n", "", "" },
    };
    var future = try io.concurrent(TestTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const url_text = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce?pass=1", .{
        server.socket.address,
    });
    const url = try url_module.parse(url_text);
    const options: Options = .{
        .address = server.socket.address,
        .url = url,
        .info_hash = hash,
        .peer_id = @splat('p'),
        .port = 6881,
        .left_bytes = 1,
        .key = 9,
        .addresses = .{ .ipv4 = .{ 198, 51, 100, 4 } },
    };
    const announced = (try announce(io, options, workspace)).success;
    try std.testing.expectEqual(@as(u32, 900), announced.interval_seconds);
    try std.testing.expectEqual(@as(u32, 3), announced.seeders);
    try std.testing.expectEqual(@as(usize, 1), announced.peers.len);
    try std.testing.expectEqualDeep(
        udp.ExternalIp{ .ipv4 = .{ 192, 0, 2, 9 } },
        announced.external_ip.?,
    );
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "&ipv4=198.51.100.4") != null);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "Accept-Encoding: gzip") != null);
    var files: [2]scrape_module.File = undefined;
    const scraped = (try scrape(io, .{
        .address = server.socket.address,
        .url = url,
        .info_hashes = &.{hash},
    }, workspace, &files)).success;
    try std.testing.expectEqual(@as(usize, 1), scraped.files.len);
    try std.testing.expectEqual(@as(u32, 4), scraped.files[0].seeders);
    const scrape_line = "GET /scrape?pass=1&info_hash=";
    try std.testing.expect(std.mem.startsWith(u8, remote.request(), scrape_line));
    const rejected = try announce(io, options, workspace);
    try std.testing.expectEqualStrings("busy", rejected.failure);
    try std.testing.expectEqual(@as(u32, 7), workspace.retry_hint.minutes);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 3), remote.requests);
}

test "HTTP client: scrape request rejects unsupported targets and hash bounds before I/O" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options: ScrapeOptions = .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try url_module.parse("http://localhost/tracker"),
        .info_hashes = &.{@as([20]u8, @splat(0))},
    };
    try std.testing.expectError(
        error.ScrapeUnsupported,
        scrape(testing_io, options, workspace, &.{}),
    );
    try std.testing.expect(!workspace.announce_attempted);
    options.url = try url_module.parse("http://localhost/announce");
    options.info_hashes = &.{};
    try std.testing.expectError(
        error.InvalidScrapeCount,
        scrape(testing_io, options, workspace, &.{}),
    );
    var many: [scrape_module.hashes_max][20]u8 = @splat(@splat(0xab));
    options.info_hashes = &many;
    const request = try encode_scrape_request(options, workspace);
    try std.testing.expect(std.mem.endsWith(u8, request, "User-Agent: ZigTorrent\r\n\r\n"));
    try std.testing.expect(std.mem.startsWith(u8, request, "GET /scrape?info_hash=%AB"));
}

test "HTTP client: scrape traverses an HTTP CONNECT proxy and denied routes stay offline" {
    const io = testing_io;
    const test_relay = @import("../net/proxy/test_relay.zig");
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 1,
    });
    defer server.deinit(io);
    const hash: [20]u8 = @splat('h');
    var remote: TestTracker = .{
        .server = &server,
        .bodies = &.{"d5:filesd20:hhhhhhhhhhhhhhhhhhhhd8:completei4e10:incompletei2eeee"},
        .encodings = &.{""},
    };
    var future = try io.concurrent(TestTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var relay = try test_relay.Relay.init(io, .http_connect);
    defer relay.deinit(io);
    var relay_task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = relay_task.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const url_text = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{
        server.socket.address,
    });
    var options: ScrapeOptions = .{
        .address = server.socket.address,
        .url = try url_module.parse(url_text),
        .info_hashes = &.{hash},
        .proxy = .{ .address = relay.address(), .policy = .{ .kind = .http_connect } },
    };
    var files: [2]scrape_module.File = undefined;
    const scraped = (try scrape(io, options, workspace, &files)).success;
    try std.testing.expectEqual(@as(u32, 4), scraped.files[0].seeders);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    options.proxy.?.policy.trackers = false;
    try std.testing.expectError(error.SourceRouteDenied, scrape(io, options, workspace, &files));
    try std.testing.expectEqual(@as(u32, 1), remote.requests);
}

test "HTTP client: BEP 8 request hides info hash and port while ssl and I2P extend query" {
    var output: [8192]u8 = undefined;
    const hash: [20]u8 = @splat(7);
    var options: Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try url_module.parse("http://localhost/announce?pass=1"),
        .info_hash = hash,
        .peer_id = @splat(1),
        .port = 6881,
        .left_bytes = 1,
        .key = 2,
        .addresses = .{ .ipv4 = .{ 198, 51, 100, 4 } },
        .obfuscated = true,
        .ssl_port = 4433,
    };
    const masked = try encode_request(options, &output);
    try std.testing.expect(std.mem.indexOf(u8, masked, "info_hash=") == null);
    try std.testing.expect(std.mem.indexOf(u8, masked, "ipv4=") == null);
    try std.testing.expect(std.mem.indexOf(u8, masked, "&ssl_port=4433") != null);
    var digest: [64]u8 = undefined;
    const sha = try obfuscation.percent_encode(&obfuscation.sha_ih(hash), &digest);
    var expected: [128]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&expected, "GET /announce?pass=1&sha_ih={s}&port={d}&", .{
        sha, obfuscation.obscure_port(hash, 6881),
    });
    try std.testing.expect(std.mem.startsWith(u8, masked, prefix));
    options.i2p_destination = "AB~-";
    try std.testing.expectError(error.InvalidAnnounceIp, encode_request(options, &output));
    options.obfuscated = false;
    options.ssl_port = null;
    options.url = try url_module.parse("http://tracker.i2p/announce");
    const garlic = try encode_request(options, &output);
    try std.testing.expect(std.mem.indexOf(u8, garlic, "&ip=AB~-.i2p HTTP/1.1") != null);
    try std.testing.expect(std.mem.indexOf(u8, garlic, "ssl_port") == null);
    options.ssl_port = 0;
    try std.testing.expectError(error.InvalidPort, encode_request(options, &output));
    options.ssl_port = null;
    options.obfuscated = true;
    options.i2p_destination = &.{};
    options.url = try url_module.parse("http://localhost/announce?sha_ih=1");
    try std.testing.expectError(
        error.MissingObfuscatedInfoHash,
        encode_request(options, &output),
    );
}

test "HTTP client: BEP 8 announce unmasks peers from a loopback tracker" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 1,
    });
    defer server.deinit(io);
    const hash: [20]u8 = @splat('m');
    var peers = [_]u8{ 10, 0, 0, 1, 0x1a, 0xe1, 10, 0, 0, 2, 0x1a, 0xe2 };
    const masked = try obfuscation.encode_peers(.{
        .info_hash = hash,
        .iv = "vector",
        .pairs = 2,
    }, .ip4, &peers);
    var body_bytes: [256]u8 = undefined;
    const body = try std.fmt.bufPrint(
        &body_bytes,
        "d1:ii{d}e8:intervali60e2:iv6:vector1:ni{d}e5:peers12:{s}e",
        .{ masked.i, masked.n, peers },
    );
    var remote: TestTracker = .{ .server = &server, .bodies = &.{body}, .encodings = &.{""} };
    var future = try io.concurrent(TestTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const url_text = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{
        server.socket.address,
    });
    const announced = (try announce(io, .{
        .address = server.socket.address,
        .url = try url_module.parse(url_text),
        .info_hash = hash,
        .peer_id = @splat('p'),
        .port = 6881,
        .left_bytes = 1,
        .key = 9,
        .obfuscated = true,
    }, workspace)).success;
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 2), announced.peers.len);
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 2 }, &announced.peers[1].ipv4.address);
    try std.testing.expectEqual(@as(u16, 6882), announced.peers[1].ipv4.port);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "sha_ih=") != null);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "info_hash=") == null);
}

test "HTTP client: IDNA hosts are refused when they are not allowed" {
    try std.testing.expect(idna_host("xn--bcher-kva.example"));
    try std.testing.expect(idna_host("b\xc3\xbccher.example"));
    try std.testing.expect(!idna_host("tracker.example"));
    const strict: Limits = .{ .allow_idna = false };
    try std.testing.expectError(error.IdnaHostnameRejected, strict.admit_host("xn--p1ai"));
    try strict.admit_host("tracker.example");
}

test {
    _ = http_gate;
}

test "silent tracker: a proxy that does not answer marks no tracker" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const url_text = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{
        server.socket.address,
    });
    var gate: Gate = .{};
    const options: Options = .{
        .address = server.socket.address,
        .url = try url_module.parse(url_text),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 1,
        .key = 3,
        .timeout_ms = 2200,
        .proxy = .{ .address = server.socket.address, .policy = .{ .kind = .http_connect } },
        .limits = .{ .gate = &gate },
    };
    const tracker = reputation.of_text(url_text).?;
    for (0..2) |_| try std.testing.expectError(error.Timeout, announce(io, options, workspace));
    try std.testing.expect(!gate.silent(io, tracker));
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    var direct = options;
    direct.proxy = null;
    for (0..2) |_| try std.testing.expectError(error.Timeout, announce(io, direct, workspace));
    try std.testing.expect(gate.silent(io, tracker));
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

test "silent tracker: a refused connection marks no tracker" {
    const io = testing_io;
    var probe = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 1,
    });
    const address = probe.socket.address;
    probe.deinit(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const url_text = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{address});
    var gate: Gate = .{};
    const options: Options = .{
        .address = address,
        .url = try url_module.parse(url_text),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 1,
        .key = 3,
        .limits = .{ .gate = &gate },
    };
    for (0..2) |_| {
        const refused = announce(io, options, workspace);
        try std.testing.expectError(error.ConnectionRefused, refused);
    }
    try std.testing.expect(!gate.silent(io, reputation.of_text(url_text).?));
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}
