const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const utp = @import("../net/utp/stream.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const files_module = @import("../storage/files.zig");
const resume_module = @import("../storage/resume.zig");
const state = @import("../peer/state.zig");
const tcp_peer = @import("../net/tcp_peer.zig");

pub const Workspace = struct {
    transfer: tcp.Workspace,
    transport: utp.Workspace,
};

pub fn fetch(
    io: Io,
    torrent: torrent_module.Torrent,
    options: tcp.Fetch,
    workspace: *Workspace,
) !void {
    if (options.peer_filter) |filter| try filter.require_peer(io, options.address);
    try tcp_peer.require_utp_route(options.proxy);
    const layout = try tcp.layout_for(torrent);
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    try utp_address.validate_peer(options.address);
    const finish_us = try utp.execution_finish(io, options.timeout_ms);
    const transfer = &workspace.transfer;
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count());
        progress.verifying();
    }
    const storage = try files_module.open(io, torrent, .{
        .path = options.output_path,
        .resume_existing = options.resume_existing,
    }, &transfer.storage);
    defer storage.close(io);
    var peer = try state.Peer.init(layout, &transfer.available, &transfer.pending);
    const count = try resume_module.scan_storage(io, storage, torrent, .{
        .piece = &transfer.bytes,
        .verified = &transfer.verified,
        .deadline_ms = @intCast(finish_us / 1000),
    });
    try utp.check_deadline(io, finish_us);
    if (options.progress) |progress| progress.verified(torrent, &transfer.verified);
    if (count == torrent.piece_count()) {
        try tcp.finish_storage(io, storage, options.progress);
        return utp.check_deadline(io, finish_us);
    }
    var transport = try connect(io, options, finish_us, &workspace.transport);
    defer transport.deinit();
    const encryption = try secure(io, &transport, .{
        .options = options,
        .info_hash = torrent.info_hash,
        .finish_us = finish_us,
        .state = &transfer.encryption,
    });
    defer if (encryption) |value| value.clear();
    try tcp.fetch_prepared(io, torrent, storage, .{
        .channel = .{
            .utp = &transport,
            .frame = &transfer.frame,
            .layout = layout,
            .encryption = encryption,
        },
        .peer = &peer,
        .workspace = transfer,
        .progress = options.progress,
    }, .{ .verified_count = count });
    try tcp.finish_storage(io, storage, options.progress);
    try utp.check_deadline(io, finish_us);
    try transport.finish();
}

fn connect(io: Io, options: tcp.Fetch, finish_us: u64, workspace: *utp.Workspace) !utp.Stream {
    return utp.Stream.connect(io, .{
        .address = options.address,
        .timeout_ms = options.timeout_ms,
        .finish_us = finish_us,
    }, workspace);
}

const Secure = struct {
    options: tcp.Fetch,
    info_hash: [20]u8,
    finish_us: u64,
    state: *@import("../net/mse/root.zig").duplex.Duplex,
};

fn secure(
    io: Io,
    transport: *utp.Stream,
    input: Secure,
) !?*@import("../net/mse/root.zig").duplex.Duplex {
    const outcome = try tcp_peer.secure_utp(io, transport, .{
        .encryption = tcp_peer.encryption_for(
            input.options.encryption,
            input.info_hash,
            input.state,
            null,
        ),
        .address = input.options.address,
        .timeout = .{ .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, input.finish_us) * 1000),
        } },
    });
    switch (outcome) {
        .plaintext => return null,
        .encrypted => |value| return value,
        .retry_plaintext => {
            transport.deinit();
            transport.* = try connect(io, input.options, input.finish_us, transport.workspace);
            return null;
        },
    }
}

test "uTP download: complete resume publishes verified progress without connecting" {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    var metadata: [256]u8 = undefined;
    const source = try std.fmt.bufPrint(
        &metadata,
        "d4:infod6:lengthi3e4:name1:x12:piece lengthi3e6:pieces20:{s}ee",
        .{hash},
    );
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "complete", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abc", 0);
    var parent: [std.fs.max_path_bytes]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const output_path = try std.fmt.bufPrint(&path, "{s}/complete", .{parent[0..length]});
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var progress: @import("progress.zig").Progress = .{};
    try fetch(io, torrent, .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = output_path,
        .resume_existing = true,
        .timeout_ms = 1000,
        .progress = &progress,
    }, workspace);
    const snapshot = progress.snapshot();
    try std.testing.expectEqual(@import("progress.zig").Phase.completed, snapshot.phase);
    try std.testing.expectEqual(@as(u64, 3), snapshot.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), snapshot.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), snapshot.written_bytes);
}
