const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const utp = @import("../net/utp/stream.zig");
const multiplexer = @import("../net/utp/multiplexer.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const files_module = @import("../storage/files.zig");
const resume_module = @import("../storage/resume.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const bencode = @import("../bencode.zig");
const seed = @import("seed.zig");
const failure_scope = @import("../net/peer_failure.zig");
const wire = @import("../peer/message.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const handshake = @import("../peer/handshake.zig");
const mse = @import("../net/mse/root.zig");
const seed_peers = @import("seed_peers.zig");

pub const active_connections_max = seed_peers.peers_inline_max;
pub const peers_capacity_max = seed_peers.peers_capacity_max;
pub const endpoints_capacity: multiplexer.Capacity = .{
    .endpoints = peers_capacity_max,
    .pending = 16,
    .tombstones = 16,
    .datagrams = peers_capacity_max * multiplexer.queue_packets_max / 2,
};
pub const Workspace = struct {
    peers: [active_connections_max]seed.PeerWorkspace,
    storage: files_module.Workspace,
    transports: [active_connections_max]utp.Workspace,
    multiplexer: multiplexer.Multiplexer,
    multiplexer_storage: multiplexer.Storage(endpoints_capacity),
};

pub const Buffers = struct { workspace: *Workspace, metadata_nodes: []bencode.Node };
pub const Options = struct {
    address: Io.net.IpAddress,
    source_path: []const u8,
    timeout_ms: u32 = 30000,
    connections_limit: u16 = 1,
    status: ?*Io.Writer = null,
    encryption: mse.policy.Settings = .{},
    peers_max: u8 = 0,
    peer_arena: ?seed_peers.Arena = null,
    peer_failed: ?seed.PeerFailed = null,
};
const PeerResult = struct { index: u8, failure: ?anyerror };
const Completion = union(enum) { accepted: anyerror!multiplexer.Handle, peer: PeerResult };
const Select = Io.Select(Completion);
const Session = struct {
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
    storage: files_module.Storage,
    service: metadata_service.Service,
    layout: wire.Layout,
    peer_id: [20]u8,
    finish_us: u64,
    peers_active_max: u8,

    fn peer(self: Session, index: usize) *seed.PeerWorkspace {
        std.debug.assert(index < self.peers_active_max);
        if (self.options.peer_arena) |arena| {
            return seed_peers.peer(seed.PeerWorkspace, arena, index);
        }
        return &self.workspace.peers[index];
    }

    fn transport(self: Session, index: usize) *utp.Workspace {
        std.debug.assert(index < self.peers_active_max);
        if (self.options.peer_arena) |arena| {
            return seed_peers.transport(seed.PeerWorkspace, arena, index);
        }
        return &self.workspace.transports[index];
    }
};

pub fn serve(io: Io, torrent: torrent_module.Torrent, options: Options, buffers: Buffers) !void {
    const finish_us = try utp.execution_finish(io, options.timeout_ms);
    const layout = try tcp.layout_for(torrent);
    try utp_address.validate_listen(options.address);
    if (options.connections_limit > seed.connections_max) return error.InvalidConnectionLimit;
    const peers_active_max = try seed_peers.active_limit(.{
        .peers_max = options.peers_max,
        .arena = options.peer_arena,
        .monitor_limit = null,
    });
    const workspace = buffers.workspace;
    const service = try metadata_service.Service.init(
        try torrent.info_bytes(),
        torrent.info_hash,
        buffers.metadata_nodes,
    );
    const storage = try files_module.open(io, torrent, .{
        .path = options.source_path,
        .read_only = true,
    }, &workspace.storage);
    defer storage.close(io);
    const scan_peer = if (options.peer_arena) |arena|
        seed_peers.peer(seed.PeerWorkspace, arena, 0)
    else
        &workspace.peers[0];
    const verified = try resume_module.scan_storage(io, storage, torrent, .{
        .piece = &scan_peer.bytes,
        .verified = &scan_peer.available,
        .deadline_ms = @intCast(finish_us / 1000),
    });
    lazy_memory.discard(&scan_peer.bytes);
    if (verified != torrent.piece_count()) return error.HashMismatch;
    try utp.check_deadline(io, finish_us);
    const peer_id = try seed.local_peer_id(io);
    const session: Session = .{
        .io = io,
        .torrent = torrent,
        .options = options,
        .workspace = workspace,
        .storage = storage,
        .service = service,
        .layout = layout,
        .peer_id = peer_id,
        .finish_us = finish_us,
        .peers_active_max = peers_active_max,
    };
    if (options.connections_limit == 1) return serve_single(session);
    return serve_multiplexed(session);
}

fn serve_single(session: Session) !void {
    try utp.check_deadline(session.io, session.finish_us);
    var listener = try utp.Listener.init(session.io, .{
        .address = session.options.address,
        .timeout_ms = session.options.timeout_ms,
        .finish_us = session.finish_us,
    });
    defer listener.deinit();
    if (session.options.status) |status| {
        try status.print("listening: {f}\n", .{listener.address});
        try status.flush();
    }
    var transport = try listener.accept(session.transport(0));
    defer transport.deinit();
    transport.close_on_eof = true;
    transport.connection.defer_fin_ack = true;
    try serve_transport(session, &transport, 0);
}

fn serve_multiplexed(session: Session) !void {
    const io = session.io;
    const owner = &session.workspace.multiplexer;
    in_place.assign_defaults(@TypeOf(owner.*), owner);
    try owner.start(io, .{
        .address = session.options.address,
        .finish_us = session.finish_us,
        .region = session.workspace.multiplexer_storage.region(),
    });
    defer owner.stop(io) catch {};
    if (session.options.status) |status| {
        try status.print("listening: {f}\n", .{try owner.address(io)});
        try status.flush();
    }
    const result = serve_clients(session);
    if (result) |_| try owner.drain(io) else |_| {}
    const stopped = owner.stop(io);
    try result;
    try stopped;
}

const State = struct {
    session: Session,
    select: *Select,
    busy: [peers_capacity_max]bool = @splat(false),
    active: u8 = 0,
    count: u16 = 0,
    accepting: bool = false,
    failure: ?anyerror = null,
    mutex: Io.Mutex = .init,

    fn work(self: *State, handle: multiplexer.Handle, index: u8) PeerResult {
        const io = self.session.io;
        const report = self.session.options.peer_failed;
        const address = if (report != null) handle.owner.remote_address(io, handle) else null;
        serve_peer(self.session, handle, index) catch |err| {
            if (self.fatal(err)) {
                if (err != error.Canceled) self.record_failure(err);
            } else if (report) |peer_failed| peer_failed(address, err);
            return .{ .index = index, .failure = err };
        };
        return .{ .index = index, .failure = null };
    }

    fn fatal(self: *const State, err: anyerror) bool {
        return self.session.options.connections_limit == 1 or
            seed.serve_scope(err) == .transfer;
    }

    fn record_failure(self: *State, err: anyerror) void {
        self.mutex.lockUncancelable(self.session.io);
        defer self.mutex.unlock(self.session.io);
        if (self.failure == null) self.failure = err;
    }

    fn run(self: *State) !void {
        while (true) {
            const limit = self.session.options.connections_limit;
            if ((limit == 0 or self.count < limit) and
                self.active < self.session.peers_active_max and !self.accepting)
            {
                try self.start(.accepted, accept, .{self.session});
                self.accepting = true;
            }
            if (self.active == 0 and !self.accepting) return;
            switch (try self.select.await()) {
                .accepted => |result| {
                    self.accepting = false;
                    const handle = result catch |err| {
                        if (err == error.Timeout and limit == 0) return;
                        return err;
                    };
                    try self.admit(handle);
                },
                .peer => |result| {
                    self.busy[result.index] = false;
                    self.active -= 1;
                    if (result.failure) |err| if (self.fatal(err)) return err;
                },
            }
        }
    }

    fn admit(self: *State, handle: multiplexer.Handle) !void {
        var started = false;
        defer if (!started) handle.owner.release(handle, self.session.io);
        var free: ?u8 = null;
        for (self.busy[0..self.session.peers_active_max], 0..) |busy, index| {
            if (!busy) {
                free = @intCast(index);
                break;
            }
        }
        const index = free orelse return error.ConnectionCapacityExceeded;
        try self.start(.peer, State.work, .{ self, handle, index });
        started = true;
        self.busy[index] = true;
        self.active += 1;
        if (self.session.options.connections_limit != 0) self.count += 1;
    }

    fn start(
        self: *State,
        comptime tag: std.meta.Tag(Completion),
        comptime function: anytype,
        args: std.meta.ArgsTuple(@TypeOf(function)),
    ) !void {
        while (true) {
            try utp.check_deadline(self.session.io, self.session.finish_us);
            self.select.concurrent(tag, function, args) catch |err| {
                if (err != error.ConcurrencyUnavailable) return err;
                try self.session.io.sleep(.fromMilliseconds(1), .awake);
                continue;
            };
            return;
        }
    }

    fn cleanup(self: *State) void {
        while (self.select.cancel()) |completion| {
            switch (completion) {
                .accepted => |result| {
                    if (result) |handle| handle.owner.release(handle, self.session.io) else |_| {}
                },
                .peer => {},
            }
        }
    }
};

fn serve_clients(session: Session) !void {
    var completions: [peers_capacity_max + 1]Completion = undefined;
    var select = Select.init(session.io, &completions);
    var state: State = .{ .session = session, .select = &select };
    const result = state.run();
    state.cleanup();
    if (state.failure) |failure| return failure;
    result catch |err| {
        if (err == error.Timeout and session.options.connections_limit == 0) return;
        return err;
    };
}

fn accept(session: Session) !multiplexer.Handle {
    return session.workspace.multiplexer.accept(session.io, session.finish_us);
}

fn serve_peer(session: Session, handle: multiplexer.Handle, index: u8) !void {
    var transport = utp.Stream.from_multiplexer(session.io, handle, .{
        .close_on_eof = true,
        .timeout_ms = session.options.timeout_ms,
        .finish_us = session.finish_us,
    }, session.transport(index)) catch |err| {
        handle.owner.release(handle, session.io);
        return err;
    };
    defer transport.deinit();
    try serve_transport(session, &transport, index);
}

fn serve_transport(session: Session, transport: *utp.Stream, index: u8) !void {
    const workspace = session.peer(index);
    defer workspace.encryption.clear();
    var prefix: ?[handshake.prefix_bytes_len]u8 = null;
    var encryption: ?*mse.duplex.Duplex = null;
    if (session.options.encryption.in_policy != .disabled) {
        const incoming = try tcp_peer.accept_incoming_utp(session.io, transport, .{
            .settings = session.options.encryption,
            .info_hashes = &.{session.torrent.info_hash},
            .state = &workspace.encryption,
            .timeout = .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, session.finish_us) * 1000),
            } },
        });
        prefix = incoming.prefix;
        encryption = incoming.encryption;
    }
    try seed.serve_connection(.{
        .utp = transport,
        .handshake_prefix = prefix,
        .frame = &workspace.frame,
        .layout = session.layout,
        .encryption = encryption,
    }, .{
        .io = session.io,
        .storage = session.storage,
        .torrent = session.torrent,
        .workspace = workspace,
        .peer_id = session.peer_id,
        .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, session.finish_us) * 1000),
        },
    }, session.service);
    try transport.finish();
}

