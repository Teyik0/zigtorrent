const std = @import("std");
const Io = std.Io;
const dns = @import("../net/dns.zig");
const dns_srv = @import("../net/dns_srv.zig");

pub const Name = dns.Name;
pub const port: u16 = 5353;
pub const group_ip4: [4]u8 = .{ 224, 0, 0, 251 };
pub const group_ip6: [16]u8 = .{ 0xff, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xfb };
pub const service_name = "_bittorrent._tcp.local";
pub const bytes_max = 1400;
pub const hashes_max = 16;
pub const addresses_max = 4;
pub const names_max = 64;
pub const ttl_shared_s: u32 = 4500;
pub const ttl_unique_s: u32 = 120;
pub const Family = enum { ip4, ip6 };
const cache_flush: u16 = 0x8000;
const unicast_question: u16 = 0x8000;
const any_type: u16 = 255;
const hex_len = 40;

pub fn destination(family: Family) Io.net.IpAddress {
    return switch (family) {
        .ip4 => .{ .ip4 = .{ .bytes = group_ip4, .port = port } },
        .ip6 => .{ .ip6 = .{ .bytes = group_ip6, .port = port } },
    };
}

const Builder = struct {
    name: Name = .{},

    fn text(self: *Builder, value: []const u8) void {
        std.debug.assert(@as(usize, self.name.length) + value.len <= dns.name_bytes_max);
        for (value, 0..) |byte, index| {
            self.name.bytes[self.name.length + index] = std.ascii.toLower(byte);
        }
        self.name.length += @intCast(value.len);
    }

    fn hex(self: *Builder, value: [20]u8) void {
        const digits = std.fmt.bytesToHex(value, .lower);
        self.text(&digits);
    }
};

pub fn instance_name(peer_id: [20]u8) Name {
    var builder: Builder = .{};
    builder.hex(peer_id);
    builder.text("." ++ service_name);
    return builder.name;
}

pub fn subtype_name(info_hash: [20]u8) Name {
    var builder: Builder = .{};
    builder.text("_");
    builder.hex(info_hash);
    builder.text("._sub." ++ service_name);
    return builder.name;
}

pub fn legacy_name(info_hash: [20]u8) Name {
    var builder: Builder = .{};
    builder.text("_bittorrent-");
    builder.hex(info_hash);
    builder.text("._tcp.local");
    return builder.name;
}

fn service() Name {
    var builder: Builder = .{};
    builder.text(service_name);
    return builder.name;
}

const Encoder = struct {
    buffer: []u8,
    end: usize = 0,
    offsets: [names_max]u16 = undefined,
    offsets_len: u8 = 0,

    fn bytes(self: *Encoder, data: []const u8) !void {
        if (self.buffer.len - self.end < data.len) return error.BufferTooSmall;
        @memcpy(self.buffer[self.end..][0..data.len], data);
        self.end += data.len;
    }

    fn int(self: *Encoder, comptime T: type, value: T) !void {
        var data: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &data, value, .big);
        try self.bytes(&data);
    }

    fn name(self: *Encoder, value: *const Name) !void {
        var pending: [dns_srv.labels_max]u16 = undefined;
        var pending_len: usize = 0;
        var rest = value.slice();
        while (rest.len != 0) {
            if (self.find(rest)) |offset| {
                try self.int(u16, 0xc000 | offset);
                self.commit(pending[0..pending_len]);
                return;
            }
            const dot = std.mem.indexOfScalar(u8, rest, '.') orelse rest.len;
            if (self.end <= 0x3fff) {
                pending[pending_len] = @intCast(self.end);
                pending_len += 1;
            }
            try self.int(u8, @intCast(dot));
            try self.bytes(rest[0..dot]);
            rest = if (dot == rest.len) rest[dot..] else rest[dot + 1 ..];
        }
        try self.int(u8, 0);
        self.commit(pending[0..pending_len]);
    }

    fn find(self: *const Encoder, suffix: []const u8) ?u16 {
        for (self.offsets[0..self.offsets_len]) |offset| {
            const written = self.buffer[0..self.end];
            const decoded = dns_srv.read_name(written, offset, .any) catch continue;
            if (std.ascii.eqlIgnoreCase(decoded.name.slice(), suffix)) return offset;
        }
        return null;
    }

    fn commit(self: *Encoder, pending: []const u16) void {
        for (pending) |offset| {
            if (self.offsets_len == names_max) return;
            self.offsets[self.offsets_len] = offset;
            self.offsets_len += 1;
        }
    }

    fn header(self: *Encoder, flags: u16, questions: u16, answers: u16) !void {
        try self.int(u16, 0);
        try self.int(u16, flags);
        try self.int(u16, questions);
        try self.int(u16, answers);
        try self.int(u32, 0);
    }

    fn record_start(self: *Encoder, owner: *const Name, kind: u16, class: u16, ttl: u32) !usize {
        try self.name(owner);
        try self.int(u16, kind);
        try self.int(u16, class);
        try self.int(u32, ttl);
        try self.int(u16, 0);
        return self.end;
    }

    fn record_finish(self: *Encoder, data_start: usize) void {
        const length: u16 = @intCast(self.end - data_start);
        std.mem.writeInt(u16, self.buffer[data_start - 2 ..][0..2], length, .big);
    }
};

