const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const alerts = @import("alerts.zig");
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");
const IgnoringPeer = @import("testing/ignoring_peer.zig").Peer;
const Io = std.Io;
const Engine = engine_module.Engine;
const PeerInfo = engine_module.peer_stats.Info;

const piece_bytes_len = 16384;
const pieces_count = 8;
const content_bytes_len = piece_bytes_len * pieces_count;
const rate_bytes_s = 16384;
const poll_ms = 5;
const polls_max = 4000;
const client_name = "Zebra/9.1";
const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };

const Link = enum { btmh_of_v2, btih_of_hybrid };

const Fixture = struct {
    link: Link,
    temporary: std.testing.TmpDir,
    seeder: *Engine = undefined,
    leecher: *Engine = undefined,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    content: [content_bytes_len]u8 = undefined,
    torrent: [2048]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [128]u8 = undefined,
    magnet_len: usize = 0,
    handle: u32 = 0,
    pieces_alerted: usize = 0,

    fn init(self: *Fixture, link: Link) !void {
        self.* = .{ .link = link, .temporary = std.testing.tmpDir(.{}) };
        errdefer self.temporary.cleanup();
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% (index >> 9));
        try self.encode();
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = &self.content });
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        self.seeder = try open_engine();
        errdefer close_engine(self.seeder);
        self.leecher = try open_engine();
    }

    fn deinit(self: *Fixture) void {
        close_engine(self.leecher);
        close_engine(self.seeder);
        self.temporary.cleanup();
    }

    fn encode(self: *Fixture) !void {
        var layer: [pieces_count][32]u8 = undefined;
        var pieces: [pieces_count][20]u8 = undefined;
        for (&layer, &pieces, 0..) |*leaf, *piece, index| {
            const bytes = self.content[index * piece_bytes_len ..][0..piece_bytes_len];
            std.crypto.hash.sha2.Sha256.hash(bytes, leaf, .{});
            std.crypto.hash.Sha1.hash(bytes, piece, .{});
        }
        var root: [pieces_count][32]u8 = layer;
        var width: usize = pieces_count;
        while (width > 1) : (width /= 2) for (0..width / 2) |index| {
            root[index] = merkle.parent(root[index * 2], root[index * 2 + 1]);
        };
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.print("d4:infod9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:", .{
            content_bytes_len,
        });
        try writer.writeAll(&root[0]);
        try writer.writeAll("eee");
        const hybrid = self.link == .btih_of_hybrid;
        if (hybrid) try writer.print("6:lengthi{d}e", .{content_bytes_len});
        try writer.print("12:meta versioni2e4:name1:a12:piece lengthi{d}e", .{piece_bytes_len});
        if (hybrid) {
            try writer.print("6:pieces{d}:", .{pieces_count * 20});
            try writer.writeAll(std.mem.asBytes(&pieces));
        }
        try writer.writeAll("e");
        try self.encode_magnet(writer.buffered()["d4:info".len..]);
        try writer.writeAll("12:piece layersd32:");
        try writer.writeAll(&root[0]);
        try writer.print("{d}:", .{pieces_count * 32});
        try writer.writeAll(std.mem.asBytes(&layer));
        try writer.writeAll("ee");
        self.torrent_len = writer.end;
    }

    fn encode_magnet(self: *Fixture, info: []const u8) !void {
        var writer: Io.Writer = .fixed(&self.magnet);
        switch (self.link) {
            .btmh_of_v2 => {
                var hash: [32]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
                try writer.print("magnet:?xt=urn:btmh:1220{s}", .{
                    std.fmt.bytesToHex(hash, .lower),
                });
            },
            .btih_of_hybrid => {
                var hash: [20]u8 = undefined;
                std.crypto.hash.Sha1.hash(info, &hash, .{});
                try writer.print("magnet:?xt=urn:btih:{s}", .{std.fmt.bytesToHex(hash, .lower)});
            },
        }
        self.magnet_len = writer.end;
    }

    fn start_seed(self: *Fixture) !Io.net.IpAddress {
        const listener = try self.seeder.listen_tcp(loopback);
        _ = try self.seeder.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = self.root[0..self.root_len],
            .announce_trackers = false,
        });
        return listener.address.?;
    }

    fn start_download(self: *Fixture) !void {
        var path: [engine_module.path_bytes_max]u8 = undefined;
        self.handle = try self.leecher.start(.{
            .magnet = self.magnet[0..self.magnet_len],
            .torrent = if (self.link == .btmh_of_v2) self.torrent[0..self.torrent_len] else null,
            .output_path = try std.fmt.bufPrint(&path, "{s}/output", .{
                self.root[0..self.root_len],
            }),
            .keep_discovering = true,
            .dynamic_selection = true,
            .seed_after_download = .{},
            .transport_fallback = true,
            .timeout_ms = 60_000,
        });
        try self.limit(rate_bytes_s);
    }

    fn limit(self: *Fixture, bytes_s: i32) !void {
        _ = try self.leecher.set_rate_limits(self.handle, .{ .download_limit_bytes_s = bytes_s });
    }

    fn step(self: *Fixture) !void {
        self.leecher.tick();
        var output: [64]alerts.Alert = undefined;
        for ((try self.leecher.pop_alerts(&output)).alerts) |alert| {
            if (alert.handle == self.handle and alert.kind == .piece_finished)
                self.pieces_alerted += 1;
        }
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }

    fn wait_downloaded(self: *Fixture, bytes_min: u64) !u64 {
        var output: [8]PeerInfo = undefined;
        for (0..polls_max) |_| {
            for (try self.leecher.peer_info(self.handle, &output)) |*peer| {
                if (peer.downloaded_bytes >= bytes_min) return peer.downloaded_bytes;
            }
            try self.step();
        }
        return error.NoPeers;
    }

    fn wait_alone(self: *Fixture) !void {
        var output: [8]PeerInfo = undefined;
        for (0..polls_max) |_| {
            if ((try self.leecher.peer_info(self.handle, &output)).len == 0) return;
            try self.step();
        }
        return error.Timeout;
    }

    fn wait_complete(self: *Fixture) !void {
        for (0..polls_max) |_| {
            const status = try self.leecher.torrent_status(self.handle);
            if (status.pieces_verified == pieces_count) return;
            try self.step();
        }
        return error.Timeout;
    }
};

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

