const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const store = @import("server_store.zig");
const routing = @import("routing_table.zig");
const items = @import("item_store.zig");
const scrape_bloom = @import("scrape_bloom.zig");
const sampling = @import("sample_infohashes.zig");

pub const packet_bytes_max = 4096;
pub const response_bytes_max = 512;
pub const output_bytes_max = 1536;
pub const Workspace = struct {
    nodes: [512]bencode.Node = undefined,
    peers: [16]Io.net.IpAddress = undefined,
    contacts: [8]message.Contact = undefined,
    samples: [sampling.samples_max][20]u8 = undefined,
    scrape: scrape_bloom.Scrape = undefined,
    observation: ?Observation = null,
    extended: bool = false,
    withheld: bool = false,
};
pub const Observation = struct { contact: message.Contact, read_only: bool };
pub const Options = struct {
    source: Io.net.IpAddress,
    packet: []const u8,
    now_ms: u64,
    output: []u8,
    routing: ?*const routing.Table = null,
    items: ?*items.Store = null,
};
pub const InitOptions = struct { node_id: [20]u8, secret: [32]u8 };
const Families = struct { ipv4: bool = false, ipv6: bool = false };
const Method = enum { ping, find_node, get_peers, announce_peer, get, put, sample_infohashes };
const Query = struct {
    tree: bencode.Tree,
    arguments: bencode.NodeIndex,
    name: []const u8,
    families: Families,
    id: [20]u8,
    read_only: bool,
};
const NodeOptions = struct {
    wanted: Families,
    target: [20]u8,
    now_ms: u64,
    table: ?*const routing.Table,
    output_limit: usize,
};
const Context = struct {
    query: Query,
    options: Options,
    workspace: *Workspace,
    writer: *Io.Writer,
    verified: bool,

    fn budget(self: Context) usize {
        return @min(response_bytes_max, self.options.packet.len * 3);
    }

    fn nodes_for(self: Context, target: [20]u8, output_limit: usize) !void {
        try nodes(self.writer, self.workspace, .{
            .wanted = self.query.families,
            .target = target,
            .now_ms = self.options.now_ms,
            .table = self.options.routing,
            .output_limit = output_limit,
        });
    }
};
const token_field_bytes = 10 + store.token_bytes;
const trailer_bytes_max = 21;

