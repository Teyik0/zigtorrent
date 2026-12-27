const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");

fn script_path(buffer: []u8) ![]const u8 {
    const length = try Io.Dir.cwd().realPathFile(
        testing_io,
        "sdk/tests/v2_peer.ts",
        buffer,
    );
    return buffer[0..length];
}

fn peer(test_context: *context.Context, mode: []const u8) !std.process.Child {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    return std.process.spawn(testing_io, .{
        .argv = &.{ "node", try script_path(&buffer), mode },
        .cwd = .{ .dir = test_context.directory.dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn fixture(test_context: *context.Context) !void {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    var stdout: [4096]u8 = undefined;
    var stderr: [4096]u8 = undefined;
    const result = try process.run(testing_io, .{
        .argv = &.{ "node", try script_path(&path), "fixture" },
        .cwd = .{ .dir = test_context.directory.dir },
    }, &stdout, &stderr);
    try context.expect_result(result, null);
}

fn endpoint(address: Io.net.IpAddress, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{f}", .{address});
}

pub fn compare_file(test_context: *context.Context, name: []const u8) !void {
    var source_path: [128]u8 = undefined;
    var output_path: [128]u8 = undefined;
    var expected_bytes: [200000]u8 = undefined;
    var actual_bytes: [200000]u8 = undefined;
    const expected = try test_context.directory.dir.readFile(
        testing_io,
        try std.fmt.bufPrint(&source_path, "expected/{s}", .{name}),
        &expected_bytes,
    );
    const actual = try test_context.directory.dir.readFile(
        testing_io,
        try std.fmt.bufPrint(&output_path, "download/{s}", .{name}),
        &actual_bytes,
    );
    try std.testing.expectEqualSlices(u8, expected, actual);
}

fn copy_existing(test_context: *context.Context, corrupt: bool) !void {
    try test_context.directory.dir.createDirPath(testing_io, "download/nested");
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        var source_path: [128]u8 = undefined;
        var output_path: [128]u8 = undefined;
        var bytes: [200000]u8 = undefined;
        const input = try test_context.directory.dir.readFile(
            testing_io,
            try std.fmt.bufPrint(&source_path, "expected/{s}", .{name}),
            &bytes,
        );
        if (corrupt and std.mem.eql(u8, name, "a")) bytes[0] +%= 1;
        try test_context.write(try std.fmt.bufPrint(&output_path, "download/{s}", .{name}), input);
    }
}

fn finish_peer(child: *std.process.Child) !void {
    var stdout: [4096]u8 = undefined;
    var stderr: [4096]u8 = undefined;
    const result = try process.finish(testing_io, child, 3000, &stdout, &stderr);
    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("v2 peer failed: {s}\n", .{result.stderr});
    }
    try context.expect_result(result, null);
}

const Options = struct {
    mode: []const u8 = "valid",
    expected: ?[]const u8 = null,
    resume_existing: bool = false,
};

fn transfer(options: Options) !void {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try peer(&test_context, options.mode);
    defer child.kill(testing_io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    if (options.resume_existing) try copy_existing(&test_context, true);
    var text: [128]u8 = undefined;
    const result = try test_context.invoke(&.{
        if (options.resume_existing) "resume-v2" else "fetch-v2",
        "v2.torrent",
        try endpoint(address, &text),
        "download",
        "1500",
    });
    if (options.expected == null and result.term != .exited) {
        std.debug.print("v2 CLI unexpected termination: {any} {s}\n", .{
            result.term, result.stderr,
        });
    }
    try context.expect_result(result, options.expected);
    if (std.mem.eql(u8, options.mode, "bad_layers")) {
        try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
            testing_io,
            "download",
            .{},
        ));
        return;
    }
    try finish_peer(&child);
    if (std.mem.eql(u8, options.mode, "hash_flood")) {
        try test_context.expect_file("peer.hash_rejects", "64");
    }
    if (options.expected != null) {
        if (std.mem.eql(u8, options.mode, "corrupt")) {
            try test_context.expect_file("download/a", "");
            try test_context.expect_file("download/nested/c", "");
            var trace: [512]u8 = undefined;
            const directory = test_context.directory.dir;
            const requests = try directory.readFile(testing_io, "peer.requests", &trace);
            try std.testing.expect(std.mem.startsWith(u8, requests, "0,0"));
        }
        return;
    }
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        try compare_file(&test_context, name);
    }
    var trace: [512]u8 = undefined;
    const directory = test_context.directory.dir;
    const requests = try directory.readFile(testing_io, "peer.requests", &trace);
    if (options.resume_existing) try std.testing.expectEqualStrings("0,0", requests);
    if (std.mem.eql(u8, options.mode, "upload_request")) {
        try test_context.expect_file("peer.upload_rejects", "1");
    }
    if (std.mem.eql(u8, options.mode, "hash_piece_layer") or
        std.mem.eql(u8, options.mode, "hash_proof"))
    {
        try test_context.expect_file("peer.hash_responses", "1");
    }
    if (std.mem.eql(u8, options.mode, "hash_request") or
        std.mem.eql(u8, options.mode, "hash_unknown"))
    {
        try test_context.expect_file("peer.hash_rejects", "1");
    }
}

