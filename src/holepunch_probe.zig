const std = @import("std");
const bencode = @import("bencode.zig");
const holepunch = @import("peer/holepunch/root.zig");
const wire = holepunch.message;
const Driver = holepunch.Driver;
const Action = holepunch.driver.Action;
const Endpoint = wire.Endpoint;
const Io = std.Io;
const tcp = @import("net/tcp.zig");
const tcp_deadline = @import("net/tcp_deadline.zig");
const utp_mux = @import("net/utp/multiplexer.zig");
const utp_stream = @import("net/utp/stream.zig");
const peer_handshake = @import("peer/handshake.zig");
const peer_wire = @import("peer/message.zig");
const in_place = @import("io/in_place.zig");
const holepunch_transport = holepunch.transport;
const engine_module = @import("session/engine.zig");

const relay_peer_id: u64 = 10;
const relay_extension_id_source = "d1:md12:ut_holepunchi4eee";
const absent_port: u16 = 1;
const frames_count = 3;

var driver: Driver = undefined;
var multiplexer: utp_mux.Multiplexer = undefined;
var transport_workspace: utp_stream.Workspace = undefined;
var relay_workspace: utp_stream.Workspace = undefined;
var torrent_bytes: [torrent_bytes_max]u8 = undefined;

const torrent_bytes_max = 65536;
const target_local_id: u8 = 7;
const relay_poll_ms = 10;
const relay_polls_max = 3000;

const relay_local_id: u8 = 4;
const relay_peer_id_bytes = "-ZT0001-utprelay0000".*;
const target_wait_ms: u32 = 20000;
const layout_unused: peer_wire.Layout = .{
    .piece_count = 0,
    .piece_length_bytes = 1,
    .last_piece_length_bytes = 0,
};

pub fn main(init: std.process.Init) u8 {
    execute(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var output = Io.File.stderr().writer(init.io, &buffer);
        output.interface.print(
            "{{\"verdict\":\"failed\",\"error\":\"{s}\"}}\n",
            .{@errorName(err)},
        ) catch return 1;
        output.interface.flush() catch return 1;
        return 1;
    };
    return 0;
}

fn execute(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "utp-target")) return utp_target(init.io);
    if (args.len == 4 and std.mem.eql(u8, args[1], "engine-relay"))
        return engine_relay(init.io, args[2], args[3]);
    if (args.len == 4 and std.mem.eql(u8, args[1], "zig-target")) {
        var info_hash: [20]u8 = undefined;
        if ((try std.fmt.hexToBytes(&info_hash, args[3])).len != 20)
            return error.InvalidInfohash;
        return zig_target(init.io, try parse_port(args[2]), info_hash);
    }
    if (args.len != 3) return error.ExpectedInitiatorPortTargetPort;
    const initiator_port = try parse_port(args[1]);
    const target_port = try parse_port(args[2]);
    if (initiator_port == target_port) return error.DistinctPortsRequired;
    const relay_endpoint = loopback(6883);
    driver.init(.{ .self_endpoints = &.{} });
    try driver.on_peer_connected(relay_peer_id, relay_endpoint);
    var nodes: [16]bencode.Node = undefined;
    const relay_id = try wire.parse_handshake_id(relay_extension_id_source, &nodes);
    try driver.on_extension_handshake(relay_peer_id, relay_id);
    const flags = wire.pex_flag_utp | wire.pex_flag_holepunch;
    const endpoints = [frames_count]Endpoint{
        loopback(target_port),
        loopback(absent_port),
        loopback(initiator_port),
    };
    for (endpoints) |endpoint| {
        try driver.on_pex_peer(relay_peer_id, endpoint, flags);
        _ = try driver.on_connect_failed(endpoint, 10);
    }
    var sink: [frames_count + 1]Action = undefined;
    const actions = driver.poll(&sink);
    if (actions.len != frames_count) return error.UnexpectedRendezvousCount;
    try write_frames(init.io, actions);
}

fn write_frames(io: Io, actions: []const Action) !void {
    var buffer: [1024]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    for (actions) |action| {
        var frame: [wire.frame_bytes_max]u8 = undefined;
        const bytes = try action.encode_frame(&frame);
        try output.interface.print("{x}\n", .{bytes});
    }
    try output.interface.flush();
}

fn parse_port(text: []const u8) !u16 {
    const port = try std.fmt.parseInt(u16, text, 10);
    if (port <= absent_port) return error.InvalidPort;
    return port;
}

fn loopback(port: u16) Endpoint {
    return .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = port } };
}