pub const Browse = struct {
    info_hash: [20]u8,
    unicast_response: bool = false,
    legacy: bool = false,
};

pub fn encode_browse(value: Browse, output: []u8) ![]const u8 {
    var encoder: Encoder = .{ .buffer = output[0..@min(output.len, bytes_max)] };
    try encoder.header(0, if (value.legacy) 2 else 1, 0);
    const class = dns_srv.class_in | if (value.unicast_response) unicast_question else 0;
    const subtype = subtype_name(value.info_hash);
    try encoder.name(&subtype);
    try encoder.int(u16, dns_srv.ptr_type);
    try encoder.int(u16, class);
    if (value.legacy) {
        const legacy = legacy_name(value.info_hash);
        try encoder.name(&legacy);
        try encoder.int(u16, dns_srv.ptr_type);
        try encoder.int(u16, class);
    }
    return output[0..encoder.end];
}

pub const Announcement = struct {
    peer_id: [20]u8,
    info_hashes: []const [20]u8,
    host: []const u8,
    port: u16,
    addresses: []const Io.net.IpAddress,
    goodbye: bool = false,
};

pub fn encode_announcement(value: Announcement, output: []u8) ![]const u8 {
    if (value.info_hashes.len == 0 or value.info_hashes.len > hashes_max)
        return error.InvalidZeroconfHashes;
    if (value.addresses.len > addresses_max) return error.InvalidZeroconfAddresses;
    if (value.port == 0) return error.InvalidPort;
    const host = Name.init(value.host) catch return error.InvalidZeroconfHost;
    if (!std.mem.endsWith(u8, host.slice(), ".local")) return error.InvalidZeroconfHost;
    var encoder: Encoder = .{ .buffer = output[0..@min(output.len, bytes_max)] };
    const answers = value.info_hashes.len + 3 + value.addresses.len;
    try encoder.header(0x8400, 0, @intCast(answers));
    const shared_ttl: u32 = if (value.goodbye) 0 else ttl_shared_s;
    const unique_ttl: u32 = if (value.goodbye) 0 else ttl_unique_s;
    const instance = instance_name(value.peer_id);
    const unique_class = dns_srv.class_in | cache_flush;
    for (value.info_hashes) |info_hash| {
        const subtype = subtype_name(info_hash);
        try pointer(&encoder, &subtype, &instance, shared_ttl);
    }
    const parent = service();
    try pointer(&encoder, &parent, &instance, shared_ttl);
    const srv = try encoder.record_start(&instance, dns_srv.srv_type, unique_class, unique_ttl);
    try encoder.int(u32, 0);
    try encoder.int(u16, value.port);
    try encoder.name(&host);
    encoder.record_finish(srv);
    const txt = try encoder.record_start(&instance, dns_srv.txt_type, unique_class, unique_ttl);
    try encoder.int(u8, 0);
    encoder.record_finish(txt);
    for (value.addresses) |address| try address_record(&encoder, &host, address, unique_ttl);
    return output[0..encoder.end];
}