test "engine magnet options: a v2 or hybrid download lists its peers and reports its pieces" {
    for (std.enums.values(Link)) |link| {
        var fixture: Fixture = undefined;
        try fixture.init(link);
        defer fixture.deinit();
        var settings = fixture.leecher.network;
        settings.alert_mask = alerts.mask_all;
        try fixture.leecher.apply_settings(settings);
        const source = try fixture.start_seed();
        try fixture.start_download();
        _ = try fixture.leecher.connect_peer(fixture.handle, source);
        const first = try fixture.wait_downloaded(1);
        try std.testing.expect(try fixture.wait_downloaded(first + 1) > first);
        _ = try fixture.leecher.pause(fixture.handle);
        var output: [8]PeerInfo = undefined;
        const paused = try fixture.leecher.peer_info(fixture.handle, &output);
        try std.testing.expectEqual(@as(usize, 0), paused.len);
        try fixture.limit(-1);
        _ = try fixture.leecher.request_resume(fixture.handle);
        _ = try fixture.leecher.connect_peer(fixture.handle, source);
        try fixture.wait_complete();
        try fixture.seeder.close();
        try fixture.wait_alone();
        try fixture.step();
        try std.testing.expectEqual(@as(usize, pieces_count), fixture.pieces_alerted);
    }
}

test "engine magnet options: a v2 or hybrid download announces the session client version" {
    for (std.enums.values(Link)) |link| {
        var fixture: Fixture = undefined;
        try fixture.init(link);
        defer fixture.deinit();
        var settings = fixture.leecher.network;
        try settings.identity.set_client_version(client_name);
        try fixture.leecher.apply_settings(settings);
        const source = try fixture.start_seed();
        try fixture.start_download();
        _ = try fixture.leecher.connect_peer(fixture.handle, source);
        _ = try fixture.wait_downloaded(piece_bytes_len);
        var output: [8]PeerInfo = undefined;
        const peers = try fixture.seeder.peer_info(1, &output);
        try std.testing.expectEqual(@as(usize, 1), peers.len);
        try std.testing.expectEqualStrings(client_name, peers[0].client_name());
    }
}

test "engine magnet options: a v2 or hybrid download dials uTP with the session tuning" {
    for (std.enums.values(Link)) |link| {
        var fixture: Fixture = undefined;
        try fixture.init(link);
        defer fixture.deinit();
        var settings = fixture.leecher.network;
        settings.utp.utp_connect_timeout_ms = 100;
        try fixture.leecher.apply_settings(settings);
        var peer: IgnoringPeer = .{};
        try peer.open(testing_io);
        defer peer.close(testing_io);
        const source = try fixture.start_seed();
        try fixture.start_download();
        _ = try fixture.leecher.connect_peer(fixture.handle, source);
        _ = try fixture.wait_downloaded(1);
        _ = try fixture.leecher.connect_peer(fixture.handle, peer.address);
        const gap_ms = try peer.repeat_gap_ms(testing_io);
        try std.testing.expect(gap_ms >= 50 and gap_ms < 800);
    }
}