fn timeout_ms(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn utp_target(io: Io) !void {
    var server = try loopback(0).listen(io, .{});
    defer server.deinit(io);
    in_place.assign_defaults(utp_mux.Multiplexer, &multiplexer);
    const finish_us = try utp_stream.execution_finish(io, target_wait_ms * 2);
    try multiplexer.start(io, .{ .address = loopback(0), .finish_us = finish_us });
    defer multiplexer.stop(io) catch {};
    const initiator = try multiplexer.address(io);
    var buffer: [256]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print("{{\"event\":\"listening\",\"relay_port\":{d},", .{
        server.socket.address.getPort(),
    });
    try output.interface.print("\"initiator_port\":{d}}}\n", .{initiator.getPort()});
    try output.interface.flush();
    const stream = try tcp_deadline.accept(io, &server, timeout_ms(target_wait_ms));
    defer stream.close(io);
    var frame: [peer_wire.extension_bytes_max + 6]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = stream, .timeout = timeout_ms(target_wait_ms) },
        .frame = &frame,
        .layout = layout_unused,
    };
    const info_hash = try relay_handshake(channel);
    const target_id = try await_holepunch_id(channel);
    var connect: [wire.frame_bytes_max]u8 = undefined;
    try channel.write_all(try wire.encode_frame(.{
        .extension_id = target_id,
        .message = .{ .kind = .connect, .endpoint = loopback(initiator.getPort()) },
    }, &connect));
    const remote = try accept_target(io, info_hash);
    try output.interface.print(
        "{{\"event\":\"utp_target_handshake\",\"libtorrent_port\":{d}}}\n",
        .{remote.getPort()},
    );
    try output.interface.print("{{\"verdict\":\"passed\"}}\n", .{});
    try output.interface.flush();
}

fn relay_handshake(channel: tcp.Channel) ![20]u8 {
    var bytes: [peer_handshake.handshake_bytes_len]u8 = undefined;
    try channel.read_all(&bytes);
    const info_hash = bytes[28..48].*;
    const remote = try peer_handshake.decode_handshake(&bytes, .{ .info_hash = info_hash });
    if (!peer_handshake.supports_extensions(remote.handshake.reserved))
        return error.ExtensionsUnsupported;
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    try channel.write_all(try peer_handshake.encode_handshake(.{
        .reserved = reserved,
        .info_hash = info_hash,
        .peer_id = relay_peer_id_bytes,
    }, &bytes));
    try channel.send(.{ .extended = .{ .id = 0, .payload = relay_extension_id_source } });
    return info_hash;
}

fn await_holepunch_id(channel: tcp.Channel) !u8 {
    for (0..64) |_| {
        const bytes = try channel.receive_frame();
        if (bytes.len < 6 or bytes[4] != wire.extended_message_id or bytes[5] != 0) continue;
        var nodes: [512]bencode.Node = undefined;
        const id = try wire.parse_handshake_id(bytes[6..], &nodes) orelse
            return error.HolepunchUnsupported;
        if (id == 0) return error.HolepunchUnsupported;
        return id;
    }
    return error.MissingExtensionHandshake;
}

fn accept_target(io: Io, info_hash: [20]u8) !Endpoint {
    const finish_us = try utp_stream.execution_finish(io, target_wait_ms);
    const handle = try multiplexer.accept(io, finish_us);
    var stream = try utp_stream.Stream.from_multiplexer(io, handle, .{
        .timeout_ms = target_wait_ms,
        .finish_us = finish_us,
    }, &transport_workspace);
    defer stream.deinit();
    var bytes: [peer_handshake.handshake_bytes_len]u8 = undefined;
    try stream.read_all_until(&bytes, finish_us);
    _ = try peer_handshake.decode_handshake(&bytes, .{ .info_hash = info_hash });
    return stream.address;
}

fn engine_relay(io: Io, torrent_path: []const u8, content_path: []const u8) !void {
    const torrent = try Io.Dir.cwd().readFile(io, torrent_path, &torrent_bytes);
    const engine = try std.heap.page_allocator.create(engine_module.Engine);
    defer std.heap.page_allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .network_autostart = false });
    defer engine.deinit();
    const handle = try engine.start_seed(.{
        .torrent = torrent,
        .source_path = content_path,
        .transport = .utp,
        .address = loopback(0),
        .announce_trackers = false,
        .peer_timeout_ms = 60000,
    });
    const address = try wait_relay_listening(engine, handle);
    var buffer: [256]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"event\":\"listening\",\"port\":{d}}}\n",
        .{address.getPort()},
    );
    try output.interface.flush();
    try await_stdin_closed(io);
    const snapshot = try engine.snapshot(handle);
    if (snapshot.state == .failed) return error.RelaySeedFailed;
    try output.interface.print(
        "{{\"verdict\":\"passed\",\"uploaded_bytes\":{d}}}\n",
        .{snapshot.network.uploaded_bytes},
    );
    try output.interface.flush();
    try engine.remove(handle);
}