test "uTP seed: transient peers and fatal local integrity remain distinct" {
    for ([_]anyerror{
        error.ConnectionReset,    error.ConnectionClosed, error.WrongConnectionId,
        error.InvalidHandshake,   error.TooManyPackets,   error.Timeout,
        error.InfoHashMismatch,   error.EndOfStream,      error.EncryptionRequired,
        error.EncryptionDisabled, error.BufferTooSmall,   error.InvalidRequestQueue,
    }) |err| try std.testing.expectEqual(failure_scope.Scope.peer, seed.serve_scope(err));
    for ([_]anyerror{
        error.UploadIntegrityMismatch, error.AccessDenied,       error.NoSpaceLeft,
        error.HashMismatch,            error.ClockWentBackwards, error.ConcurrencyUnavailable,
    }) |err| try std.testing.expectEqual(failure_scope.Scope.transfer, seed.serve_scope(err));
}

test "uTP seed: single peer errors propagate and concurrent peer errors are isolated" {
    var state: State = .{ .session = undefined, .select = undefined };
    state.session.options = .{ .address = .{ .ip4 = .loopback(0) }, .source_path = "source" };
    try std.testing.expect(state.fatal(error.ConnectionReset));
    state.session.options.connections_limit = 2;
    try std.testing.expect(!state.fatal(error.ConnectionReset));
    try std.testing.expect(state.fatal(error.UploadIntegrityMismatch));
    state.session.options.connections_limit = 0;
    try std.testing.expect(!state.fatal(error.Timeout));
    try std.testing.expect(state.fatal(error.AccessDenied));
}