pub const Server = struct {
    node_id: [20]u8,
    peers: store.Store,
    peer_offset: u8 = 0,
    sample_offset: usize = 0,
    peers_reply_max: u16 = 100,
    sample_interval_s: u32 = sampling.interval_s_default,
    samples_limit: u8 = sampling.samples_max,

    pub fn init(options: InitOptions) Server {
        return .{ .node_id = options.node_id, .peers = store.Store.init(options.secret) };
    }

    pub fn handle(self: *Server, options: Options, workspace: *Workspace) !?[]const u8 {
        if (options.output.len < response_bytes_max) return error.BufferTooSmall;
        try self.check_aliases(options, workspace);
        workspace.observation = null;
        workspace.extended = false;
        workspace.withheld = false;
        if (options.packet.len > packet_bytes_max) return null;
        message.validate_address(options.source) catch return null;
        const parsed = message.envelope(options.packet, &workspace.nodes) catch return null;
        const kind = string(parsed.tree, parsed.tree.root_index, "y") catch return null;
        if (!std.mem.eql(u8, kind, "q")) return null;
        const output = options.output[0..@min(options.output.len, output_bytes_max)];
        const query = parse_query(parsed.tree, options.source) catch {
            return try failure(output, parsed.transaction, options.source, 203);
        };
        const response = self.respond(
            query,
            parsed.transaction,
            options,
            workspace,
            output,
        ) catch |err| {
            workspace.extended = false;
            workspace.withheld = false;
            const code = failure_code(err) orelse return err;
            return try failure(output, parsed.transaction, options.source, code);
        };
        workspace.observation = .{
            .contact = .{ .id = query.id, .address = options.source },
            .read_only = query.read_only,
        };
        return response;
    }

    fn check_aliases(self: *const Server, options: Options, workspace: *const Workspace) !void {
        const borrowed = [_][]const u8{
            std.mem.asBytes(workspace),
            std.mem.asBytes(self),
            if (options.routing) |table| std.mem.asBytes(table) else &.{},
            if (options.items) |item_store| std.mem.asBytes(item_store) else &.{},
        };
        if (overlaps(options.packet, options.output)) return error.BufferOverlap;
        for (borrowed, 0..) |region, index| {
            if (overlaps(options.packet, region) or overlaps(options.output, region))
                return error.BufferOverlap;
            for (borrowed[0..index]) |previous| {
                if (overlaps(previous, region)) return error.BufferOverlap;
            }
        }
    }

    fn respond(
        self: *Server,
        query: Query,
        transaction: []const u8,
        options: Options,
        workspace: *Workspace,
        output: []u8,
    ) ![]const u8 {
        const method = std.meta.stringToEnum(Method, query.name) orelse
            return error.UnknownQuery;
        if (method == .announce_peer) try self.announce(query, options);
        if (method == .put) try self.put_item(query, options);
        var writer: Io.Writer = .fixed(output);
        try writer.writeAll("d2:ip");
        try compact(&writer, options.source);
        try writer.writeAll("1:rd");
        const context: Context = .{
            .query = query,
            .options = options,
            .workspace = workspace,
            .writer = &writer,
            .verified = self.verified_source(query, options),
        };
        switch (method) {
            .ping, .announce_peer, .put => try self.write_id(&writer),
            .find_node => try self.find_node(context),
            .get_peers => try self.get_peers(context),
            .get => try self.get_item(context),
            .sample_infohashes => try self.sample_infohashes(context),
        }
        try writer.writeAll("e1:t");
        try byte_string(&writer, transaction);
        try writer.writeAll("1:y1:re");
        return output[0..writer.end];
    }

    fn verified_source(self: *const Server, query: Query, options: Options) bool {
        if (query.tree.get(query.arguments, "token") != null) {
            const token = string(query.tree, query.arguments, "token") catch return false;
            if (self.peers.check_token(.{
                .source = options.source,
                .token = token,
                .now_ms = options.now_ms,
            })) return true;
        }
        const table = options.routing orelse return false;
        return responded_recently(table, options.source, options.now_ms);
    }

    fn write_id(self: *const Server, writer: *Io.Writer) !void {
        try writer.writeAll("2:id20:");
        try writer.writeAll(&self.node_id);
    }

    fn find_node(self: *Server, context: Context) !void {
        const target = try hash(context.query, "target");
        try self.write_id(context.writer);
        try context.nodes_for(target, context.budget() -| trailer_bytes_max);
    }

    fn get_peers(self: *Server, context: Context) !void {
        const options = context.options;
        const writer = context.writer;
        const info_hash = try hash(context.query, "info_hash");
        const scrape = try flag(context.query, "scrape");
        const peers = try self.peers.lookup(.{
            .info_hash = info_hash,
            .ipv6 = options.source == .ip6,
            .now_ms = options.now_ms,
            .output = &context.workspace.peers,
            .exclude_seeds = try flag(context.query, "noseed"),
        });
        const scrape_start = writer.end;
        if (scrape and context.verified) {
            try self.peers.scrape(info_hash, options.now_ms, &context.workspace.scrape);
            try scrape_bloom.write_fields(writer, &context.workspace.scrape);
            context.workspace.extended = true;
        } else if (scrape) context.workspace.withheld = true;
        const budget = context.budget() + (writer.end - scrape_start);
        try self.write_id(writer);
        const stride: usize = if (options.source == .ip6) 21 else 8;
        const peer_reserved: usize = if (peers.len == 0) 0 else 9 + stride + 1;
        try context.nodes_for(
            info_hash,
            budget -| (token_field_bytes + trailer_bytes_max + peer_reserved),
        );
        const token = self.peers.token(options.now_ms, options.source);
        try writer.writeAll("5:token24:");
        try writer.writeAll(&token);
        const reserved = writer.end + 9 + 1 + trailer_bytes_max;
        const fitting = if (budget > reserved) (budget - reserved) / stride else 0;
        const count = @min(peers.len, fitting, self.peers_reply_max);
        if (count != 0) {
            try writer.writeAll("6:valuesl");
            for (0..count) |index| {
                const offset = (@as(usize, self.peer_offset) + index) % peers.len;
                try compact(writer, peers[offset]);
            }
            try writer.writeByte('e');
            self.peer_offset +%= @intCast(count);
        }
    }

    fn announce(self: *Server, query: Query, options: Options) !void {
        const info_hash = try hash(query, "info_hash");
        const token = try string(query.tree, query.arguments, "token");
        if (token.len > message.token_bytes_max) return error.InvalidQuery;
        const implied = try integer_optional(query.tree, query.arguments, "implied_port");
        if (implied != null and implied.? < 0) return error.InvalidQuery;
        const port: u16 = if (implied != null and implied.? != 0)
            options.source.getPort()
        else value: {
            const port = try integer_optional(query.tree, query.arguments, "port");
            if (port == null or port.? < 1 or port.? > 65535) return error.InvalidQuery;
            break :value @intCast(port.?);
        };
        try self.peers.announce(.{
            .source = options.source,
            .info_hash = info_hash,
            .port = port,
            .token = token,
            .now_ms = options.now_ms,
            .seed = try flag(query, "seed"),
        });
    }

    fn get_item(self: *Server, context: Context) !void {
        const writer = context.writer;
        const target = try hash(context.query, "target");
        const seq = try integer_optional(context.query.tree, context.query.arguments, "seq");
        if (seq != null and seq.? < 0) return error.InvalidQuery;
        const found = if (context.options.items) |item_store|
            try item_store.get(target, context.options.now_ms)
        else
            null;
        const wanted = if (found) |item|
            !item.mutable or seq == null or item.seq > seq.?
        else
            false;
        const include = wanted and context.verified;
        if (wanted and !include) context.workspace.withheld = true;
        try self.write_id(writer);
        const head_start = writer.end;
        if (found) |item| {
            if (include and item.mutable) {
                try writer.writeAll("1:k32:");
                try writer.writeAll(&item.key);
            }
        }
        const fixed_tail = token_field_bytes + trailer_bytes_max + item_tail_bytes(found, include);
        const normal = context.budget() + (writer.end - head_start);
        const limit = if (include)
            @min(normal -| (token_field_bytes + trailer_bytes_max), writer.buffer.len -| fixed_tail)
        else
            normal -| fixed_tail;
        try context.nodes_for(target, limit);
        if (found) |item| {
            if (item.mutable) try writer.print("3:seqi{d}e", .{item.seq});
            if (include and item.mutable) {
                try writer.writeAll("3:sig64:");
                try writer.writeAll(&item.signature);
            }
        }
        try writer.writeAll("5:token24:");
        try writer.writeAll(&self.peers.token(context.options.now_ms, context.options.source));
        if (found) |item| {
            if (include) {
                try writer.writeAll("1:v");
                try writer.writeAll(item.value_bytes());
                context.workspace.extended = true;
            }
        }
    }

    fn put_item(self: *Server, query: Query, options: Options) !void {
        const item_store = options.items orelse return error.DhtItemStoreFull;
        const tree = query.tree;
        const token = try string(tree, query.arguments, "token");
        const value_index = tree.get(query.arguments, "v") orelse return error.InvalidQuery;
        const value_node = tree.get_node(value_index) orelse return error.InvalidQuery;
        const value = tree.bytes(value_node.raw) orelse return error.InvalidQuery;
        if (value.len > items.value_bytes_max) return error.DhtItemValueTooLarge;
        const salt = if (tree.get(query.arguments, "salt") == null)
            ""
        else
            try string(tree, query.arguments, "salt");
        if (salt.len > items.salt_bytes_max) return error.DhtItemSaltTooLarge;
        if (!self.peers.check_token(.{
            .source = options.source,
            .token = token,
            .now_ms = options.now_ms,
        })) return error.InvalidDhtToken;
        if (tree.get(query.arguments, "k") == null) {
            _ = try item_store.put_immutable(.{ .value = value, .now_ms = options.now_ms });
            return;
        }
        const seq = try integer_optional(tree, query.arguments, "seq") orelse
            return error.InvalidQuery;
        if (seq < 0) return error.InvalidQuery;
        _ = try item_store.put_mutable(.{
            .key = try fixed_bytes(32, query, "k"),
            .signature = try fixed_bytes(64, query, "sig"),
            .seq = seq,
            .salt = salt,
            .value = value,
            .cas = try integer_optional(tree, query.arguments, "cas"),
            .now_ms = options.now_ms,
        });
    }

    fn sample_infohashes(self: *Server, context: Context) !void {
        const writer = context.writer;
        const target = try hash(context.query, "target");
        try self.write_id(writer);
        try sampling.write_interval(writer, self.sample_interval_s);
        const reserved = trailer_bytes_max + token_field_bytes + sampling.fields_bytes_max(0);
        try context.nodes_for(target, context.budget() -| reserved);
        const limit = if (context.verified) writer.buffer.len else context.budget();
        const room = limit -| (writer.end + reserved);
        const capacity = @min(self.samples_limit, room / 20);
        const samples = try self.peers.sample(.{
            .now_ms = context.options.now_ms,
            .offset = self.sample_offset,
            .output = context.workspace.samples[0..capacity],
        });
        self.sample_offset +%= samples.hashes.len;
        try sampling.write_samples(writer, samples.total, samples.hashes);
        const token = self.peers.token(context.options.now_ms, context.options.source);
        try sampling.write_token(writer, &token);
        if (samples.hashes.len != 0 and context.verified) context.workspace.extended = true;
        if (samples.hashes.len < @min(samples.total, sampling.samples_max))
            context.workspace.withheld = true;
    }
};

fn responded_recently(table: *const routing.Table, source: Io.net.IpAddress, now_ms: u64) bool {
    const index = (table.find(source) catch return false) orelse return false;
    const node = &table.entries[index];
    if (node.failures >= 2 or now_ms < node.last_response_ms) return false;
    return now_ms - node.last_response_ms < routing.good_interval_ms;
}

fn item_tail_bytes(found: ?*const items.Item, include: bool) usize {
    const item = found orelse return 0;
    var total: usize = 0;
    if (item.mutable) total += std.fmt.count("3:seqi{d}e", .{item.seq});
    if (include and item.mutable) total += 8 + 64;
    if (include) total += 3 + item.value_len;
    return total;
}

fn failure_code(err: anyerror) ?u16 {
    return switch (err) {
        error.UnknownQuery => 204,
        error.DhtPeerStoreFull, error.DhtPeerHashFull, error.DhtItemStoreFull => 202,
        error.WriteFailed => 202,
        error.InvalidQuery, error.InvalidDhtToken, error.DhtItemSequenceInvalid => 203,
        error.DhtItemValueTooLarge => 205,
        error.DhtItemSignatureInvalid => 206,
        error.DhtItemSaltTooLarge => 207,
        error.DhtItemCasMismatch => 301,
        error.DhtItemSequenceStale => 302,
        else => null,
    };
}

fn flag(query: Query, key: []const u8) !bool {
    const value = try integer_optional(query.tree, query.arguments, key) orelse return false;
    if (value != 0 and value != 1) return error.InvalidQuery;
    return value == 1;
}