test "integration v2 transfer: independently generated multi-file data and short nonfinal piece" {
    try transfer(.{});
}

test "integration v2 transfer: eight pipelined requests are outstanding before data arrives" {
    try transfer(.{ .mode = "pipeline" });
}

test "integration v2 transfer: corrupt data is rejected before verified writes" {
    try transfer(.{ .mode = "corrupt", .expected = "HashMismatch" });
}

test "integration v2 transfer: handshake mismatch is explicit" {
    try transfer(.{ .mode = "wrong_hash", .expected = "InfoHashMismatch" });
}

test "integration v2 transfer: unsolicited block closes the connection" {
    try transfer(.{ .mode = "unsolicited", .expected = "UnsolicitedBlock" });
}

test "integration v2 transfer: truncated frame and oversized prefix are rejected" {
    try transfer(.{ .mode = "truncated", .expected = "TruncatedFrame" });
    try transfer(.{ .mode = "oversized", .expected = "MessageTooLarge" });
}

test "integration v2 transfer: rejected request fails without timeout" {
    try transfer(.{ .mode = "reject", .expected = "RequestRejected" });
}

test "integration v2 transfer: unsupported hash range receives a hash rejection" {
    try transfer(.{ .mode = "hash_request" });
}

test "integration v2 transfer: silent handshake obeys the shared deadline" {
    try transfer(.{ .mode = "silent", .expected = "Timeout" });
}

test "integration v2 transfer: resume rehashes and requests only the corrupt piece" {
    try transfer(.{ .resume_existing = true });
}

test "integration v2 transfer: verified resume needs no network and preserves files" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try fixture(&test_context);
    try copy_existing(&test_context, false);
    try context.expect_result(try test_context.invoke(&.{
        "resume-v2", "v2.torrent", "127.0.0.1:1", "download", "1000",
    }), null);
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        try compare_file(&test_context, name);
    }
    try context.expect_result(try test_context.invoke(&.{
        "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "1000",
    }), "PathAlreadyExists");
    try compare_file(&test_context, "a");
}

test "integration v2 transfer: tampered piece layers fail before opening storage" {
    try transfer(.{ .mode = "bad_layers", .expected = "MerkleRootMismatch" });
}

test "integration v2 transfer: metadata exhaustion and timeout bounds reject before storage" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const oversized = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, 0);
    try test_context.write("v2.torrent", oversized);
    try context.expect_result(try test_context.invoke(&.{
        "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "1000",
    }), "SourceTooLarge");
    try context.expect_result(try test_context.invoke(&.{
        "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "0",
    }), "InvalidTimeout");
    try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
        testing_io,
        "download",
        .{},
    ));
}

test "integration v2 transfer: download-only client explicitly rejects upload requests" {
    try transfer(.{ .mode = "upload_request" });
}

test "integration v2 transfer: choke does not erase the pending request before rejection" {
    try transfer(.{ .mode = "choke_reject", .expected = "RequestRejected" });
}