fn pointer(encoder: *Encoder, owner: *const Name, target: *const Name, ttl: u32) !void {
    const start = try encoder.record_start(owner, dns_srv.ptr_type, dns_srv.class_in, ttl);
    try encoder.name(target);
    encoder.record_finish(start);
}

fn address_record(
    encoder: *Encoder,
    host: *const Name,
    address: Io.net.IpAddress,
    ttl: u32,
) !void {
    const class = dns_srv.class_in | cache_flush;
    switch (address) {
        .ip4 => |ip4| {
            const start = try encoder.record_start(host, dns_srv.a_type, class, ttl);
            try encoder.bytes(&ip4.bytes);
            encoder.record_finish(start);
        },
        .ip6 => |ip6| {
            const start = try encoder.record_start(host, dns_srv.aaaa_type, class, ttl);
            try encoder.bytes(&ip6.bytes);
            encoder.record_finish(start);
        },
    }
}

pub const Match = struct { info_hash_index: ?u8, unicast_response: bool };

pub fn decode_query(packet: []const u8, info_hashes: []const [20]u8) !?Match {
    if (info_hashes.len > hashes_max) return error.InvalidZeroconfHashes;
    const header = try dns_srv.read_header(packet);
    if (header.flags & 0xf800 != 0) return error.NotZeroconfQuery;
    if (header.questions > dns_srv.questions_max) return error.TooManyRecords;
    const parent = service();
    var position: usize = 12;
    for (0..header.questions) |_| {
        const question = try dns_srv.read_question(packet, position, .any);
        position = question.end;
        if (question.kind != dns_srv.ptr_type and question.kind != any_type) continue;
        if (question.class & dns_srv.class_mask != dns_srv.class_in) continue;
        const unicast = question.class & unicast_question != 0;
        if (question.name.eql(&parent)) {
            return .{ .info_hash_index = null, .unicast_response = unicast };
        }
        for (info_hashes, 0..) |info_hash, index| {
            const subtype = subtype_name(info_hash);
            if (!question.name.eql(&subtype)) continue;
            return .{ .info_hash_index = @intCast(index), .unicast_response = unicast };
        }
    }
    return null;
}

pub const Peer = struct {
    instance: Name,
    peer_id: ?[20]u8,
    legacy: bool,
    goodbye: bool,
    port: u16 = 0,
    host: Name = .{},
    addresses: [addresses_max]Io.net.IpAddress = undefined,
    addresses_len: u8 = 0,
    addresses_truncated: bool = false,

    pub fn address_slice(self: *const Peer) []const Io.net.IpAddress {
        return self.addresses[0..self.addresses_len];
    }

    pub fn resolved(self: *const Peer) bool {
        return self.port != 0 and self.addresses_len != 0;
    }
};

pub const DecodeOptions = struct {
    info_hash: [20]u8,
    interface_index: u32 = 0,
};

pub fn decode_response(packet: []const u8, options: DecodeOptions, peers: []Peer) ![]Peer {
    const header = try dns_srv.read_header(packet);
    if (header.flags & 0xf800 != 0x8000) return error.NotZeroconfResponse;
    if (header.flags & 15 != 0) return error.ZeroconfResponseRejected;
    const start = try dns_srv.skip_questions(packet, header, .any);
    const count = try collect_instances(packet, start, options.info_hash, peers);
    const found = peers[0..count];
    try attach_services(packet, start, found);
    try attach_addresses(packet, start, found, options.interface_index);
    return found;
}