fn fixed_bytes(comptime length: usize, query: Query, key: []const u8) ![length]u8 {
    const bytes = try string(query.tree, query.arguments, key);
    if (bytes.len != length) return error.InvalidQuery;
    return bytes[0..length].*;
}

fn parse_query(tree: bencode.Tree, source: Io.net.IpAddress) !Query {
    const arguments = tree.get(tree.root_index, "a") orelse return error.InvalidQuery;
    const node = tree.get_node(arguments) orelse return error.InvalidQuery;
    if (node.data != .dict) return error.InvalidQuery;
    const id = try string(tree, arguments, "id");
    if (id.len != 20) return error.InvalidQuery;
    const readonly = try integer_optional(tree, tree.root_index, "ro");
    if (readonly != null and readonly.? != 0 and readonly.? != 1) return error.InvalidQuery;
    return .{
        .tree = tree,
        .arguments = arguments,
        .name = try string(tree, tree.root_index, "q"),
        .families = try families(tree, arguments, source),
        .id = id[0..20].*,
        .read_only = readonly != null and readonly.? == 1,
    };
}

fn families(tree: bencode.Tree, index: bencode.NodeIndex, source: Io.net.IpAddress) !Families {
    var result: Families = .{};
    if (tree.get(index, "want")) |want| {
        const list = tree.get_node(want) orelse return error.InvalidQuery;
        if (list.data != .list or list.child_count == 0 or list.child_count > 16) {
            return error.InvalidQuery;
        }
        var current = list.first_child;
        for (0..list.child_count) |_| {
            const item = tree.get_node(current) orelse return error.InvalidQuery;
            if (item.data != .string) return error.InvalidQuery;
            const bytes = tree.bytes(item.data.string) orelse return error.InvalidQuery;
            if (std.mem.eql(u8, bytes, "n4")) result.ipv4 = true;
            if (std.mem.eql(u8, bytes, "n6")) result.ipv6 = true;
            current = item.next_sibling;
        }
    } else {
        result.ipv4 = source == .ip4;
        result.ipv6 = source == .ip6;
    }
    return result;
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const child = tree.get(index, key) orelse return error.InvalidQuery;
    const node = tree.get_node(child) orelse return error.InvalidQuery;
    if (node.data != .string) return error.InvalidQuery;
    return tree.bytes(node.data.string) orelse return error.InvalidQuery;
}

fn integer_optional(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) !?i64 {
    const child = tree.get(index, key) orelse return null;
    const node = tree.get_node(child) orelse return error.InvalidQuery;
    if (node.data != .integer) return error.InvalidQuery;
    return node.data.integer;
}

fn hash(query: Query, key: []const u8) ![20]u8 {
    const bytes = try string(query.tree, query.arguments, key);
    if (bytes.len != 20) return error.InvalidQuery;
    return bytes[0..20].*;
}

fn nodes(writer: *Io.Writer, workspace: *Workspace, options: NodeOptions) !void {
    var contacts: []const message.Contact = &.{};
    var ipv6 = false;
    if (options.table) |table| {
        ipv6 = table.ipv6;
        if ((ipv6 and options.wanted.ipv6) or (!ipv6 and options.wanted.ipv4)) {
            const available = try table.nearest(.{
                .target = options.target,
                .now_ms = options.now_ms,
                .output = &workspace.contacts,
            });
            const headers: usize = @as(usize, if (options.wanted.ipv4) 11 else 0) +
                @as(usize, if (options.wanted.ipv6) 12 else 0);
            const stride: usize = if (ipv6) 38 else 26;
            const bytes = options.output_limit -| (writer.end + headers);
            contacts = available[0..@min(available.len, bytes / stride)];
        }
    }
    if (options.wanted.ipv4) try node_string(writer, false, if (ipv6) &.{} else contacts);
    if (options.wanted.ipv6) try node_string(writer, true, if (ipv6) contacts else &.{});
}

fn node_string(writer: *Io.Writer, ipv6: bool, contacts: []const message.Contact) !void {
    const stride: usize = if (ipv6) 38 else 26;
    try writer.print("{s}{d}:", .{ if (ipv6) "6:nodes6" else "5:nodes", contacts.len * stride });
    for (contacts) |contact| {
        try writer.writeAll(&contact.id);
        switch (contact.address) {
            .ip4 => |value| try writer.writeAll(&value.bytes),
            .ip6 => |value| try writer.writeAll(&value.bytes),
        }
        try writer.writeInt(u16, contact.address.getPort(), .big);
    }
}

fn compact(writer: *Io.Writer, address: Io.net.IpAddress) !void {
    switch (address) {
        .ip4 => |value| {
            try writer.writeAll("6:");
            try writer.writeAll(&value.bytes);
        },
        .ip6 => |value| {
            try writer.writeAll("18:");
            try writer.writeAll(&value.bytes);
        },
    }
    var port: [2]u8 = undefined;
    std.mem.writeInt(u16, &port, address.getPort(), .big);
    try writer.writeAll(&port);
}

fn byte_string(writer: *Io.Writer, bytes: []const u8) !void {
    try writer.print("{d}:", .{bytes.len});
    try writer.writeAll(bytes);
}

fn failure(output: []u8, transaction: []const u8, source: Io.net.IpAddress, code: u16) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    const text: []const u8 = switch (code) {
        202 => "Server full",
        204 => "Method unknown",
        205 => "Message (v field) too big",
        206 => "Invalid signature",
        207 => "Salt (salt field) too big",
        301 => "CAS hash mismatched, re-read value and try again",
        302 => "Sequence number less than current",
        else => "Protocol error",
    };
    try writer.print("d1:eli{d}e", .{code});
    try byte_string(&writer, text);
    try writer.writeAll("e2:ip");
    try compact(&writer, source);
    try writer.writeAll("1:t");
    try byte_string(&writer, transaction);
    try writer.writeAll("1:y1:ee");
    return output[0..writer.end];
}

fn overlaps(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left: u128 = @intFromPtr(first.ptr);
    const right: u128 = @intFromPtr(second.ptr);
    return left < right + second.len and right < left + first.len;
}

const test_id = "abcdefghijklmnopqrst".*;
const test_hash = "01234567890123456789".*;
const test_source: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 6881 } };
const ping_query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:aa1:y1:qe";

fn test_server() Server {
    return Server.init(.{ .node_id = test_id, .secret = @splat(42) });
}

fn test_handle(server: *Server, workspace: *Workspace, packet: []const u8, out: []u8) ![]const u8 {
    return try server.handle(.{
        .source = test_source,
        .packet = packet,
        .now_ms = 1000,
        .output = out,
    }, workspace) orelse error.UnexpectedDrop;
}

fn test_failure(server: *Server, workspace: *Workspace, packet: []const u8, code: u16) !void {
    var output: [512]u8 = undefined;
    const reply = try test_handle(server, workspace, packet, &output);
    var nodes_output: [64]bencode.Node = undefined;
    const parsed = try message.envelope(reply, &nodes_output);
    const response = try message.decode(parsed, .{ .contacts = &.{}, .peers = &.{} });
    try std.testing.expectEqual(code, response.failure.code);
    try std.testing.expectEqualStrings("aa", parsed.transaction);
}

test "DHT server protocol: ping echoes transaction and observed compact address" {
    var server = test_server();
    var workspace: Workspace = .{};
    var output: [512]u8 = undefined;
    const reply = try test_handle(&server, &workspace, ping_query, &output);
    try std.testing.expectEqualStrings(
        "d2:ip6:\x7f\x00\x00\x01\x1a\xe11:rd2:id20:abcdefghijklmnopqrste1:t2:aa1:y1:re",
        reply,
    );
    var nodes_output: [64]bencode.Node = undefined;
    const parsed = try message.envelope(reply, &nodes_output);
    const response = try message.decode_announce(parsed);
    try std.testing.expectEqualSlices(u8, &test_id, &response.success);
}

