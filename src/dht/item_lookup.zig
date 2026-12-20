const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const item_message = @import("item_message.zig");
const mutable_item = @import("mutable_item.zig");
const driver = @import("query_driver.zig");

pub const nodes_max = driver.nodes_max;
pub const closest_max = driver.closest_max;
pub const Kind = enum { immutable, mutable };
pub const Signing = item_message.Signing;

pub const GetOptions = struct {
    node_id: [20]u8,
    target: [20]u8,
    kind: Kind,
    salt: []const u8 = "",
    seq_min: ?i64 = null,
    seeds: driver.Seeds,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub const Item = struct {
    value: []const u8,
    seq: ?i64,
    key: ?[mutable_item.key_bytes]u8,
    signature: ?[mutable_item.signature_bytes]u8,
};

const Stored = struct {
    value_len: u16,
    seq: ?i64,
    key: ?[mutable_item.key_bytes]u8,
    signature: ?[mutable_item.signature_bytes]u8,
};

pub const PutOptions = struct {
    value: []const u8,
    signing: ?Signing = null,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub const PutResult = struct {
    attempted: u8,
    acknowledged: u8,
    rejected: u8,
    failure_code: ?u16,
};

pub const Workspace = struct {
    candidates: driver.Candidates = .{},
    buffers: driver.Buffers = .{},
    tokens: [nodes_max]driver.Token = @splat(.{}),
    retried: [nodes_max]bool = @splat(false),
    node_id: [20]u8 = @splat(0),
    target: [20]u8 = @splat(0),
    kind: Kind = .immutable,
    salt: [mutable_item.salt_bytes_max]u8 = undefined,
    salt_len: u8 = 0,
    seq_min: ?i64 = null,
    ready: bool = false,
    value: [mutable_item.value_bytes_max]u8 = undefined,
    stored: ?Stored = null,
    writers: driver.Candidates = .{},
    writer_sources: [closest_max]u8 = undefined,
    put_codes: [closest_max]?u16 = @splat(null),
    acknowledged: u8 = 0,
    rejected: u8 = 0,

    pub fn item(self: *const Workspace) ?Item {
        const stored = self.stored orelse return null;
        return .{
            .value = self.value[0..stored.value_len],
            .seq = stored.seq,
            .key = stored.key,
            .signature = stored.signature,
        };
    }

    fn salt_bytes(self: *const Workspace) []const u8 {
        return self.salt[0..self.salt_len];
    }

    fn begin(self: *Workspace, options: GetOptions) void {
        self.tokens = @splat(.{});
        self.retried = @splat(false);
        self.node_id = options.node_id;
        self.target = options.target;
        self.kind = options.kind;
        @memcpy(self.salt[0..options.salt.len], options.salt);
        self.salt_len = @intCast(options.salt.len);
        self.seq_min = options.seq_min;
        self.ready = false;
        self.stored = null;
    }
};

pub fn get(io: Io, options: GetOptions, workspace: *Workspace) !Item {
    const socket = try driver.bind(io, try driver.family(options.seeds));
    defer socket.close(io);
    return get_with_socket(io, options, socket, workspace);
}

pub fn get_with_socket(
    io: Io,
    options: GetOptions,
    socket: Io.net.Socket,
    workspace: *Workspace,
) !Item {
    try validate_get(options);
    try driver.validate(io, options.timing, options.seeds);
    workspace.begin(options);
    try driver.seed(&workspace.candidates, options.seeds, options.node_id, socket);
    var handler: GetHandler = .{ .workspace = workspace, .ipv6 = socket.address == .ip6 };
    var search: driver.Driver = .{
        .io = io,
        .socket = socket,
        .config = .{
            .node_id = options.node_id,
            .target = options.target,
            .timing = options.timing,
            .converge = true,
            .transaction_seed = driver.transaction_seed(io, options.transaction_seed),
        },
        .candidates = &workspace.candidates,
        .buffers = &workspace.buffers,
    };
    const finish = try search.run(&handler);
    workspace.ready = true;
    if (workspace.item()) |found| return found;
    return if (finish == .deadline) error.Timeout else error.DhtItemNotFound;
}

fn validate_get(options: GetOptions) !void {
    if (options.salt.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (options.kind == .immutable and options.salt.len != 0) return error.DhtItemKindMismatch;
    if (options.kind == .immutable and options.seq_min != null) return error.DhtItemKindMismatch;
    if (options.seq_min) |seq| if (seq < 0) return error.DhtItemSequenceInvalid;
}

const GetHandler = struct {
    workspace: *Workspace,
    ipv6: bool,

    pub fn encode(self: *GetHandler, index: u8, transaction: [4]u8, output: []u8) !?[]const u8 {
        const workspace = self.workspace;
        const token = if (workspace.retried[index]) workspace.tokens[index].slice() else "";
        return try item_message.encode_get(.{
            .id = workspace.node_id,
            .target = workspace.target,
            .transaction = transaction,
            .ipv6 = self.ipv6,
            .seq = workspace.seq_min,
            .token = token,
        }, output);
    }

    pub fn reset(self: *GetHandler, index: u8) void {
        self.workspace.tokens[index] = .{};
        self.workspace.retried[index] = false;
    }

    pub fn receive(self: *GetHandler, reply: driver.Reply) !driver.Result {
        const workspace = self.workspace;
        const response = item_message.decode_get(reply.parsed, .{
            .target = workspace.target,
            .salt = workspace.salt_bytes(),
            .contacts = reply.contacts,
        }) catch |err| return .{ .outcome = driver.decode_failure(err) };
        if (response == .failure) return .{ .outcome = .failed };
        const found = response.success;
        if (!driver.accept_identity(&workspace.candidates, .{
            .node_id = workspace.node_id,
            .index = reply.index,
            .address = reply.address,
            .id = found.id,
        })) return .{ .outcome = .failed };
        workspace.tokens[reply.index].store(found.token);
        if (found.item) |value| {
            const mutable = value.key != null;
            if (mutable and workspace.kind != .mutable) return .{ .outcome = .failed };
            if (!mutable and value.seq == null and workspace.kind != .immutable)
                return .{ .outcome = .failed };
        }
        const complete = if (found.item) |value| self.consider(value) else false;
        if (!complete and self.withheld(found.item) and !workspace.retried[reply.index] and
            workspace.tokens[reply.index].valid)
        {
            workspace.retried[reply.index] = true;
            return .{ .outcome = .retry, .contacts = found.contacts };
        }
        return .{ .outcome = .done, .contacts = found.contacts };
    }

    fn withheld(self: *const GetHandler, value: ?item_message.Value) bool {
        const partial = value orelse return true;
        const seq = partial.seq orelse return true;
        const seq_min = self.workspace.seq_min orelse return true;
        return seq > seq_min;
    }

    fn consider(self: *GetHandler, value: item_message.Value) bool {
        const workspace = self.workspace;
        const mutable = value.key != null;
        if (!mutable and value.seq != null) return false;
        if (mutable) {
            const seq = value.seq.?;
            if (workspace.seq_min) |minimum| if (seq <= minimum) return true;
            if (workspace.stored) |stored| if (stored.seq.? >= seq) return true;
        } else if (workspace.stored != null) return true;
        @memcpy(workspace.value[0..value.value.len], value.value);
        workspace.stored = .{
            .value_len = @intCast(value.value.len),
            .seq = value.seq,
            .key = value.key,
            .signature = value.signature,
        };
        return true;
    }
};

pub fn put(io: Io, options: PutOptions, workspace: *Workspace) !PutResult {
    if (!workspace.ready) return error.DhtItemLookupRequired;
    const tag = std.meta.activeTag(workspace.candidates.records[0].address);
    const socket = try driver.bind(io, tag);
    defer socket.close(io);
    return put_with_socket(io, options, socket, workspace);
}

pub fn put_with_socket(
    io: Io,
    options: PutOptions,
    socket: Io.net.Socket,
    workspace: *Workspace,
) !PutResult {
    if (!workspace.ready) return error.DhtItemLookupRequired;
    try validate_put(options, workspace);
    try driver.validate_timing(io, options.timing);
    const attempted = try select_writers(workspace, socket);
    var handler: PutHandler = .{ .workspace = workspace, .options = options };
    var exchange: driver.Driver = .{
        .io = io,
        .socket = socket,
        .config = .{
            .node_id = workspace.node_id,
            .target = workspace.target,
            .timing = options.timing,
            .converge = false,
            .transaction_seed = driver.transaction_seed(io, options.transaction_seed),
        },
        .candidates = &workspace.writers,
        .buffers = &workspace.buffers,
    };
    _ = try exchange.run(&handler);
    return put_result(workspace, attempted);
}

fn put_result(workspace: *const Workspace, attempted: u8) !PutResult {
    var failure_code: ?u16 = null;
    for (workspace.put_codes[0..attempted]) |code| {
        if (code) |value| failure_code = value;
    }
    const result: PutResult = .{
        .attempted = attempted,
        .acknowledged = workspace.acknowledged,
        .rejected = workspace.rejected,
        .failure_code = failure_code,
    };
    if (result.acknowledged != 0) return result;
    const code = failure_code orelse return error.Timeout;
    return switch (code) {
        301 => error.DhtItemCasMismatch,
        302 => error.DhtItemSequenceStale,
        else => error.DhtItemPutRejected,
    };
}

fn validate_put(options: PutOptions, workspace: *Workspace) !void {
    if (options.value.len == 0) return error.InvalidDhtItemValue;
    if (options.value.len > mutable_item.value_bytes_max) return error.DhtItemValueTooLarge;
    _ = bencode.parse_with_buffer(options.value, &workspace.buffers.parser_nodes, .{}) catch
        return error.InvalidDhtItemValue;
    const signing = options.signing orelse {
        if (workspace.kind != .immutable) return error.DhtItemKindMismatch;
        const target = mutable_item.immutable_target(options.value);
        if (!std.mem.eql(u8, &target, &workspace.target)) return error.DhtItemTargetMismatch;
        return;
    };
    if (workspace.kind != .mutable) return error.DhtItemKindMismatch;
    if (signing.salt.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (!std.mem.eql(u8, signing.salt, workspace.salt_bytes())) return error.DhtItemTargetMismatch;
    const target = mutable_item.mutable_target(signing.key, signing.salt);
    if (!std.mem.eql(u8, &target, &workspace.target)) return error.DhtItemTargetMismatch;
    if (signing.cas) |cas| if (cas < 0) return error.DhtItemSequenceInvalid;
    try mutable_item.verify(.{
        .key = signing.key,
        .signature = signing.signature,
        .signed = .{ .salt = signing.salt, .seq = signing.seq, .value = options.value },
    });
}

fn select_writers(workspace: *Workspace, socket: Io.net.Socket) !u8 {
    var eligible: [nodes_max]bool = undefined;
    for (&eligible, workspace.tokens) |*flag, token| flag.* = token.valid;
    var output: [closest_max]u8 = undefined;
    const selected = driver.closest(&workspace.candidates, workspace.target, &eligible, &output);
    if (selected.len == 0) return error.DhtItemNoWritableNodes;
    workspace.writers = .{};
    workspace.put_codes = @splat(null);
    workspace.acknowledged = 0;
    workspace.rejected = 0;
    const tag = std.meta.activeTag(socket.address);
    for (selected) |source| {
        const record = workspace.candidates.records[source];
        if (std.meta.activeTag(record.address) != tag) return error.AddressFamilyUnsupported;
        workspace.writer_sources[workspace.writers.len] = source;
        try workspace.writers.add(record.address, record.id);
    }
    return workspace.writers.len;
}

const PutHandler = struct {
    workspace: *Workspace,
    options: PutOptions,

    pub fn encode(self: *PutHandler, index: u8, transaction: [4]u8, output: []u8) !?[]const u8 {
        const workspace = self.workspace;
        const source = workspace.writer_sources[index];
        return try item_message.encode_put(.{
            .id = workspace.node_id,
            .token = workspace.tokens[source].slice(),
            .value = self.options.value,
            .transaction = transaction,
            .signing = self.options.signing,
        }, output);
    }

    pub fn reset(_: *PutHandler, _: u8) void {}

    pub fn receive(self: *PutHandler, reply: driver.Reply) !driver.Result {
        const workspace = self.workspace;
        const response = item_message.decode_put(reply.parsed) catch |err|
            return .{ .outcome = driver.decode_failure(err) };
        switch (response) {
            .failure => |failure| {
                workspace.put_codes[reply.index] = failure.code;
                workspace.rejected += 1;
                return .{ .outcome = .failed };
            },
            .success => |id| {
                if (!driver.accept_identity(&workspace.writers, .{
                    .node_id = workspace.node_id,
                    .index = reply.index,
                    .address = reply.address,
                    .id = id,
                })) return .{ .outcome = .failed };
                workspace.acknowledged += 1;
                return .{ .outcome = .done };
            },
        }
    }
};

const testing_node_id: [20]u8 = @splat(0x11);
const testing_peer_id: [20]u8 = @splat(0x22);

fn testing_workspace() !*Workspace {
    const workspace = try std.testing.allocator.create(Workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    return workspace;
}

fn testing_handler(workspace: *Workspace, options: GetOptions) !GetHandler {
    workspace.begin(options);
    try workspace.candidates.add(.{ .ip4 = .loopback(4000) }, null);
    _ = try workspace.candidates.take(options.target, .{
        .now_ms = 0,
        .timeout_ms = 1000,
        .transaction_seed = 0x74657374,
    });
    return .{ .workspace = workspace, .ipv6 = false };
}

fn testing_reply(workspace: *Workspace, bytes: []const u8) !driver.Reply {
    return .{
        .index = 0,
        .address = .{ .ip4 = .loopback(4000) },
        .parsed = try message.envelope(bytes, &workspace.buffers.parser_nodes),
        .contacts = &workspace.buffers.contacts,
    };
}

fn testing_get(target: [20]u8, kind: Kind) GetOptions {
    return .{
        .node_id = testing_node_id,
        .target = target,
        .kind = kind,
        .seeds = .{ .bootstrap = .{ .ip4 = .loopback(4000) } },
        .timing = .{ .deadline_ms = 0, .timeout_ms = 1000 },
    };
}

test "BEP44 item lookup: withheld value retries once with the issued token" {
    const workspace = try testing_workspace();
    defer std.testing.allocator.destroy(workspace);
    const value = "5:hello";
    const target = mutable_item.immutable_target(value);
    var handler = try testing_handler(workspace, testing_get(target, .immutable));
    const withheld = "d1:rd2:id20:" ++ testing_peer_id ++ "5:nodes0:5:token3:abce" ++
        "1:t4:test1:y1:re";
    const first = try handler.receive(try testing_reply(workspace, withheld));
    try std.testing.expectEqual(driver.Outcome.retry, first.outcome);
    var output: [256]u8 = undefined;
    const query = (try handler.encode(0, "test".*, &output)).?;
    try std.testing.expect(std.mem.indexOf(u8, query, "5:token3:abc") != null);
    const second = try handler.receive(try testing_reply(workspace, withheld));
    try std.testing.expectEqual(driver.Outcome.done, second.outcome);
    const full = "d1:rd2:id20:" ++ testing_peer_id ++ "5:nodes0:5:token3:abc1:v5:helloe" ++
        "1:t4:test1:y1:re";
    handler.reset(0);
    const third = try handler.receive(try testing_reply(workspace, full));
    try std.testing.expectEqual(driver.Outcome.done, third.outcome);
    try std.testing.expectEqualStrings(value, workspace.item().?.value);
}

fn mutable_reply(
    output: []u8,
    key_pair: std.crypto.sign.Ed25519.KeyPair,
    seq: i64,
    value: []const u8,
) ![]u8 {
    const signature = try mutable_item.sign(key_pair, .{ .salt = "", .seq = seq, .value = value });
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:rd2:id20:" ++ testing_peer_id ++ "1:k32:");
    try writer.writeAll(&key_pair.public_key.toBytes());
    try writer.print("5:nodes0:3:seqi{d}e3:sig64:", .{seq});
    try writer.writeAll(&signature);
    try writer.writeAll("5:token3:abc1:v");
    try writer.writeAll(value);
    try writer.writeAll("e1:t4:test1:y1:re");
    return output[0..writer.end];
}

test "BEP44 item lookup: mutable responses keep the highest verified sequence" {
    const workspace = try testing_workspace();
    defer std.testing.allocator.destroy(workspace);
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(3));
    const target = mutable_item.mutable_target(key_pair.public_key.toBytes(), "");
    var handler = try testing_handler(workspace, testing_get(target, .mutable));
    var output: [512]u8 = undefined;
    for ([_]i64{ 4, 9, 6 }) |seq| {
        const reply = try mutable_reply(&output, key_pair, seq, "1:x");
        _ = try handler.receive(try testing_reply(workspace, reply));
    }
    const found = workspace.item().?;
    try std.testing.expectEqual(@as(?i64, 9), found.seq);
    const forged_bytes = try mutable_reply(&output, key_pair, 12, "1:y");
    forged_bytes[std.mem.indexOf(u8, forged_bytes, "3:sig64:").? + 8] ^= 1;
    const forged = try handler.receive(try testing_reply(workspace, forged_bytes));
    try std.testing.expectEqual(driver.Outcome.failed, forged.outcome);
    try std.testing.expectEqual(@as(?i64, 9), workspace.item().?.seq);
    try std.testing.expectError(error.DhtItemKindMismatch, validate_get(.{
        .node_id = testing_node_id,
        .target = target,
        .kind = .immutable,
        .salt = "s",
        .seeds = .{},
        .timing = .{ .deadline_ms = 0, .timeout_ms = 1 },
    }));
}

test "BEP44 item put: lookup token target kind and signature are required first" {
    const workspace = try testing_workspace();
    defer std.testing.allocator.destroy(workspace);
    const options: PutOptions = .{
        .value = "5:hello",
        .timing = .{ .deadline_ms = 0, .timeout_ms = 1000 },
    };
    try std.testing.expectError(
        error.DhtItemLookupRequired,
        put(testing_io, options, workspace),
    );
    workspace.begin(testing_get(mutable_item.immutable_target("5:other"), .immutable));
    workspace.ready = true;
    try std.testing.expectError(error.DhtItemTargetMismatch, validate_put(options, workspace));
    workspace.target = mutable_item.immutable_target("5:hello");
    try validate_put(options, workspace);
    var invalid = options;
    invalid.value = "5:hel";
    try std.testing.expectError(error.InvalidDhtItemValue, validate_put(invalid, workspace));
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(5));
    var signed = options;
    signed.signing = .{
        .key = key_pair.public_key.toBytes(),
        .signature = @splat(0),
        .seq = 1,
    };
    try std.testing.expectError(error.DhtItemKindMismatch, validate_put(signed, workspace));
    workspace.kind = .mutable;
    workspace.target = mutable_item.mutable_target(key_pair.public_key.toBytes(), "");
    try std.testing.expectError(error.DhtItemSignatureInvalid, validate_put(signed, workspace));
    const socket: Io.net.Socket = .{ .handle = undefined, .address = .{ .ip4 = .loopback(1) } };
    try std.testing.expectError(error.DhtItemNoWritableNodes, select_writers(workspace, socket));
}