fn collect_instances(
    packet: []const u8,
    start: usize,
    info_hash: [20]u8,
    peers: []Peer,
) !usize {
    const subtype = subtype_name(info_hash);
    const legacy = legacy_name(info_hash);
    var walker = try dns_srv.Walker.init(packet, start, .any);
    var count: usize = 0;
    while (try walker.next()) |record| {
        if (record.kind != dns_srv.ptr_type) continue;
        if (record.class & dns_srv.class_mask != dns_srv.class_in) continue;
        const owner = try record.owner_name(packet, .any);
        const is_legacy = owner.eql(&legacy);
        if (!is_legacy and !owner.eql(&subtype)) continue;
        const target = try dns_srv.read_name(packet, record.data, .any);
        if (target.end != @as(usize, record.data) + record.length) return error.InvalidRecord;
        const parent = if (is_legacy) legacy.slice() else service_name;
        const label = instance_label(target.name.slice(), parent) orelse
            return error.InvalidZeroconfInstance;
        if (find_peer(peers[0..count], &target.name)) |existing| {
            existing.goodbye = record.ttl_s == 0;
            continue;
        }
        if (count == peers.len) return error.BufferTooSmall;
        peers[count] = .{
            .instance = target.name,
            .peer_id = peer_id_from_label(label),
            .legacy = is_legacy,
            .goodbye = record.ttl_s == 0,
        };
        count += 1;
    }
    return count;
}

fn instance_label(instance: []const u8, parent: []const u8) ?[]const u8 {
    if (instance.len < parent.len + 2) return null;
    const label_len = instance.len - parent.len - 1;
    if (instance[label_len] != '.') return null;
    if (!std.mem.eql(u8, instance[label_len + 1 ..], parent)) return null;
    const label = instance[0..label_len];
    if (std.mem.indexOfScalar(u8, label, '.') != null) return null;
    return label;
}

fn peer_id_from_label(label: []const u8) ?[20]u8 {
    if (label.len != hex_len) return null;
    var peer_id: [20]u8 = undefined;
    _ = std.fmt.hexToBytes(&peer_id, label) catch return null;
    return peer_id;
}

fn find_peer(peers: []Peer, instance: *const Name) ?*Peer {
    for (peers) |*peer| if (peer.instance.eql(instance)) return peer;
    return null;
}

fn attach_services(packet: []const u8, start: usize, peers: []Peer) !void {
    var walker = try dns_srv.Walker.init(packet, start, .any);
    while (try walker.next()) |record| {
        if (record.kind != dns_srv.srv_type) continue;
        if (record.class & dns_srv.class_mask != dns_srv.class_in) continue;
        const owner = try record.owner_name(packet, .any);
        const peer = find_peer(peers, &owner) orelse continue;
        const target = try dns_srv.srv_target(packet, record);
        if (target.host.length == 0 or target.port == 0) return error.InvalidRecord;
        peer.port = target.port;
        peer.host = target.host;
        if (record.ttl_s == 0) peer.goodbye = true;
    }
}

fn attach_addresses(
    packet: []const u8,
    start: usize,
    peers: []Peer,
    interface_index: u32,
) !void {
    var walker = try dns_srv.Walker.init(packet, start, .any);
    while (try walker.next()) |record| {
        if (record.kind != dns_srv.a_type and record.kind != dns_srv.aaaa_type) continue;
        if (record.class & dns_srv.class_mask != dns_srv.class_in) continue;
        const expected_len: u16 = if (record.kind == dns_srv.a_type) 4 else 16;
        if (record.length != expected_len) return error.InvalidRecord;
        const owner = try record.owner_name(packet, .any);
        for (peers) |*peer| {
            if (peer.host.length == 0 or !peer.host.eql(&owner)) continue;
            add_address(peer, record_address(packet, record, peer.port, interface_index));
        }
    }
}

fn record_address(
    packet: []const u8,
    record: dns_srv.Record,
    peer_port: u16,
    interface_index: u32,
) Io.net.IpAddress {
    const data = record.bytes(packet);
    if (record.kind == dns_srv.a_type) {
        return .{ .ip4 = .{ .bytes = data[0..4].*, .port = peer_port } };
    }
    return .{ .ip6 = .{
        .bytes = data[0..16].*,
        .port = peer_port,
        .interface = .{ .index = interface_index },
    } };
}