test "DHT server protocol: query observation is copied and cleared after refusal or drop" {
    var server = test_server();
    var workspace: Workspace = .{};
    var output: [512]u8 = undefined;
    _ = try test_handle(&server, &workspace, ping_query, &output);
    const observed = workspace.observation orelse return error.MissingObservation;
    try std.testing.expectEqualSlices(u8, &test_id, &observed.contact.id);
    try std.testing.expect(observed.contact.address.eql(&test_source));
    try std.testing.expect(!observed.read_only);
    const readonly = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi1e1:t2:aa1:y1:qe";
    _ = try test_handle(&server, &workspace, readonly, &output);
    const read_only = workspace.observation orelse return error.MissingObservation;
    try std.testing.expect(read_only.read_only);
    const malformed = try server.handle(.{
        .source = test_source,
        .packet = "not-bencode",
        .now_ms = 1000,
        .output = &output,
    }, &workspace);
    try std.testing.expect(malformed == null);
    try std.testing.expect(workspace.observation == null);
    try test_failure(&server, &workspace, "d1:ade1:q4:ping1:t2:aa1:y1:qe", 203);
    try std.testing.expect(workspace.observation == null);
    _ = try test_handle(&server, &workspace, ping_query, &output);
    var oversized: [packet_bytes_max + 1]u8 = @splat('x');
    const dropped = try server.handle(.{
        .source = test_source,
        .packet = &oversized,
        .now_ms = 1000,
        .output = &output,
    }, &workspace);
    try std.testing.expect(dropped == null);
    try std.testing.expect(workspace.observation == null);
}

test "DHT server protocol: routing contacts never crowd out a stored peer" {
    try expect_routed_peer(false);
    try expect_routed_peer(true);
}

fn populate_table(table: *routing.Table, ipv6: bool) !void {
    table.init(.{ .node_id = test_id, .ipv6 = ipv6, .now_ms = 1000 });
    for (1..9) |index| {
        const port: u16 = @intCast(9000 + index);
        _ = try table.admit(.{
            .contact = .{
                .id = @splat(@intCast(index)),
                .address = if (ipv6) .{ .ip6 = .loopback(port) } else .{ .ip4 = .loopback(port) },
            },
            .now_ms = 1000,
        });
    }
}

fn expect_routed_peer(ipv6: bool) !void {
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try populate_table(table, ipv6);
    var server = test_server();
    const source: Io.net.IpAddress = if (ipv6)
        .{ .ip6 = .loopback(6881) }
    else
        .{ .ip4 = .loopback(6881) };
    const token = server.peers.token(1000, source);
    try server.peers.announce(.{
        .source = source,
        .info_hash = test_hash,
        .port = 7777,
        .token = &token,
        .now_ms = 1000,
    });
    var workspace: Workspace = .{};
    var request: [256]u8 = undefined;
    var output: [512]u8 = undefined;
    const query = try test_query("get_peers", "9:info_hash20:01234567890123456789", &request);
    const reply = try server.handle(.{
        .source = source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
        .routing = table,
    }, &workspace) orelse return error.MissingReply;
    try std.testing.expect(reply.len <= query.len * 3);
    const decoded = try message.decode(try message.envelope(reply, &workspace.nodes), .{
        .contacts = &workspace.contacts,
        .peers = &workspace.peers,
    });
    if (decoded != .success) return error.UnexpectedReply;
    try std.testing.expect(decoded.success.contacts.len > 0);
    try std.testing.expect(decoded.success.contacts.len <= 8);
    try std.testing.expectEqual(@as(usize, 1), decoded.success.peers.len);
    var expected = source;
    expected.setPort(7777);
    try std.testing.expect(decoded.success.peers[0].eql(&expected));
}

test "DHT server protocol: output cannot alias the borrowed routing table" {
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try populate_table(table, false);
    var server = test_server();
    var workspace: Workspace = .{};
    try std.testing.expectError(error.BufferOverlap, server.handle(.{
        .source = test_source,
        .packet = ping_query,
        .now_ms = 1000,
        .output = std.mem.asBytes(table)[0..512],
        .routing = table,
    }, &workspace));
    try std.testing.expectEqual(@as(u16, 8), try table.good_count(1000));
}

test "DHT server protocol: malformed envelopes and nonqueries are dropped" {
    var server = test_server();
    var workspace: Workspace = .{};
    var output: [512]u8 = undefined;
    const packets = [_][]const u8{
        "",                "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:y1:qe",
        "d1:t0:1:y1:qe",   "d1:t9:1234567891:y1:qe",
        "d1:t2:aa1:y1:re", "d1:t2:aa1:y1:ee",
        "d1:t2:aa1:yi1ee",
    };
    for (packets) |packet| {
        try std.testing.expectEqual(@as(?[]const u8, null), try server.handle(.{
            .source = test_source,
            .packet = packet,
            .now_ms = 1000,
            .output = &output,
        }, &workspace));
    }
    for (0..ping_query.len) |length| {
        try std.testing.expectEqual(@as(?[]const u8, null), try server.handle(.{
            .source = test_source,
            .packet = ping_query[0..length],
            .now_ms = 1000,
            .output = &output,
        }, &workspace));
    }
}

test "DHT server protocol: valid transaction yields typed argument errors" {
    var server = test_server();
    var workspace: Workspace = .{};
    const packets = [_][]const u8{
        "d1:q4:ping1:t2:aa1:y1:qe",
        "d1:ad2:id1:ae1:q4:ping1:t2:aa1:y1:qe",
        "d1:ad2:id20:abcdefghijklmnopqrste1:q9:find_node1:t2:aa1:y1:qe",
        "d1:ad2:id20:abcdefghijklmnopqrste1:q9:get_peers1:t2:aa1:y1:qe",
        "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi2e1:t2:aa1:y1:qe",
        "d1:ad2:id20:abcdefghijklmnopqrst4:wantlee1:q9:find_node1:t2:aa1:y1:qe",
    };
    for (packets) |packet| try test_failure(&server, &workspace, packet, 203);
    const unknown = "d1:ad2:id20:abcdefghijklmnopqrste1:q7:unknown1:t2:aa1:y1:qe";
    try test_failure(&server, &workspace, unknown, 204);
}

fn test_query(name: []const u8, extra: []const u8, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&test_id);
    try writer.writeAll(extra);
    try writer.writeAll("e1:q");
    try byte_string(&writer, name);
    try writer.writeAll("2:roi1e1:t2:aa1:y1:qe");
    return output[0..writer.end];
}

test "DHT server protocol: want families and unknown flags never invent contacts" {
    var server = test_server();
    var workspace: Workspace = .{};
    var request: [512]u8 = undefined;
    var output: [512]u8 = undefined;
    const cases = [_]struct { extra: []const u8, n4: bool, n6: bool }{
        .{ .extra = "6:target20:01234567890123456789", .n4 = true, .n6 = false },
        .{ .extra = "6:target20:012345678901234567894:wantl2:n6e", .n4 = false, .n6 = true },
        .{ .extra = "6:target20:012345678901234567894:wantl2:n42:n6e", .n4 = true, .n6 = true },
        .{ .extra = "6:target20:012345678901234567894:wantl2:xxe", .n4 = false, .n6 = false },
    };
    for (cases) |case| {
        const query = try test_query("find_node", case.extra, &request);
        const reply = try test_handle(&server, &workspace, query, &output);
        const parsed = try message.envelope(reply, &workspace.nodes);
        const index = parsed.tree.get(parsed.tree.root_index, "r").?;
        try std.testing.expectEqual(case.n4, parsed.tree.get(index, "nodes") != null);
        try std.testing.expectEqual(case.n6, parsed.tree.get(index, "nodes6") != null);
        if (case.n4) {
            try std.testing.expectEqualStrings("", try string(parsed.tree, index, "nodes"));
        }
        if (case.n6) {
            try std.testing.expectEqualStrings("", try string(parsed.tree, index, "nodes6"));
        }
    }
}