test "integration v2 transfer: empty file flushes without opening a peer connection" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("empty-v2.torrent", "d4:infod9:file treed5:emptyd0:" ++
        "d6:lengthi0eeee12:meta versioni2e4:name5:empty12:piece lengthi16384ee" ++
        "12:piece layersdee");
    const result = try test_context.invoke(&.{
        "fetch-v2", "empty-v2.torrent", "127.0.0.1:1", "empty-output", "500",
    });
    try context.expect_result(result, null);
    try test_context.expect_file("empty-output/empty", "");
}

test "integration v2 transfer: serves authenticated piece layer hashes" {
    try transfer(.{ .mode = "hash_piece_layer" });
}

test "integration v2 transfer: serves nonzero range Merkle proof with padded sibling" {
    try transfer(.{ .mode = "hash_proof" });
}

test "integration v2 transfer: unknown root rejects and hash flood exhausts bounded quota" {
    try transfer(.{ .mode = "hash_unknown" });
    try transfer(.{ .mode = "hash_oversize" });
    try transfer(.{ .mode = "hash_flood", .expected = "TooManyPackets" });
}

const MetadataOptions = struct {
    mode: []const u8 = "metadata_valid",
    expected: ?[]const u8 = null,
    tail_hash: bool = false,
    existing: bool = false,
};

fn metadata_transfer(options: MetadataOptions) !void {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try peer(&test_context, options.mode);
    defer child.kill(testing_io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var hash: [64]u8 = undefined;
    const actual = try test_context.directory.dir.readFile(testing_io, "v2.hash", &hash);
    try std.testing.expectEqual(hash.len, actual.len);
    if (options.tail_hash) hash[63] = if (hash[63] == '0') '1' else '0';
    if (options.existing) try test_context.write("info.output", "keep");
    var address_text: [128]u8 = undefined;
    const result = try test_context.invoke(&.{
        "metadata-v2", &hash, try endpoint(address, &address_text), "info.output", "1500",
    });
    try context.expect_result(result, options.expected);
    try finish_peer(&child);
    if (options.existing) return test_context.expect_file("info.output", "keep");
    if (options.expected != null) {
        try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openFile(
            testing_io,
            "info.output",
            .{},
        ));
        return;
    }
    var expected: [16384]u8 = undefined;
    const bytes = try test_context.directory.dir.readFile(
        testing_io,
        "expected.info",
        &expected,
    );
    try test_context.expect_file("info.output", bytes);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, &hash) != null);
}

test "integration v2 metadata: full SHA256 verified raw info copied and synced" {
    try metadata_transfer(.{});
}

test "integration v2 metadata: final hash bytes corruption and explicit reject fail closed" {
    try metadata_transfer(.{ .tail_hash = true, .expected = "HashMismatch" });
    try metadata_transfer(.{ .mode = "metadata_corrupt", .expected = "HashMismatch" });
    try metadata_transfer(.{ .mode = "metadata_reject", .expected = "MetadataRejected" });
}

test "integration v2 metadata: deadline invalid schema and existing output preserve files" {
    try metadata_transfer(.{ .mode = "metadata_silent", .expected = "Timeout" });
    try metadata_transfer(.{ .mode = "metadata_invalid_info", .expected = "MissingField" });
    try metadata_transfer(.{ .existing = true, .expected = "PathAlreadyExists" });
}

const MagnetOptions = struct {
    mode: []const u8 = "magnet_valid",
    expected: ?[]const u8 = null,
    timeout_ms: []const u8 = "5000",
    resume_existing: bool = false,
    fallback: bool = false,
    hostname: bool = false,
};

fn magnet_transfer(options: MagnetOptions) !void {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try peer(&test_context, options.mode);
    defer child.kill(testing_io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var hash: [64]u8 = undefined;
    const bytes = try test_context.directory.dir.readFile(testing_io, "v2.hash", &hash);
    try std.testing.expectEqual(hash.len, bytes.len);
    var uri: [512]u8 = undefined;
    var address_text: [128]u8 = undefined;
    const source = if (options.hostname)
        try std.fmt.bufPrint(&address_text, "localhost:{d}", .{address.getPort()})
    else
        try endpoint(address, &address_text);
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}{s}&x.pe={s}", .{
        hash, if (options.fallback) "&x.pe=127.0.0.1:1" else "", source,
    });
    if (options.resume_existing) try copy_existing(&test_context, true);
    const result = try test_context.invoke(&.{
        if (options.resume_existing) "magnet-v2-resume" else "magnet-v2",
        magnet,
        "download",
        options.timeout_ms,
    });
    try context.expect_result(result, options.expected);
    try finish_peer(&child);
    if (options.expected != null) {
        try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
            testing_io,
            "download",
            .{},
        ));
        return;
    }
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        try compare_file(&test_context, name);
    }
    try test_context.expect_file("peer.connections", "3");
    try test_context.expect_file("peer.layer_queries", "2");
    if (options.resume_existing) try test_context.expect_file("peer.requests", "0,0");
}