fn add_address(peer: *Peer, address: Io.net.IpAddress) void {
    for (peer.address_slice()) |existing| if (existing.eql(&address)) return;
    if (peer.addresses_len == addresses_max) {
        peer.addresses_truncated = true;
        return;
    }
    peer.addresses[peer.addresses_len] = address;
    peer.addresses_len += 1;
}

const expect_error = std.testing.expectError;
const spec_peer_id = "4d336d342d312d2d343834616435313564343437";
const spec_info_hash = "32f17bbf96bdc77de85bb91ff8d56f124e817c0a";

fn hex20(comptime text: []const u8) [20]u8 {
    return comptime decoded: {
        var bytes: [20]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, text) catch @compileError("invalid hex vector");
        break :decoded bytes;
    };
}

test "zeroconf: BEP26 example names for instance subtype and legacy browse" {
    const peer_id = hex20(spec_peer_id);
    const info_hash = hex20(spec_info_hash);
    try std.testing.expectEqualStrings("M3m4-1--484ad515d447", &peer_id);
    try std.testing.expectEqualStrings(
        spec_peer_id ++ "._bittorrent._tcp.local",
        instance_name(peer_id).slice(),
    );
    try std.testing.expectEqualStrings(
        "_" ++ spec_info_hash ++ "._sub._bittorrent._tcp.local",
        subtype_name(info_hash).slice(),
    );
    try std.testing.expectEqualStrings(
        "_bittorrent-" ++ spec_info_hash ++ "._tcp.local",
        legacy_name(info_hash).slice(),
    );
    const example = spec_peer_id ++ "._" ++ spec_info_hash ++ "._sub._bittorrent._tcp.";
    const parsed = try Name.init(example);
    try std.testing.expectEqualStrings(example[0 .. example.len - 1], parsed.slice());
    try std.testing.expectEqual(@as(u16, 5353), destination(.ip4).getPort());
    try std.testing.expectEqualSlices(u8, &group_ip6, &destination(.ip6).ip6.bytes);
}

test "zeroconf: browse query asks PTR with optional unicast and legacy questions" {
    const info_hash = hex20(spec_info_hash);
    var bytes: [bytes_max]u8 = undefined;
    const query = try encode_browse(.{ .info_hash = info_hash }, &bytes);
    const header = "\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00";
    try std.testing.expectEqualSlices(u8, header, query[0..12]);
    try std.testing.expectEqualSlices(u8, "\x00\x0c\x00\x01", query[query.len - 4 ..]);
    const question = try dns_srv.read_question(query, 12, .any);
    try std.testing.expectEqual(query.len, question.end);
    try std.testing.expect(question.name.eql(&subtype_name(info_hash)));
    const match = (try decode_query(query, &.{ @splat(0), info_hash })).?;
    try std.testing.expectEqual(@as(?u8, 1), match.info_hash_index);
    try std.testing.expect(!match.unicast_response);
    var both_bytes: [bytes_max]u8 = undefined;
    const both = try encode_browse(.{
        .info_hash = info_hash,
        .unicast_response = true,
        .legacy = true,
    }, &both_bytes);
    try std.testing.expectEqualSlices(u8, "\x00\x0c\x80\x01", both[both.len - 4 ..]);
    const first = try dns_srv.read_question(both, 12, .any);
    const second = try dns_srv.read_question(both, first.end, .any);
    try std.testing.expect(second.name.eql(&legacy_name(info_hash)));
    try std.testing.expectEqual(both.len, second.end);
    try std.testing.expect((try decode_query(both, &.{info_hash})).?.unicast_response);
    try std.testing.expect((try decode_query(query, &.{@splat(1)})) == null);
    const tiny = encode_browse(.{ .info_hash = info_hash }, bytes[0..20]);
    try expect_error(error.BufferTooSmall, tiny);
}

