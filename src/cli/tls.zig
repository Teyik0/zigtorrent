const std = @import("std");
const zt = @import("zigtorrent");
const Io = std.Io;
const chain = zt.certificate_chain;
const pem = zt.certificate_pem;
const DerRoot = struct {
    bytes: [zt.certificate_trust_bundle.bytes_max + 1]u8 = undefined,
    spans: [chain.roots_max]chain.Span = undefined,
};

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len < 4 or args.len > 5) return error.InvalidArguments;
    if (!std.ascii.startsWithIgnoreCase(args[2], "https://")) return error.UnsupportedScheme;
    const timeout_ms = if (args.len == 5) try std.fmt.parseInt(u32, args[4], 10) else 3000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const url = try zt.tracker_http_url.parse(args[2]);
    var root: DerRoot = .{};
    const roots = if (std.mem.eql(u8, args[1], "tls-get-pem"))
        try load_pem(allocator, io, args[3])
    else
        try load_der(io, args[3], &root);
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + timeout_ms;
    const source_workspace = try allocator.create(zt.discovery.Workspace);
    const workspace = try allocator.create(zt.tls_client.Workspace);
    const decoder = try allocator.create(zt.tracker_http_framing.Decoder);
    var source = zt.discovery.Source{ .workspace = source_workspace };
    const addresses = try source.resolve(io, .{
        .host = url.host,
        .port = url.port,
        .literal = url.literal,
    }, .{
        .info_hash = @splat(0),
        .peer_id = @splat(0),
        .key = 0,
        .deadline_ms = deadline_ms,
        .operation_timeout_ms = timeout_ms,
    });
    var connection = try zt.tls_client.Connection.connect(io, .{
        .address = addresses[0],
        .hostname = url.host,
        .roots = roots,
        .timeout = .{ .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
        } },
    }, workspace);
    defer connection.close();
    try fetch(&connection, url, decoder, writer);
}

fn load_der(io: Io, path: []const u8, root: *DerRoot) !chain.Certificates {
    const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
    defer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
    const length = try file.readPositionalAll(io, &root.bytes, 0);
    if (length > zt.certificate_trust_bundle.bytes_max) return error.CertificateInputTooLarge;
    if (length == 0) return error.InvalidDer;
    return zt.certificate_trust_bundle.parse(root.bytes[0..length], &root.spans);
}

fn load_pem(allocator: std.mem.Allocator, io: Io, path: []const u8) !chain.Certificates {
    const source = try allocator.alloc(u8, pem.source_bytes_max + 1);
    const output = try allocator.alloc(u8, pem.decoded_bytes_max);
    const spans = try allocator.alloc(chain.Span, pem.certificates_max);
    const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
    defer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
    const length = try file.readPositionalAll(io, source, 0);
    if (length > pem.source_bytes_max) return error.CertificateInputTooLarge;
    const roots = try pem.decode(.{
        .source = source[0..length],
        .output = output,
        .spans = spans,
    });
    for (roots.spans) |span| {
        _ = try zt.certificate_parser.parse_anchor(roots.bytes[span.start..span.end]);
    }
    return roots;
}

fn fetch(
    connection: *zt.tls_client.Connection,
    url: zt.tracker_http_url.Http,
    decoder: *zt.tracker_http_framing.Decoder,
    writer: *Io.Writer,
) !void {
    var request: [4096]u8 = undefined;
    const encoded = try std.fmt.bufPrint(
        &request,
        "GET {s}{s} HTTP/1.1\r\nHost: {s}\r\nConnection: close\r\n\r\n",
        .{ if (url.target[0] == '/') "" else "/", url.target, url.authority },
    );
    try connection.write(encoded);
    zt.in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    var incoming: [4096]u8 = undefined;
    while (!decoder.finished()) {
        const count = try connection.read(&incoming);
        if (count == 0) break;
        try decoder.feed(incoming[0..count]);
    }
    const body = try decoder.finish();
    connection.shutdown() catch {};
    try writer.writeAll(body);
    try writer.flush();
}