test "integration v2 magnet: BEP9 proofs and data download with explicit source fallback" {
    try magnet_transfer(.{ .fallback = true });
}

test "integration v2 magnet: resume verifies disk and repairs only corrupt data" {
    try magnet_transfer(.{ .resume_existing = true });
}

test "integration v2 magnet: proof corruption correlation and refusal create no output" {
    try magnet_transfer(.{ .mode = "magnet_bad_proof", .expected = "MerkleRootMismatch" });
    try magnet_transfer(.{ .mode = "magnet_wrong_fields", .expected = "MismatchedHashResponse" });
    try magnet_transfer(.{ .mode = "magnet_reject", .expected = "HashRequestRejected" });
}

test "integration v2 magnet: metadata and hashes share one absolute deadline" {
    try magnet_transfer(.{
        .mode = "magnet_shared_deadline",
        .timeout_ms = "1000",
        .expected = "Timeout",
    });
}

test "integration v2 discovery: localhost explicit peer resolves and transfers" {
    try magnet_transfer(.{ .hostname = true });
}

const AnnounceState = struct {
    test_context: *context.Context,
    hash: [20]u8,
    identity: ?[20]u8 = null,
    key: ?u32 = null,
    port: ?u16 = null,
    announces: u32 = 0,
    completed: bool = false,
    stopped: bool = false,

    fn observe(self: *AnnounceState, value: Announce) !void {
        try std.testing.expectEqualSlices(u8, &self.hash, value.hash);
        if (self.identity) |identity| try std.testing.expectEqualSlices(u8, &identity, value.id);
        if (self.key) |key| try std.testing.expectEqual(key, value.key);
        if (self.port) |port| try std.testing.expectEqual(port, value.port);
        try std.testing.expect(value.port != 0 and value.id.len == 20);
        self.identity = value.id[0..20].*;
        self.key = value.key;
        self.port = value.port;
        if (self.announces == 0) {
            try std.testing.expectEqual(@as(u32, 2), value.event);
            try std.testing.expectEqual(@as(u64, 1), value.left);
            try std.testing.expectEqual(@as(u64, 0), value.downloaded);
        } else switch (value.event) {
            0 => try std.testing.expect(!self.completed and !self.stopped),
            1 => {
                try std.testing.expect(!self.completed and !self.stopped);
                try std.testing.expectEqual(@as(u64, 0), value.left);
                try std.testing.expectEqual(@as(u64, 72770), value.downloaded);
                for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
                    try compare_file(self.test_context, name);
                }
                self.completed = true;
            },
            3 => {
                try std.testing.expect(self.completed and !self.stopped);
                try std.testing.expectEqual(@as(u64, 0), value.left);
                try std.testing.expectEqual(@as(u64, 72770), value.downloaded);
                self.stopped = true;
            },
            else => return error.UnexpectedAnnounce,
        }
        self.announces += 1;
    }
};

const Announce = struct {
    hash: []const u8,
    id: []const u8,
    key: u32,
    port: u16,
    event: u32,
    downloaded: u64,
    left: u64,
};