fn test_announcement(goodbye: bool, output: []u8) ![]const u8 {
    var link_local: [16]u8 = @splat(0);
    link_local[0] = 0xfe;
    link_local[1] = 0x80;
    link_local[15] = 7;
    return encode_announcement(.{
        .peer_id = hex20(spec_peer_id),
        .info_hashes = &.{ hex20(spec_info_hash), @splat(0xab) },
        .host = "Peer-Host.local",
        .port = 6881,
        .addresses = &.{
            .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 20 }, .port = 0 } },
            .{ .ip6 = .{ .bytes = link_local, .port = 0 } },
        },
        .goodbye = goodbye,
    }, output);
}

test "zeroconf: announcement roundtrips into a resolved peer with compression" {
    var bytes: [bytes_max]u8 = undefined;
    const packet = try test_announcement(false, &bytes);
    try std.testing.expect(packet.len < 400);
    try std.testing.expectEqualSlices(u8, "\x00\x00\x84\x00\x00\x00\x00\x07", packet[0..8]);
    var peers: [4]Peer = undefined;
    const options: DecodeOptions = .{ .info_hash = hex20(spec_info_hash), .interface_index = 3 };
    const found = try decode_response(packet, options, &peers);
    try std.testing.expectEqual(@as(usize, 1), found.len);
    const peer = found[0];
    try std.testing.expectEqualSlices(u8, &hex20(spec_peer_id), &peer.peer_id.?);
    try std.testing.expect(!peer.goodbye and !peer.legacy and peer.resolved());
    try std.testing.expectEqual(@as(u16, 6881), peer.port);
    try std.testing.expectEqualStrings("peer-host.local", peer.host.slice());
    try std.testing.expectEqual(@as(usize, 2), peer.address_slice().len);
    try std.testing.expectEqual(@as(u16, 6881), peer.address_slice()[0].getPort());
    try std.testing.expectEqual(@as(u32, 3), peer.address_slice()[1].ip6.interface.index);
    const other = try decode_response(packet, .{ .info_hash = @splat(0xab) }, &peers);
    try std.testing.expectEqual(@as(usize, 1), other.len);
    const unrelated = try decode_response(packet, .{ .info_hash = @splat(1) }, &peers);
    try std.testing.expectEqual(@as(usize, 0), unrelated.len);
    try expect_error(error.BufferTooSmall, decode_response(packet, options, peers[0..0]));
    try std.testing.expectError(error.NotZeroconfQuery, decode_query(packet, &.{}));
    const goodbye = try test_announcement(true, &bytes);
    const left = try decode_response(goodbye, .{ .info_hash = hex20(spec_info_hash) }, &peers);
    try std.testing.expect(left[0].goodbye);
}

test "zeroconf: announcement inputs are validated before encoding" {
    var bytes: [bytes_max]u8 = undefined;
    const base: Announcement = .{
        .peer_id = @splat(1),
        .info_hashes = &.{@splat(2)},
        .host = "a.local",
        .port = 1,
        .addresses = &.{},
    };
    _ = try encode_announcement(base, &bytes);
    var invalid = base;
    invalid.info_hashes = &.{};
    try std.testing.expectError(error.InvalidZeroconfHashes, encode_announcement(invalid, &bytes));
    invalid = base;
    invalid.port = 0;
    try std.testing.expectError(error.InvalidPort, encode_announcement(invalid, &bytes));
    invalid = base;
    invalid.host = "a.example";
    try std.testing.expectError(error.InvalidZeroconfHost, encode_announcement(invalid, &bytes));
    invalid.host = "bad host.local";
    try std.testing.expectError(error.InvalidZeroconfHost, encode_announcement(invalid, &bytes));
    const many: [hashes_max][20]u8 = @splat(@splat(3));
    invalid = base;
    invalid.info_hashes = &many;
    const largest = try encode_announcement(invalid, &bytes);
    try std.testing.expect(largest.len <= bytes_max);
    try std.testing.expectError(error.BufferTooSmall, encode_announcement(base, bytes[0..40]));
}