test "DHT server protocol: token announce implied port lookup and wrong token" {
    var server = test_server();
    var workspace: Workspace = .{};
    var request: [512]u8 = undefined;
    var output: [512]u8 = undefined;
    var query = try test_query("get_peers", "9:info_hash20:01234567890123456789", &request);
    var reply = try test_handle(&server, &workspace, query, &output);
    var decoded = try message.decode(try message.envelope(reply, &workspace.nodes), .{
        .contacts = &.{},
        .peers = &workspace.peers,
    });
    const token = decoded.success.token[0..24].*;
    var extra: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&extra);
    try writer.writeAll("12:implied_porti1e9:info_hash20:01234567890123456789");
    try writer.writeAll("4:port3:bad5:token24:");
    try writer.writeAll(&token);
    query = try test_query("announce_peer", writer.buffered(), &request);
    _ = try test_handle(&server, &workspace, query, &output);
    query = try test_query("get_peers", "9:info_hash20:01234567890123456789", &request);
    reply = try test_handle(&server, &workspace, query, &output);
    decoded = try message.decode(try message.envelope(reply, &workspace.nodes), .{
        .contacts = &.{},
        .peers = &workspace.peers,
    });
    try std.testing.expectEqual(@as(usize, 1), decoded.success.peers.len);
    try std.testing.expectEqual(@as(u16, 6881), decoded.success.peers[0].getPort());
    const received_ip = decoded.success.peers[0].ip4.bytes;
    try std.testing.expectEqualSlices(u8, &test_source.ip4.bytes, &received_ip);
    extra[writer.end - 1] ^= 1;
    query = try test_query("announce_peer", writer.buffered(), &request);
    try test_failure(&server, &workspace, query, 203);
}

test "DHT server protocol: IPv6 sixteen peers fit bounded response" {
    var server = test_server();
    var workspace: Workspace = .{};
    var source: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(1), .port = 6881 } };
    for (0..16) |i| {
        source.ip6.bytes[15] = @intCast(i + 1);
        const token = server.peers.token(1000, source);
        try server.peers.announce(.{
            .source = source,
            .info_hash = test_hash,
            .port = 6881,
            .token = &token,
            .now_ms = 1000,
        });
    }
    var request: [512]u8 = undefined;
    var output: [512]u8 = undefined;
    const query = try test_query("get_peers", "9:info_hash20:01234567890123456789", &request);
    const reply = (try server.handle(.{
        .source = source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    try std.testing.expect(reply.len <= 512);
    const decoded = try message.decode(try message.envelope(reply, &workspace.nodes), .{
        .contacts = &.{},
        .peers = &workspace.peers,
    });
    try std.testing.expect(decoded.success.peers.len > 0);
    try std.testing.expect(decoded.success.peers.len <= 16);
    try std.testing.expect(reply.len <= query.len * 3);
    for (decoded.success.peers) |peer| {
        try std.testing.expect(peer == .ip6);
        try std.testing.expectEqual(@as(u16, 6881), peer.getPort());
        try std.testing.expectEqualSlices(u8, source.ip6.bytes[0..15], peer.ip6.bytes[0..15]);
    }
    try expect_rotation(&server, &workspace, .{
        .source = source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    });
    var extra: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&extra);
    try writer.writeAll("9:info_hash20:012345678901234567891:z170:");
    try writer.splatByteAll('x', 170);
    const padded = try test_query("get_peers", writer.buffered(), &request);
    const complete = (try server.handle(.{
        .source = source,
        .packet = padded,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    const all = try message.decode(try message.envelope(complete, &workspace.nodes), .{
        .contacts = &.{},
        .peers = &workspace.peers,
    });
    try std.testing.expectEqual(@as(usize, 16), all.success.peers.len);
    try std.testing.expect(complete.len <= padded.len * 3);
}

test "DHT server protocol: output and alias bounds precede mutation" {
    var server = test_server();
    var workspace: Workspace = .{};
    var output: [512]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, test_handle(
        &server,
        &workspace,
        ping_query,
        output[0..511],
    ));
    @memcpy(output[0..ping_query.len], ping_query);
    try std.testing.expectError(error.BufferOverlap, test_handle(
        &server,
        &workspace,
        output[0..ping_query.len],
        &output,
    ));
}

fn expect_rotation(server: *Server, workspace: *Workspace, options: Options) !void {
    var seen: [16]bool = @splat(false);
    for (0..16) |_| {
        const reply = try server.handle(options, workspace) orelse return error.MissingReply;
        const decoded = try message.decode(try message.envelope(reply, &workspace.nodes), .{
            .contacts = &.{},
            .peers = &workspace.peers,
        });
        if (decoded != .success) return error.UnexpectedReply;
        try std.testing.expect(reply.len <= options.packet.len * 3);
        for (decoded.success.peers) |peer| {
            const index = peer.ip6.bytes[15];
            try std.testing.expect(index >= 1 and index <= seen.len);
            seen[index - 1] = true;
        }
    }
    for (seen) |value| try std.testing.expect(value);
}

test "DHT server protocol: bounded hostile packet fuzz" {
    try std.testing.fuzz({}, fuzz_protocol, .{});
}

test "DHT server protocol: parser and retained state cannot alias caller input or output" {
    var server = test_server();
    var workspace: Workspace = .{};
    var output: [512]u8 = @splat(0xa5);
    const parser_bytes = std.mem.asBytes(&workspace);
    const state_bytes = std.mem.asBytes(&server);
    @memcpy(parser_bytes[0..ping_query.len], ping_query);
    try std.testing.expectError(error.BufferOverlap, test_handle(
        &server,
        &workspace,
        parser_bytes[0..ping_query.len],
        &output,
    ));
    try std.testing.expectEqualSlices(u8, ping_query, parser_bytes[0..ping_query.len]);
    for ([_][]u8{ parser_bytes, state_bytes }) |alias| {
        try std.testing.expectError(error.BufferOverlap, test_handle(
            &server,
            &workspace,
            ping_query,
            alias[0..512],
        ));
    }
    @memcpy(state_bytes[0..ping_query.len], ping_query);
    try std.testing.expectError(error.BufferOverlap, test_handle(
        &server,
        &workspace,
        state_bytes[0..ping_query.len],
        &output,
    ));
    try std.testing.expectEqualSlices(u8, ping_query, state_bytes[0..ping_query.len]);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}

fn fuzz_protocol(_: void, smith: *std.testing.Smith) !void {
    var server = test_server();
    var workspace: Workspace = .{};
    var packet: [4097]u8 = undefined;
    const mode = smith.index(4);
    const vector = if (mode == 3)
        "d1:ad2:id20:abcdefghijklmnopqrst9:info_hash20:01234567890123456789" ++
            "e1:q9:get_peers1:t2:aa1:y1:qe"
    else
        ping_query;
    const length = if (mode == 0) smith.index(packet.len + 1) else vector.len;
    if (mode == 0) {
        for (packet[0..length]) |*byte| byte.* = smith.value(u8);
    } else {
        @memcpy(packet[0..length], vector);
        if (mode == 2) packet[smith.index(length)] = smith.value(u8);
    }
    var output: [512]u8 = undefined;
    const reply = try server.handle(.{
        .source = test_source,
        .packet = packet[0..length],
        .now_ms = 1000,
        .output = &output,
    }, &workspace) orelse return;
    try std.testing.expect(reply.len <= response_bytes_max);
    _ = try message.envelope(reply, &workspace.nodes);
}

const StackTask = struct {
    failure: ?anyerror = null,

    fn run(self: *StackTask) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(_: *StackTask) !void {
        var server = test_server();
        var workspace: Workspace = .{};
        var output: [512]u8 = undefined;
        _ = try test_handle(&server, &workspace, ping_query, &output);
    }
};

test "DHT server protocol: actual bounded 256KiB worker stack" {
    var task: StackTask = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackTask.run, .{&task});
    thread.join();
    if (task.failure) |err| return err;
}

test "DHT server protocol: transaction widths legacy IDs and unknown extensions" {
    var server = test_server();
    var workspace: Workspace = .{};
    var input: [512]u8 = undefined;
    var output: [512]u8 = undefined;
    for ([_][]const u8{ "x", "\x00\x01\x02\x03\xfc\xfd\xfe\xff" }) |transaction| {
        var writer: Io.Writer = .fixed(&input);
        try writer.writeAll("d1:ad2:id20:");
        try writer.splatByteAll(0, 20);
        try writer.writeAll("1:zi42ee1:q4:ping2:roi1e1:t");
        try byte_string(&writer, transaction);
        try writer.writeAll("1:y1:qe");
        const reply = (try server.handle(.{
            .source = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 1 }, .port = 6999 } },
            .packet = writer.buffered(),
            .now_ms = 1000,
            .output = &output,
        }, &workspace)).?;
        const parsed = try message.envelope(reply, &workspace.nodes);
        try std.testing.expectEqualSlices(u8, transaction, parsed.transaction);
        const kind = try string(parsed.tree, parsed.tree.root_index, "y");
        try std.testing.expectEqualStrings("r", kind);
    }
}