const DiscoveryTracker = struct {
    state: AnnounceState,
    peer_port: u16,
    socket: ?Io.net.Socket = null,
    listener: ?Io.net.Server = null,

    fn serve(self: *DiscoveryTracker) !void {
        try network.bounded(testing_io, serve_bounded, .{self}, 8000);
    }

    fn serve_bounded(self: *DiscoveryTracker) !void {
        for (0..16) |_| {
            if (self.socket) |socket| try self.udp_request(socket) else try self.http_request();
            if (self.state.stopped) return;
        }
        return error.TrackerAnnounceBudget;
    }

    fn udp_request(self: *DiscoveryTracker, socket: Io.net.Socket) !void {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        const packet = try socket.receiveTimeout(io, &bytes, network.deadline(io, 6000));
        try std.testing.expect(!packet.flags.trunc and packet.data.len >= 16);
        var response: [26]u8 = @splat(0);
        @memcpy(response[4..8], bytes[12..16]);
        if (packet.data.len == 16) {
            try std.testing.expectEqual(@as(u64, 0x41727101980), read_integer(u64, &bytes, 0));
            try std.testing.expectEqual(@as(u32, 0), read_integer(u32, &bytes, 8));
            std.mem.writeInt(u64, response[8..16], 123, .big);
            return socket.sendTimeout(
                io,
                &packet.from,
                response[0..16],
                network.deadline(io, 1000),
            );
        }
        try std.testing.expectEqual(@as(usize, 110), packet.data.len);
        try std.testing.expectEqualSlices(u8, "\x02\x09/announce\x00", packet.data[98..]);
        try std.testing.expectEqual(@as(u64, 123), read_integer(u64, &bytes, 0));
        try std.testing.expectEqual(@as(u32, 1), read_integer(u32, &bytes, 8));
        try self.state.observe(.{
            .hash = bytes[16..36],
            .id = bytes[36..56],
            .key = read_integer(u32, &bytes, 88),
            .port = read_integer(u16, &bytes, 96),
            .event = read_integer(u32, &bytes, 80),
            .downloaded = read_integer(u64, &bytes, 56),
            .left = read_integer(u64, &bytes, 64),
        });
        std.mem.writeInt(u32, response[0..4], 1, .big);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        @memcpy(response[20..24], &[_]u8{ 127, 0, 0, 1 });
        std.mem.writeInt(u16, response[24..26], self.peer_port, .big);
        try socket.sendTimeout(io, &packet.from, &response, network.deadline(io, 1000));
    }

    fn http_request(self: *DiscoveryTracker) !void {
        const io = testing_io;
        const stream = try self.listener.?.accept(io);
        defer stream.close(io);
        const connection: network.Connection = .{
            .io = io,
            .stream = stream,
            .timeout = network.deadline(io, 6000),
        };
        var bytes: [4096]u8 = undefined;
        const request = try tracker_request(connection, &bytes);
        var hash: [20]u8 = undefined;
        var identity: [20]u8 = undefined;
        try tracker_binary(try tracker_parameter(request, "info_hash"), &hash);
        try tracker_binary(try tracker_parameter(request, "peer_id"), &identity);
        const event = tracker_parameter(request, "event") catch |err| switch (err) {
            error.MissingParameter => "",
            else => return err,
        };

        try self.state.observe(.{
            .hash = &hash,
            .id = &identity,
            .key = try tracker_number(u32, request, "key"),
            .port = try tracker_number(u16, request, "port"),
            .event = try tracker_event(event),
            .downloaded = try tracker_number(u64, request, "downloaded"),
            .left = try tracker_number(u64, request, "left"),
        });
        var body: [64]u8 = undefined;
        var writer: Io.Writer = .fixed(&body);
        try writer.writeAll("d8:intervali1800e5:peers6:");
        try writer.writeAll(&[_]u8{ 127, 0, 0, 1 });
        var port: [2]u8 = undefined;
        std.mem.writeInt(u16, &port, self.peer_port, .big);
        try writer.writeAll(&port);
        try writer.writeByte('e');
        var header: [128]u8 = undefined;
        const response_header = try std.fmt.bufPrint(
            &header,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
            .{writer.buffered().len},
        );
        try connection.write_all(response_header);
        try connection.write_all(writer.buffered());
    }
};

fn tracker_event(event: []const u8) !u32 {
    if (std.mem.eql(u8, event, "started")) return 2;
    if (std.mem.eql(u8, event, "completed")) return 1;
    if (std.mem.eql(u8, event, "stopped")) return 3;
    if (event.len == 0) return 0;
    return error.UnexpectedAnnounce;
}

fn read_integer(comptime Type: type, bytes: []const u8, offset: usize) Type {
    return std.mem.readInt(Type, bytes[offset..][0..@sizeOf(Type)], .big);
}