fn test_record(writer: *Io.Writer, owner: []const u8, kind: u16, ttl: u32, data: []const u8) !void {
    try writer.writeAll(owner);
    try writer.writeInt(u16, kind, .big);
    try writer.writeInt(u16, dns_srv.class_in, .big);
    try writer.writeInt(u32, ttl, .big);
    try writer.writeInt(u16, @intCast(data.len), .big);
    try writer.writeAll(data);
}

fn test_header(writer: *Io.Writer, flags: u16, answers: u16) !void {
    try writer.writeInt(u16, 0, .big);
    try writer.writeInt(u16, flags, .big);
    try writer.writeInt(u16, 0, .big);
    try writer.writeInt(u16, answers, .big);
    try writer.writeInt(u32, 0, .big);
}

test "zeroconf: legacy instances unrelated services and hostile records" {
    const info_hash = hex20(spec_info_hash);
    const hostile: DecodeOptions = .{ .info_hash = info_hash };
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try test_header(&writer, 0x8400, 2);
    const legacy = "\x34_bittorrent-" ++ spec_info_hash ++ "\x04_tcp\x05local\x00";
    try test_record(&writer, legacy, dns_srv.ptr_type, 60, "\x0aOld Client\xc0\x0c");
    const printer = "\x07Printer\x04_ipp\x04_tcp\x05local\x00";
    try test_record(&writer, printer, dns_srv.ptr_type, 60, "\x01x\x00");
    var peers: [2]Peer = undefined;
    const found = try decode_response(writer.buffered(), hostile, &peers);
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expect(found[0].legacy and found[0].peer_id == null and !found[0].resolved());
    writer = .fixed(&bytes);
    try test_header(&writer, 0x8400, 1);
    const subtype = "\x29_" ++ spec_info_hash ++ "\x04_sub\x0b_bittorrent\x04_tcp\x05local\x00";
    try test_record(&writer, subtype, dns_srv.ptr_type, 60, "\x01x\x05other\x05local\x00");
    try expect_error(error.InvalidZeroconfInstance, decode_response(
        writer.buffered(),
        hostile,
        &peers,
    ));
    bytes[2] = 0x04;
    try expect_error(error.NotZeroconfResponse, decode_response(
        writer.buffered(),
        hostile,
        &peers,
    ));
    bytes[2] = 0x84;
    bytes[3] = 0x03;
    try expect_error(error.ZeroconfResponseRejected, decode_response(
        writer.buffered(),
        hostile,
        &peers,
    ));
    writer = .fixed(&bytes);
    try test_header(&writer, 0x8400, dns.records_max + 1);
    try expect_error(error.TooManyRecords, decode_response(
        writer.buffered(),
        hostile,
        &peers,
    ));
}

test "zeroconf: fuzz responses and queries without allocation" {
    try std.testing.fuzz({}, fuzz_packets, .{});
}

fn fuzz_packets(_: void, smith: *std.testing.Smith) !void {
    var bytes: [bytes_max]u8 = undefined;
    var length: usize = 0;
    if (smith.value(bool)) {
        const packet = try test_announcement(smith.value(bool), &bytes);
        length = packet.len;
        const flips = smith.index(8);
        for (0..flips) |_| bytes[smith.index(length)] ^= smith.value(u8);
    } else {
        length = smith.index(bytes.len + 1);
        for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    }
    var peers: [4]Peer = undefined;
    const options: DecodeOptions = .{ .info_hash = hex20(spec_info_hash) };
    if (decode_response(bytes[0..length], options, &peers)) |found| {
        try std.testing.expect(found.len <= peers.len);
        for (found) |peer| try std.testing.expect(peer.addresses_len <= addresses_max);
    } else |_| {}
    _ = decode_query(bytes[0..length], &.{hex20(spec_info_hash)}) catch {};
}