fn wait_relay_listening(engine: *engine_module.Engine, handle: u32) !Io.net.IpAddress {
    for (0..relay_polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.RelaySeedFailed;
        if (snapshot.network.listening) {
            if (snapshot.network.bound_address) |address| return address;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(relay_poll_ms), .awake);
    }
    return error.Timeout;
}

fn await_stdin_closed(io: Io) !void {
    var buffer: [64]u8 = undefined;
    var input = Io.File.stdin().reader(io, &buffer);
    while (true) {
        _ = input.interface.takeByte() catch |err| switch (err) {
            error.EndOfStream => return,
            else => return err,
        };
    }
}

fn zig_target(io: Io, relay_port: u16, info_hash: [20]u8) !void {
    in_place.assign_defaults(utp_mux.Multiplexer, &multiplexer);
    const finish_us = try utp_stream.execution_finish(io, target_wait_ms * 2);
    try multiplexer.start(io, .{
        .address = loopback(0),
        .finish_us = finish_us,
        .inbound_filter = .solicited_only,
    });
    defer multiplexer.stop(io) catch {};
    const local = try multiplexer.address(io);
    var buffer: [512]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"event\":\"listening\",\"port\":{d}}}\n",
        .{local.getPort()},
    );
    try output.interface.flush();
    var relay = try holepunch_transport.dial(io, &multiplexer, .{
        .endpoint = loopback(relay_port),
        .finish_us = finish_us,
        .timeout_ms = target_wait_ms,
    }, &relay_workspace);
    defer relay.deinit();
    var frame: [peer_wire.extension_bytes_max + 6]u8 = undefined;
    const channel: tcp.Channel = .{
        .utp = &relay,
        .utp_timeout = timeout_ms(target_wait_ms),
        .frame = &frame,
        .layout = layout_unused,
    };
    try target_handshake(channel, info_hash, local.getPort());
    driver.init(.{ .accept_unsolicited_connect = true, .self_endpoints = &.{} });
    try driver.on_peer_connected(relay_peer_id, loopback(relay_port));
    const dial = try await_connect(io, channel);
    const initiator = try punch(io, dial, info_hash);
    try output.interface.print(
        "{{\"event\":\"zig_target_holepunched\",\"initiator_port\":{d}}}\n" ++
            "{{\"verdict\":\"passed\",\"initiator_port\":{d}}}\n",
        .{ initiator.getPort(), initiator.getPort() },
    );
    try output.interface.flush();
}

fn target_handshake(channel: tcp.Channel, info_hash: [20]u8, port: u16) !void {
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    _ = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .info_hash = info_hash,
        .peer_id = "-ZT0001-zigtarget000".*,
    });
    var hello: [96]u8 = undefined;
    const payload = try std.fmt.bufPrint(
        &hello,
        "d1:md12:ut_holepunchi{d}ee1:pi{d}ee",
        .{ target_local_id, port },
    );
    try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
}

fn await_connect(io: Io, channel: tcp.Channel) !Action.Dial {
    for (0..1024) |_| {
        const bytes = try channel.receive_frame();
        if (bytes.len < 6 or bytes[4] != wire.extended_message_id) continue;
        if (bytes[5] == 0) {
            var nodes: [512]bencode.Node = undefined;
            const id = try wire.parse_handshake_id(bytes[6..], &nodes);
            try driver.on_extension_handshake(relay_peer_id, id);
            continue;
        }
        if (bytes[5] != target_local_id) continue;
        const now_ms = try holepunch_transport.awake_now_ms(io);
        try driver.on_extension_message(relay_peer_id, bytes[6..], now_ms);
        var sink: [4]Action = undefined;
        for (driver.poll(&sink)) |action| {
            if (action == .dial and action.dial.role == .target) return action.dial;
        }
        return error.ExpectedTargetDial;
    }
    return error.MissingHolepunchConnect;
}

fn punch(io: Io, dial: Action.Dial, info_hash: [20]u8) !Endpoint {
    const plan = try holepunch_transport.plan(dial, try holepunch_transport.awake_now_us(io));
    var stream = try holepunch_transport.dial(io, &multiplexer, plan, &transport_workspace);
    defer stream.deinit();
    var frame: [peer_wire.extension_bytes_max + 6]u8 = undefined;
    const channel: tcp.Channel = .{
        .utp = &stream,
        .utp_timeout = timeout_ms(target_wait_ms),
        .frame = &frame,
        .layout = layout_unused,
    };
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    _ = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .info_hash = info_hash,
        .peer_id = "-ZT0001-zigtarget001".*,
    });
    driver.on_dial_finished(dial.endpoint);
    return stream.address;
}