test "DHT server protocol: full hash bucket maps to server error without eviction" {
    var server = test_server();
    var workspace: Workspace = .{};
    const token = server.peers.token(1000, test_source);
    for (0..16) |i| {
        try server.peers.announce(.{
            .source = test_source,
            .info_hash = test_hash,
            .port = @intCast(1000 + i),
            .token = &token,
            .now_ms = 1000,
        });
    }
    var extra: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&extra);
    try writer.writeAll("9:info_hash20:012345678901234567894:porti9999e5:token24:");
    try writer.writeAll(&token);
    var input: [512]u8 = undefined;
    const query = try test_query("announce_peer", writer.buffered(), &input);
    try test_failure(&server, &workspace, query, 202);
    const peers = try server.peers.lookup(.{
        .info_hash = test_hash,
        .ipv6 = false,
        .now_ms = 1000,
        .output = &workspace.peers,
    });
    try std.testing.expectEqual(@as(usize, 16), peers.len);
    for (peers) |peer| try std.testing.expect(peer.getPort() != 9999);
}

test "DHT server protocol: strict port token and want argument bounds" {
    var server = test_server();
    var workspace: Workspace = .{};
    var input: [1024]u8 = undefined;
    const extras = [_][]const u8{
        "9:info_hash20:012345678901234567894:porti0e5:token0:",
        "9:info_hash20:012345678901234567894:porti65536e5:token0:",
        "9:info_hash20:012345678901234567894:porti-1e5:token0:",
        "12:implied_porti-1e9:info_hash20:012345678901234567895:token0:",
        "12:implied_port1:x9:info_hash20:012345678901234567895:token0:",
        "9:info_hash20:012345678901234567894:porti1e5:tokeni1e",
        "9:info_hash20:012345678901234567894:porti1e5:token0:",
    };
    for (extras) |extra| {
        const query = try test_query("announce_peer", extra, &input);
        try test_failure(&server, &workspace, query, 203);
    }
    const query = try test_query("find_node", "6:target20:012345678901234567894:wantli4ee", &input);
    try test_failure(&server, &workspace, query, 203);
    var oversized: [400]u8 = undefined;
    var writer: Io.Writer = .fixed(&oversized);
    try writer.writeAll("9:info_hash20:012345678901234567894:porti1e5:token257:");
    try writer.splatByteAll(0, 257);
    const token_query = try test_query("announce_peer", writer.buffered(), &input);
    try test_failure(&server, &workspace, token_query, 203);
}

const item_message = @import("item_message.zig");
const mutable_item = @import("mutable_item.zig");
const Ed25519 = std.crypto.sign.Ed25519;

const ItemHarness = struct {
    server: Server,
    workspace: Workspace = .{},
    store: items.Store = .{},
    request: [output_bytes_max]u8 = undefined,
    output: [output_bytes_max]u8 = undefined,
    replies: [512]bencode.Node = undefined,

    fn send(self: *ItemHarness, packet: []const u8) !message.Envelope {
        const reply = try self.server.handle(.{
            .source = test_source,
            .packet = packet,
            .now_ms = 1000,
            .output = &self.output,
            .items = &self.store,
        }, &self.workspace) orelse return error.UnexpectedDrop;
        return message.envelope(reply, &self.replies);
    }

    fn token(self: *ItemHarness) [store.token_bytes]u8 {
        return self.server.peers.token(1000, test_source);
    }

    fn get(self: *ItemHarness, target: [20]u8, seq: ?i64, salt: []const u8) !item_message.Found {
        const issued = self.token();
        return self.get_with_token(.{ .target = target, .seq = seq, .salt = salt }, &issued);
    }

    const GetCase = struct { target: [20]u8, seq: ?i64 = null, salt: []const u8 = "" };

    fn get_with_token(self: *ItemHarness, case: GetCase, issued: []const u8) !item_message.Found {
        const target = case.target;
        const salt = case.salt;
        var packet: [256]u8 = undefined;
        const query = try item_message.encode_get(.{
            .id = test_id,
            .target = target,
            .transaction = "item".*,
            .ipv6 = false,
            .seq = case.seq,
            .token = issued,
        }, &packet);
        const response = try item_message.decode_get(try self.send(query), .{
            .target = target,
            .salt = salt,
            .contacts = &self.workspace.contacts,
        });
        return response.success;
    }

    fn put(self: *ItemHarness, options: item_message.Put) !?u16 {
        const query = try item_message.encode_put(options, &self.request);
        const parsed = try self.send(query);
        const response = try message.decode_announce(parsed);
        return if (response == .failure) response.failure.code else null;
    }
};

fn item_harness() !*ItemHarness {
    const harness = try std.testing.allocator.create(ItemHarness);
    in_place.assign_defaults_except(@TypeOf(harness.*), harness, &.{"server"});
    harness.server = test_server();
    return harness;
}

test "BEP44 server: immutable put requires write token and get returns content" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    const token = harness.token();
    const value = "12:Hello World!";
    const target = mutable_item.immutable_target(value);
    try std.testing.expect((try harness.get(target, null, "")).item == null);
    try std.testing.expect(!harness.workspace.extended);
    var put: item_message.Put = .{
        .id = test_id,
        .token = "wrong",
        .value = value,
        .transaction = "item".*,
    };
    try std.testing.expectEqual(@as(?u16, 203), try harness.put(put));
    put.token = &token;
    try std.testing.expectEqual(@as(?u16, null), try harness.put(put));
    const found = try harness.get(target, null, "");
    try std.testing.expectEqualStrings(value, found.item.?.value);
    try std.testing.expect(harness.workspace.extended);
    var large: [mutable_item.value_bytes_max + 8]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&large, "{d}:", .{mutable_item.value_bytes_max});
    @memset(large[prefix.len..], 'x');
    const too_large = large[0 .. prefix.len + mutable_item.value_bytes_max];
    var packet: [output_bytes_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&packet);
    try writer.writeAll("d1:ad2:id20:abcdefghijklmnopqrst5:token24:");
    try writer.writeAll(&token);
    try writer.writeAll("1:v");
    try writer.writeAll(too_large);
    try writer.writeAll("e1:q3:put1:t4:item1:y1:qe");
    const parsed = try harness.send(writer.buffered());
    try std.testing.expectEqual(@as(u16, 205), (try message.decode_announce(parsed)).failure.code);
}