test "uTP seed: total connection capacity is refused before source open or bind" {
    var nodes: [32]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse(
        "d4:infod6:lengthi0e4:name1:x12:piece lengthi16384e6:pieces0:ee",
        .{ .nodes = &nodes, .files = &files, .path_components = &paths },
    );
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.InvalidConnectionLimit, serve(testing_io, torrent, .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "missing-source",
        .connections_limit = seed.connections_max + 1,
    }, .{ .workspace = workspace, .metadata_nodes = &nodes }));
}

test "uTP seed: persistent deadline succeeds even before an accept job can start" {
    var session: Session = undefined;
    session.io = testing_io;
    session.options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "source",
        .connections_limit = 0,
    };
    session.finish_us = 0;
    session.peers_active_max = active_connections_max;
    try serve_clients(session);
    session.options.connections_limit = 1;
    try std.testing.expectError(error.Timeout, serve_clients(session));
    session.options.connections_limit = 2;
    try std.testing.expectError(error.Timeout, serve_clients(session));
}

test "uTP seed: single source retains the absolute deadline before binding" {
    var session: Session = undefined;
    session.io = testing_io;
    session.options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "source",
        .timeout_ms = 60000,
        .connections_limit = 1,
    };
    session.finish_us = 0;
    session.peers_active_max = active_connections_max;
    try std.testing.expectError(error.Timeout, serve_single(session));
}