fn tracker_request(connection: network.Connection, output: []u8) ![]const u8 {
    for (0..output.len) |index| {
        try connection.read_exact(output[index..][0..1]);
        if (index >= 3 and std.mem.eql(u8, output[index - 3 .. index + 1], "\r\n\r\n")) {
            return output[0 .. index + 1];
        }
    }
    return error.HttpRequestTooLarge;
}

fn tracker_parameter(request: []const u8, name: []const u8) ![]const u8 {
    const start = std.mem.indexOfScalar(u8, request, '?') orelse return error.MissingQuery;
    const end = std.mem.indexOfScalarPos(u8, request, start, ' ') orelse return error.BadQuery;
    var fields = std.mem.splitScalar(u8, request[start + 1 .. end], '&');
    while (fields.next()) |field| {
        const equal = std.mem.indexOfScalar(u8, field, '=') orelse return error.BadQuery;
        if (std.mem.eql(u8, field[0..equal], name)) return field[equal + 1 ..];
    }
    return error.MissingParameter;
}

fn tracker_number(comptime Type: type, request: []const u8, name: []const u8) !Type {
    return std.fmt.parseInt(Type, try tracker_parameter(request, name), 10);
}

fn tracker_binary(source: []const u8, output: *[20]u8) !void {
    try std.testing.expectEqual(@as(usize, 60), source.len);
    for (output, 0..) |*byte, index| {
        try std.testing.expectEqual(@as(u8, '%'), source[index * 3]);
        const digits = source[index * 3 + 1 ..][0..2];
        byte.* = try std.fmt.parseInt(u8, digits, 16);
    }
}

fn tracker_transfer(http: bool) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try peer(&test_context, "magnet_valid");
    defer child.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var hash: [64]u8 = undefined;
    const bytes = try test_context.directory.dir.readFile(io, "v2.hash", &hash);
    try std.testing.expectEqual(hash.len, bytes.len);
    var binary_hash: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&binary_hash, &hash);
    var tracker = DiscoveryTracker{
        .state = .{ .test_context = &test_context, .hash = binary_hash[0..20].* },
        .peer_port = address.getPort(),
    };
    if (http) {
        tracker.listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    } else {
        tracker.socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        });
    }
    defer if (tracker.socket) |socket| socket.close(io);
    defer if (tracker.listener) |*listener| listener.deinit(io);
    var future = try io.concurrent(DiscoveryTracker.serve, .{&tracker});
    defer _ = future.cancel(io) catch {};
    const tracker_address = if (tracker.listener) |listener|
        listener.socket.address
    else
        tracker.socket.?.address;
    var uri: [512]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btmh:1220{s}&tr={s}://{f}/announce",
        .{ hash, if (http) "http" else "udp", tracker_address },
    );
    const result = try test_context.invoke(&.{ "magnet-v2", magnet, "download", "5000" });
    try context.expect_result(result, null);
    try finish_peer(&child);
    try future.await(io);
    try std.testing.expect(tracker.state.completed and tracker.state.stopped);
    try std.testing.expect(tracker.state.announces >= 3);
    try test_context.expect_file("peer.connections", "3");
}

test "integration v2 discovery: UDP tracker only identity events and files before completed" {
    try tracker_transfer(false);
}

test "integration v2 discovery: HTTP tracker only identity events and files before completed" {
    try tracker_transfer(true);
}