fn signed_put(
    key_pair: Ed25519.KeyPair,
    token: []const u8,
    seq: i64,
    value: []const u8,
) !item_message.Put {
    const signed: mutable_item.Signed = .{ .salt = "s", .seq = seq, .value = value };
    return .{
        .id = test_id,
        .token = token,
        .value = value,
        .transaction = "item".*,
        .signing = .{
            .key = key_pair.public_key.toBytes(),
            .signature = try mutable_item.sign(key_pair, signed),
            .seq = seq,
            .salt = "s",
        },
    };
}

test "BEP44 server: mutable put enforces signature seq cas and salt errors" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    const token = harness.token();
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(9));
    const target = mutable_item.mutable_target(key_pair.public_key.toBytes(), "s");
    const first = try signed_put(key_pair, &token, 2, "1:a");
    try std.testing.expectEqual(@as(?u16, null), try harness.put(first));
    const stale = try signed_put(key_pair, &token, 1, "1:b");
    try std.testing.expectEqual(@as(?u16, 302), try harness.put(stale));
    var cas = try signed_put(key_pair, &token, 3, "1:c");
    cas.signing.?.cas = 1;
    try std.testing.expectEqual(@as(?u16, 301), try harness.put(cas));
    var forged = try signed_put(key_pair, &token, 3, "1:c");
    forged.value = "1:d";
    try std.testing.expectEqual(@as(?u16, 206), try harness.put(forged));
    cas.signing.?.cas = 2;
    try std.testing.expectEqual(@as(?u16, null), try harness.put(cas));
    const found = try harness.get(target, null, "s");
    try std.testing.expectEqualStrings("1:c", found.item.?.value);
    try std.testing.expectEqual(@as(?i64, 3), found.item.?.seq);
    const current = try harness.get(target, 3, "s");
    try std.testing.expectEqual(@as(?i64, 3), current.item.?.seq);
    try std.testing.expectEqualStrings("", current.item.?.value);
    try std.testing.expect(!harness.workspace.extended);
    var packet: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&packet);
    try writer.writeAll("d1:ad2:id20:abcdefghijklmnopqrst1:k32:");
    try writer.splatByteAll(1, 32);
    try writer.writeAll("4:salt65:");
    try writer.splatByteAll('s', 65);
    try writer.writeAll("3:seqi1e3:sig64:");
    try writer.splatByteAll(2, 64);
    try writer.writeAll("5:token24:");
    try writer.writeAll(&token);
    try writer.writeAll("1:vi1ee1:q3:put1:t4:item1:y1:qe");
    const parsed = try harness.send(writer.buffered());
    try std.testing.expectEqual(@as(u16, 207), (try message.decode_announce(parsed)).failure.code);
}

test "BEP44 server: missing item storage and short output refuse explicitly" {
    var server = test_server();
    var workspace: Workspace = .{};
    var request: [512]u8 = undefined;
    const token = server.peers.token(1000, test_source);
    const query = try item_message.encode_put(.{
        .id = test_id,
        .token = &token,
        .value = "i1e",
        .transaction = "aa\x00\x00".*,
    }, &request);
    var output: [512]u8 = undefined;
    const reply = (try server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    const parsed = try message.envelope(reply, &workspace.nodes);
    try std.testing.expectEqual(@as(u16, 202), (try message.decode_announce(parsed)).failure.code);
}

test "BEP33 server: scrape filters precede id and noseed filters values" {
    var server = test_server();
    var workspace: Workspace = .{};
    const seed: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 5 }, .port = 6881 } };
    const leech: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 6 }, .port = 6881 } };
    for ([_]Io.net.IpAddress{ seed, leech }, 0..) |address, index| {
        const token = server.peers.token(1000, address);
        try server.peers.announce(.{
            .source = address,
            .info_hash = test_hash,
            .port = 6881,
            .token = &token,
            .now_ms = 1000,
            .seed = index == 0,
        });
    }
    var request: [256]u8 = undefined;
    const source_token = server.peers.token(1000, test_source);
    const query = try scrape_bloom.encode_query(.{
        .id = test_id,
        .info_hash = test_hash,
        .transaction = "scrp".*,
        .ipv6 = false,
        .exclude_seeds = true,
        .token = &source_token,
    }, &request);
    var output: [output_bytes_max]u8 = undefined;
    const reply = (try server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    try std.testing.expect(workspace.extended);
    const parsed = try message.envelope(reply, &workspace.nodes);
    const result = parsed.tree.get(parsed.tree.root_index, "r").?;
    const scrape = (try scrape_bloom.decode_fields(parsed.tree, result)).?;
    try std.testing.expect(scrape.seeds.contains_ip_bytes(&seed.ip4.bytes));
    try std.testing.expect(scrape.peers.contains_ip_bytes(&leech.ip4.bytes));
    const decoded = try message.decode(parsed, .{ .contacts = &.{}, .peers = &workspace.peers });
    try std.testing.expectEqual(@as(usize, 1), decoded.success.peers.len);
    try std.testing.expectEqualSlices(u8, &leech.ip4.bytes, &decoded.success.peers[0].ip4.bytes);
    const invalid_extra = "9:info_hash20:012345678901234567896:scrapei2e";
    const invalid = try test_query("get_peers", invalid_extra, &request);
    try test_failure(&server, &workspace, invalid, 203);
}

test "BEP51 server: sample_infohashes reports interval num and rotating samples" {
    var server = test_server();
    var workspace: Workspace = .{};
    for (1..4) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 203, 0, 113, @intCast(index) },
            .port = 6881,
        } };
        const token = server.peers.token(1000, address);
        try server.peers.announce(.{
            .source = address,
            .info_hash = @splat(@intCast(index)),
            .port = 6881,
            .token = &token,
            .now_ms = 1000,
        });
    }
    var request: [256]u8 = undefined;
    const source_token = server.peers.token(1000, test_source);
    const query = try sampling.encode_query(.{
        .id = test_id,
        .target = test_hash,
        .transaction = "smpl".*,
        .ipv6 = false,
        .token = &source_token,
    }, &request);
    var output: [output_bytes_max]u8 = undefined;
    const reply = (try server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    const parsed = try message.envelope(reply, &workspace.nodes);
    const response = try sampling.decode_response(parsed, &workspace.contacts);
    try std.testing.expectEqual(sampling.interval_s_default, response.success.interval_s);
    try std.testing.expectEqual(@as(u64, 3), response.success.total);
    try std.testing.expectEqual(@as(usize, 3), response.success.samples.len);
    try std.testing.expect(workspace.extended);
    try std.testing.expectEqual(@as(usize, 3), server.sample_offset);
    const missing = try test_query("sample_infohashes", "", &request);
    try test_failure(&server, &workspace, missing, 203);
}

test "BEP51 server: configured sample interval and sample count shape the reply" {
    var server = test_server();
    server.sample_interval_s = 600;
    server.samples_limit = 2;
    var workspace: Workspace = .{};
    for (1..5) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 203, 0, 113, @intCast(index) },
            .port = 6881,
        } };
        const token = server.peers.token(1000, address);
        try server.peers.announce(.{
            .source = address,
            .info_hash = @splat(@intCast(index)),
            .port = 6881,
            .token = &token,
            .now_ms = 1000,
        });
    }
    var request: [256]u8 = undefined;
    const source_token = server.peers.token(1000, test_source);
    const query = try sampling.encode_query(.{
        .id = test_id,
        .target = test_hash,
        .transaction = "smpl".*,
        .ipv6 = false,
        .token = &source_token,
    }, &request);
    var output: [output_bytes_max]u8 = undefined;
    const reply = (try server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    const parsed = try message.envelope(reply, &workspace.nodes);
    const response = try sampling.decode_response(parsed, &workspace.contacts);
    try std.testing.expectEqual(@as(u32, 600), response.success.interval_s);
    try std.testing.expectEqual(@as(u64, 4), response.success.total);
    try std.testing.expectEqual(@as(usize, 2), response.success.samples.len);
}