const ListenGate = struct {
    writer: Io.Writer = .{ .vtable = &.{ .drain = drain }, .buffer = &.{} },
    text: [128]u8 = undefined,
    text_len: usize = 0,
    ready: Io.Event = .unset,

    fn drain(writer: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const self: *ListenGate = @fieldParentPtr("writer", writer);
        if (data.len == 0) return error.WriteFailed;
        var length: usize = 0;
        for (data[0 .. data.len - 1]) |part| length += self.append(part);
        for (0..splat) |_| length += self.append(data[data.len - 1]);
        if (std.mem.indexOfScalar(u8, self.text[0..self.text_len], '\n') != null) {
            self.ready.set(testing_io);
        }
        return length;
    }

    fn append(self: *ListenGate, bytes: []const u8) usize {
        const count = @min(bytes.len, self.text.len - self.text_len);
        @memcpy(self.text[self.text_len..][0..count], bytes[0..count]);
        self.text_len += count;
        return bytes.len;
    }

    fn address(self: *ListenGate) !Io.net.IpAddress {
        try self.ready.wait(testing_io);
        const line = self.text[0..self.text_len];
        const prefix = "listening: ";
        if (!std.mem.startsWith(u8, line, prefix)) return error.TestUnexpectedResult;
        const end = std.mem.indexOfScalar(u8, line, '\n') orelse return error.TestUnexpectedResult;
        return Io.net.IpAddress.parseLiteral(line[prefix.len..end]);
    }
};