const DiscoveryDht = struct {
    socket: Io.net.Socket,
    hash: [20]u8,
    peer_port: u16,

    fn serve(self: *DiscoveryDht) !void {
        const io = testing_io;
        var bytes: [512]u8 = undefined;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 6000));
        try std.testing.expect(!packet.flags.trunc);
        const hash_key = "9:info_hash20:";
        const hash_start = std.mem.indexOf(u8, packet.data, hash_key) orelse
            return error.MissingInfoHash;
        try std.testing.expect(hash_start + hash_key.len + 20 <= packet.data.len);
        try std.testing.expectEqualSlices(
            u8,
            &self.hash,
            packet.data[hash_start + hash_key.len ..][0..20],
        );
        try std.testing.expect(std.mem.indexOf(u8, packet.data, "1:q9:get_peers") != null);
        const transaction_start = std.mem.indexOf(u8, packet.data, "1:t4:") orelse
            return error.MissingTransaction;
        try std.testing.expect(transaction_start + 9 <= packet.data.len);
        const transaction = packet.data[transaction_start + 5 ..][0..4].*;
        var output: [128]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        try writer.writeAll("d1:rd2:id20:");
        try writer.writeAll(&(@as([20]u8, @splat(7))));
        try writer.writeAll("5:token1:t6:valuesl6:");
        try writer.writeAll(&[_]u8{ 127, 0, 0, 1 });
        var port: [2]u8 = undefined;
        std.mem.writeInt(u16, &port, self.peer_port, .big);
        try writer.writeAll(&port);
        try writer.writeAll("ee1:t4:");
        try writer.writeAll(&transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.sendTimeout(
            io,
            &packet.from,
            writer.buffered(),
            network.deadline(io, 1000),
        );
    }
};

test "integration v2 discovery: explicit DHT bootstrap resolves SHA256 prefix and transfers" {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try peer(&test_context, "magnet_valid");
    defer child.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var hash: [64]u8 = undefined;
    const bytes = try test_context.directory.dir.readFile(io, "v2.hash", &hash);
    try std.testing.expectEqual(hash.len, bytes.len);
    var binary_hash: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&binary_hash, &hash);
    var node = DiscoveryDht{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .hash = binary_hash[0..20].*,
        .peer_port = address.getPort(),
    };
    defer node.socket.close(io);
    var future = try io.concurrent(DiscoveryDht.serve, .{&node});
    defer _ = future.cancel(io) catch {};
    var uri: [256]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}", .{hash});
    var bootstrap: [128]u8 = undefined;
    const result = try test_context.invoke(&.{
        "magnet-v2", magnet, "download", "5000", try endpoint(node.socket.address, &bootstrap),
    });
    try context.expect_result(result, null);
    try finish_peer(&child);
    try future.await(io);
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        try compare_file(&test_context, name);
    }
    try test_context.expect_file("peer.connections", "3");
}

fn seed_transfer(magnet_mode: bool) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try fixture(&test_context);
    var server = try test_context.spawn(&.{
        "seed-v2",                     "v2.torrent", "127.0.0.1:0", "expected", "7000",
        if (magnet_mode) "3" else "1",
    });
    defer server.kill(io);
    var line: [128]u8 = undefined;
    const address = try context.ready(&server, &line);
    var text: [128]u8 = undefined;
    const remote = try endpoint(address, &text);
    var hash: [64]u8 = undefined;
    const digest = try test_context.directory.dir.readFile(io, "v2.hash", &hash);
    var uri_buffer: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_buffer, "magnet:?xt=urn:btmh:1220{s}&x.pe={s}", .{
        digest, remote,
    });
    const args: []const []const u8 = if (magnet_mode)
        &.{ "magnet-v2", uri, "download", "5000" }
    else
        &.{ "fetch-v2", "v2.torrent", remote, "download", "5000" };
    try context.expect_result(try test_context.invoke(args), null);
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name|
        try compare_file(&test_context, name);
    const result = try process.finish(
        io,
        &server,
        8000,
        &test_context.stdout,
        &test_context.stderr,
    );
    try context.expect_result(result, null);
}

test "integration v2 seeding: independent metainfo transfers between Zig processes" {
    try seed_transfer(false);
}

test "integration v2 seeding: metadata layers and data resolve from a Zig seeder" {
    try seed_transfer(true);
}

test "integration v2 seeding: corrupt sources fail before listening and remain unchanged" {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try fixture(&test_context);
    const source = try test_context.directory.dir.openFile(
        io,
        "expected/a",
        .{ .mode = .read_write },
    );
    defer source.close(io);
    try source.writePositionalAll(io, "!", 0);
    const result = try test_context.invoke(&.{
        "seed-v2", "v2.torrent", "127.0.0.1:0", "expected", "1000", "1",
    });
    try context.expect_result(result, "HashMismatch");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try source.readPositionalAll(io, &byte, 0));
    try std.testing.expectEqual(@as(u8, '!'), byte[0]);
}