test "BEP45 server: get honours want for both address families" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    const query = try test_query(
        "get",
        "6:target20:012345678901234567894:wantl2:n42:n6e",
        &harness.request,
    );
    const parsed = try harness.send(query);
    const result = parsed.tree.get(parsed.tree.root_index, "r").?;
    try std.testing.expect(parsed.tree.get(result, "nodes") != null);
    try std.testing.expect(parsed.tree.get(result, "nodes6") != null);
    try std.testing.expect(parsed.tree.get(result, "token") != null);
}

test "BEP44 server: largest mutable item response fits output beside routing contacts" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try populate_table(table, false);
    var value: [mutable_item.value_bytes_max]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&value, "{d}:", .{value.len - 4});
    @memset(value[prefix.len..], 'z');
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(4));
    const salt: [mutable_item.salt_bytes_max]u8 = @splat('q');
    const seq = std.math.maxInt(i64);
    _ = try harness.store.put_mutable(.{
        .key = key_pair.public_key.toBytes(),
        .signature = try mutable_item.sign(key_pair, .{
            .salt = &salt,
            .seq = seq,
            .value = &value,
        }),
        .seq = seq,
        .salt = &salt,
        .value = &value,
        .now_ms = 1000,
    });
    const target = mutable_item.mutable_target(key_pair.public_key.toBytes(), &salt);
    var packet: [256]u8 = undefined;
    const token = harness.token();
    const query = try item_message.encode_get(.{
        .id = test_id,
        .target = target,
        .transaction = "item".*,
        .ipv6 = false,
        .token = &token,
    }, &packet);
    const reply = (try harness.server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &harness.output,
        .routing = table,
        .items = &harness.store,
    }, &harness.workspace)).?;
    try std.testing.expect(reply.len <= output_bytes_max);
    const response = try item_message.decode_get(try message.envelope(reply, &harness.replies), .{
        .target = target,
        .salt = &salt,
        .contacts = &harness.workspace.contacts,
    });
    try std.testing.expectEqualSlices(u8, &value, response.success.item.?.value);
    try std.testing.expect(response.success.contacts.len > 0);
}

test "DHT amplification: unverified get withholds v but keeps token nodes and seq" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    var value: [600]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&value, "{d}:", .{value.len - 4});
    @memset(value[prefix.len..], 'w');
    const target = try harness.store.put_immutable(.{ .value = &value, .now_ms = 1000 });
    var packet: [256]u8 = undefined;
    const query = try item_message.encode_get(.{
        .id = test_id,
        .target = target,
        .transaction = "item".*,
        .ipv6 = false,
    }, &packet);
    const parsed = try harness.send(query);
    try std.testing.expect(!harness.workspace.extended);
    try std.testing.expect(harness.workspace.withheld);
    const response = try item_message.decode_get(parsed, .{
        .target = target,
        .contacts = &harness.workspace.contacts,
    });
    try std.testing.expect(response.success.item == null);
    try std.testing.expectEqual(@as(usize, store.token_bytes), response.success.token.len);
    const result = parsed.tree.get(parsed.tree.root_index, "r").?;
    try std.testing.expect(parsed.tree.get(result, "nodes") != null);
    const wrong = try harness.get_with_token(.{ .target = target }, "forged-token-forged-tok!");
    try std.testing.expect(wrong.item == null);
    const issued = try harness.get_with_token(.{ .target = target }, response.success.token);
    try std.testing.expectEqualSlices(u8, &value, issued.item.?.value);
    try std.testing.expect(harness.workspace.extended);
}

test "DHT amplification: unverified mutable get keeps seq and recent responders are verified" {
    const harness = try item_harness();
    defer std.testing.allocator.destroy(harness);
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(8));
    const signature = try mutable_item.sign(key_pair, .{ .salt = "", .seq = 7, .value = "1:m" });
    _ = try harness.store.put_mutable(.{
        .key = key_pair.public_key.toBytes(),
        .signature = signature,
        .seq = 7,
        .salt = "",
        .value = "1:m",
        .now_ms = 1000,
    });
    const target = mutable_item.mutable_target(key_pair.public_key.toBytes(), "");
    const unverified = try harness.get_with_token(.{ .target = target }, "");
    try std.testing.expectEqual(@as(?i64, 7), unverified.item.?.seq);
    try std.testing.expect(unverified.item.?.key == null);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    table.init(.{ .node_id = @splat(0x7f), .ipv6 = false, .now_ms = 0 });
    const contact: message.Contact = .{ .id = @splat(0x01), .address = test_source };
    _ = try table.admit(.{ .contact = contact, .now_ms = 900 });
    try std.testing.expect(responded_recently(table, test_source, 1000));
    try std.testing.expect(!responded_recently(table, test_source, 900 + routing.good_interval_ms));
    const other: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 6882 } };
    try std.testing.expect(!responded_recently(table, other, 1000));
    var packet: [256]u8 = undefined;
    const query = try item_message.encode_get(.{
        .id = test_id,
        .target = target,
        .transaction = "item".*,
        .ipv6 = false,
    }, &packet);
    const reply = (try harness.server.handle(.{
        .source = test_source,
        .packet = query,
        .now_ms = 1000,
        .output = &harness.output,
        .routing = table,
        .items = &harness.store,
    }, &harness.workspace)).?;
    try std.testing.expect(harness.workspace.extended);
    try std.testing.expect(std.mem.indexOf(u8, reply, "1:v1:m") != null);
}

test "DHT amplification: unverified scrape and samples stay within three times the query" {
    var server = test_server();
    var workspace: Workspace = .{};
    for (1..21) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 203, 0, 113, @intCast(index) },
            .port = 6881,
        } };
        const token = server.peers.token(1000, address);
        try server.peers.announce(.{
            .source = address,
            .info_hash = @splat(@intCast(index)),
            .port = 6881,
            .token = &token,
            .now_ms = 1000,
        });
    }
    var request: [256]u8 = undefined;
    var output: [output_bytes_max]u8 = undefined;
    const scrape_query = try scrape_bloom.encode_query(.{
        .id = test_id,
        .info_hash = @splat(1),
        .transaction = "scrp".*,
        .ipv6 = false,
    }, &request);
    const scrape_reply = (try server.handle(.{
        .source = test_source,
        .packet = scrape_query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    try std.testing.expect(workspace.withheld and !workspace.extended);
    try std.testing.expect(scrape_reply.len <= scrape_query.len * 3);
    try std.testing.expect(std.mem.indexOf(u8, scrape_reply, "BFsd") == null);
    try std.testing.expect(std.mem.indexOf(u8, scrape_reply, "5:token24:") != null);
    const sample_query = try sampling.encode_query(.{
        .id = test_id,
        .target = test_hash,
        .transaction = "smpl".*,
        .ipv6 = false,
    }, &request);
    const sample_reply = (try server.handle(.{
        .source = test_source,
        .packet = sample_query,
        .now_ms = 1000,
        .output = &output,
    }, &workspace)).?;
    try std.testing.expect(workspace.withheld and !workspace.extended);
    try std.testing.expect(sample_reply.len <= sample_query.len * 3);
    const parsed = try message.envelope(sample_reply, &workspace.nodes);
    const samples = try sampling.decode_response(parsed, &workspace.contacts);
    try std.testing.expect(samples.success.samples.len < 20);
    try std.testing.expectEqual(@as(usize, store.token_bytes), samples.success.token.len);
}