const test_downloaders_count = 8;
const test_payload_bytes = 40000;

fn test_torrent_source(payload: []const u8, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    const pieces_count = (payload.len + 16383) / 16384;
    try writer.print("d4:infod6:lengthi{d}e4:name4:data12:piece lengthi16384e6:pieces{d}:", .{
        payload.len, pieces_count * 20,
    });
    var offset: usize = 0;
    while (offset < payload.len) : (offset += 16384) {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(payload[offset..@min(offset + 16384, payload.len)], &hash, .{});
        try writer.writeAll(&hash);
    }
    try writer.writeAll("ee");
    return writer.buffered();
}

fn test_fetch(
    torrent: torrent_module.Torrent,
    address: Io.net.IpAddress,
    path: []const u8,
    workspace: *@import("utp_download.zig").Workspace,
) anyerror!void {
    try @import("utp_download.zig").fetch(testing_io, torrent, .{
        .address = address,
        .output_path = path,
        .timeout_ms = 30000,
    }, workspace);
}

test "uTP seed: a startup arena serves eight concurrent downloaders" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const payload = try allocator.alloc(u8, test_payload_bytes);
    defer allocator.free(payload);
    for (payload, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var source_bytes: [256]u8 = undefined;
    const source = try test_torrent_source(payload, &source_bytes);
    var nodes: [64]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = payload });
    var root_bytes: [files_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root_bytes);
    const root = root_bytes[0..root_len];
    var source_path: [files_module.path_bytes_max]u8 = undefined;
    var arena = try seed_peers.Arena.init(allocator, test_downloaders_count);
    defer arena.deinit(allocator);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var metadata_nodes: [64]bencode.Node = undefined;
    var gate: ListenGate = .{};
    var seeding = try io.concurrent(serve, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root}),
        .connections_limit = test_downloaders_count,
        .status = &gate.writer,
        .peers_max = test_downloaders_count,
        .peer_arena = arena,
    }, Buffers{ .workspace = workspace, .metadata_nodes = &metadata_nodes } });
    defer _ = seeding.cancel(io) catch {};
    const address = try gate.address();
    try test_run_downloaders(torrent, address, root);
    try seeding.await(io);
    try test_check_outputs(temporary.dir, payload);
}

fn test_run_downloaders(
    torrent: torrent_module.Torrent,
    address: Io.net.IpAddress,
    root: []const u8,
) !void {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const Download = @import("utp_download.zig").Workspace;
    const workspaces = try allocator.alloc(Download, test_downloaders_count);
    defer allocator.free(workspaces);
    var outputs: [test_downloaders_count][files_module.path_bytes_max]u8 = undefined;
    var futures: [test_downloaders_count]Io.Future(anyerror!void) = undefined;
    var started: usize = 0;
    defer for (futures[0..started]) |*future| {
        _ = future.cancel(io) catch {};
    };
    for (0..test_downloaders_count) |index| {
        const path = try std.fmt.bufPrint(&outputs[index], "{s}/out{d}", .{ root, index });
        futures[index] = try io.concurrent(test_fetch, .{
            torrent, address, path, &workspaces[index],
        });
        started += 1;
    }
    var failure: ?anyerror = null;
    while (started > 0) {
        started -= 1;
        futures[started].await(io) catch |err| {
            if (failure == null) failure = err;
        };
    }
    if (failure) |err| return err;
}

fn test_check_outputs(dir: Io.Dir, payload: []const u8) !void {
    const io = testing_io;
    var name: [16]u8 = undefined;
    const received = try std.testing.allocator.alloc(u8, payload.len + 1);
    defer std.testing.allocator.free(received);
    for (0..test_downloaders_count) |index| {
        const path = try std.fmt.bufPrint(&name, "out{d}", .{index});
        const bytes = try dir.readFile(io, path, received);
        try std.testing.expectEqualSlices(u8, payload, bytes);
    }
}
