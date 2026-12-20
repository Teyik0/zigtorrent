const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const message = @import("message.zig");
const sampling = @import("sample_infohashes.zig");
const driver = @import("query_driver.zig");

pub const nodes_max = driver.nodes_max;
pub const schedule_max = 256;
pub const infohashes_max = 1024;

pub const Options = struct {
    node_id: [20]u8,
    target: [20]u8,
    seeds: driver.Seeds,
    timing: driver.Timing,
    queries_max: u8 = nodes_max,
    transaction_seed: ?u32 = null,
};

pub const Crawl = struct {
    infohashes: []const [20]u8,
    added: u16,
    queried: u8,
    responded: u8,
    skipped: u8,
    full: bool,
};

pub const Schedule = struct {
    addresses: [schedule_max]Io.net.IpAddress = undefined,
    next_ms: [schedule_max]i64 = undefined,
    len: u16 = 0,

    pub fn due(self: *const Schedule, address: Io.net.IpAddress, now_ms: i64) bool {
        const index = self.find(address) orelse return true;
        return now_ms >= self.next_ms[index];
    }

    pub fn record(self: *Schedule, address: Io.net.IpAddress, next_ms: i64) void {
        const index = self.find(address) orelse self.slot();
        self.addresses[index] = address;
        self.next_ms[index] = next_ms;
    }

    fn find(self: *const Schedule, address: Io.net.IpAddress) ?u16 {
        for (self.addresses[0..self.len], 0..) |known, index| {
            if (known.eql(&address)) return @intCast(index);
        }
        return null;
    }

    fn slot(self: *Schedule) u16 {
        if (self.len < schedule_max) {
            self.len += 1;
            return self.len - 1;
        }
        var oldest: u16 = 0;
        for (self.next_ms[0..self.len], 0..) |next_ms, index| {
            if (next_ms < self.next_ms[oldest]) oldest = @intCast(index);
        }
        return oldest;
    }
};

pub const Workspace = struct {
    candidates: driver.Candidates = .{},
    buffers: driver.Buffers = .{},
    tokens: [nodes_max]driver.Token = @splat(.{}),
    retried: [nodes_max]bool = @splat(false),
    schedule: Schedule = .{},
    infohashes: [infohashes_max][20]u8 = undefined,
    infohashes_len: u16 = 0,
    node_id: [20]u8 = @splat(0),
    target: [20]u8 = @splat(0),
    queries_max: u8 = 0,
    queried: u8 = 0,
    responded: u8 = 0,
    skipped: u8 = 0,
    added: u16 = 0,
    full: bool = false,

    pub fn collected(self: *const Workspace) []const [20]u8 {
        return self.infohashes[0..self.infohashes_len];
    }

    pub fn forget(self: *Workspace) void {
        self.infohashes_len = 0;
        self.schedule = .{};
    }

    fn begin(self: *Workspace, options: Options) void {
        self.tokens = @splat(.{});
        self.retried = @splat(false);
        self.node_id = options.node_id;
        self.target = options.target;
        self.queries_max = options.queries_max;
        self.queried = 0;
        self.responded = 0;
        self.skipped = 0;
        self.added = 0;
        self.full = false;
    }

    fn collect(self: *Workspace, samples: []const [20]u8) void {
        for (samples) |sample| {
            const known = for (self.collected()) |previous| {
                if (std.mem.eql(u8, &previous, &sample)) break true;
            } else false;
            if (known) continue;
            if (self.infohashes_len == infohashes_max) {
                self.full = true;
                return;
            }
            self.infohashes[self.infohashes_len] = sample;
            self.infohashes_len += 1;
            self.added += 1;
        }
    }
};

pub fn crawl(io: Io, options: Options, workspace: *Workspace) !Crawl {
    const socket = try driver.bind(io, try driver.family(options.seeds));
    defer socket.close(io);
    return crawl_with_socket(io, options, socket, workspace);
}

pub fn crawl_with_socket(
    io: Io,
    options: Options,
    socket: Io.net.Socket,
    workspace: *Workspace,
) !Crawl {
    if (options.queries_max == 0 or options.queries_max > nodes_max) return error.InvalidDhtCrawl;
    try driver.validate(io, options.timing, options.seeds);
    workspace.begin(options);
    try driver.seed(&workspace.candidates, options.seeds, options.node_id, socket);
    var handler: Handler = .{ .io = io, .workspace = workspace, .ipv6 = socket.address == .ip6 };
    var search: driver.Driver = .{
        .io = io,
        .socket = socket,
        .config = .{
            .node_id = options.node_id,
            .target = options.target,
            .timing = options.timing,
            .converge = false,
            .transaction_seed = driver.transaction_seed(io, options.transaction_seed),
        },
        .candidates = &workspace.candidates,
        .buffers = &workspace.buffers,
    };
    _ = try search.run(&handler);
    return .{
        .infohashes = workspace.collected(),
        .added = workspace.added,
        .queried = workspace.queried,
        .responded = workspace.responded,
        .skipped = workspace.skipped,
        .full = workspace.full,
    };
}

const Handler = struct {
    io: Io,
    workspace: *Workspace,
    ipv6: bool,

    pub fn encode(self: *Handler, index: u8, transaction: [4]u8, output: []u8) !?[]const u8 {
        const workspace = self.workspace;
        const retried = workspace.retried[index];
        if (!retried) {
            const address = workspace.candidates.records[index].address;
            if (!workspace.schedule.due(address, driver.now_ms(self.io))) {
                workspace.skipped +|= 1;
                return null;
            }
            if (workspace.queried >= workspace.queries_max) return null;
            workspace.queried += 1;
        }
        return try sampling.encode_query(.{
            .id = workspace.node_id,
            .target = workspace.target,
            .transaction = transaction,
            .ipv6 = self.ipv6,
            .token = if (retried) workspace.tokens[index].slice() else "",
        }, output);
    }

    pub fn reset(self: *Handler, index: u8) void {
        self.workspace.tokens[index] = .{};
        self.workspace.retried[index] = false;
    }

    pub fn receive(self: *Handler, reply: driver.Reply) !driver.Result {
        const workspace = self.workspace;
        const response = sampling.decode_response(reply.parsed, reply.contacts) catch |err|
            return .{ .outcome = driver.decode_failure(err) };
        if (response == .failure) return .{ .outcome = .failed };
        const found = response.success;
        if (!driver.accept_identity(&workspace.candidates, .{
            .node_id = workspace.node_id,
            .index = reply.index,
            .address = reply.address,
            .id = found.id,
        })) return .{ .outcome = .failed };
        const interval_ms = @as(i64, found.interval_s) * std.time.ms_per_s;
        workspace.schedule.record(reply.address, driver.now_ms(self.io) + interval_ms);
        workspace.collect(found.samples);
        workspace.tokens[reply.index].store(found.token);
        const expected = @min(found.total, sampling.samples_max);
        if (found.samples.len < expected and !workspace.retried[reply.index] and
            workspace.tokens[reply.index].valid)
        {
            workspace.retried[reply.index] = true;
            return .{ .outcome = .retry, .contacts = found.contacts };
        }
        workspace.responded +|= 1;
        return .{ .outcome = .done, .contacts = found.contacts };
    }
};

test "BEP51 crawl schedule: interval gates requery and eviction stays bounded" {
    var schedule: Schedule = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(6000) };
    try std.testing.expect(schedule.due(address, 0));
    schedule.record(address, 100);
    try std.testing.expect(!schedule.due(address, 99));
    try std.testing.expect(schedule.due(address, 100));
    for (0..schedule_max) |index| {
        schedule.record(.{ .ip4 = .loopback(@intCast(7000 + index)) }, @intCast(500 + index));
    }
    try std.testing.expectEqual(@as(u16, schedule_max), schedule.len);
    try std.testing.expect(schedule.due(address, 0));
}

test "BEP51 crawl: samples deduplicate truncated replies retry and capacity is explicit" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    workspace.queries_max = nodes_max;
    const id: [20]u8 = @splat(0x44);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(6000) };
    try workspace.candidates.add(address, id);
    _ = try workspace.candidates.take(@splat(0), .{
        .now_ms = 0,
        .timeout_ms = 1000,
        .transaction_seed = 0x74657374,
    });
    var handler: Handler = .{ .io = testing_io, .workspace = workspace, .ipv6 = false };
    const partial = "d1:rd2:id20:" ++ id ++ "8:intervali60e5:nodes0:3:numi3e7:samples20:" ++
        "aaaaaaaaaaaaaaaaaaaa5:token3:abce1:t4:test1:y1:re";
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    const reply: driver.Reply = .{
        .index = 0,
        .address = address,
        .parsed = try message.envelope(partial, &nodes),
        .contacts = &workspace.buffers.contacts,
    };
    try std.testing.expectEqual(driver.Outcome.retry, (try handler.receive(reply)).outcome);
    try std.testing.expect(!workspace.schedule.due(address, driver.now_ms(testing_io)));
    var output: [256]u8 = undefined;
    const query = (try handler.encode(0, "test".*, &output)).?;
    try std.testing.expect(std.mem.indexOf(u8, query, "5:token3:abc") != null);
    try std.testing.expectEqual(driver.Outcome.done, (try handler.receive(reply)).outcome);
    try std.testing.expectEqual(@as(u16, 1), workspace.infohashes_len);
    @memset(&workspace.infohashes, @splat(0));
    workspace.infohashes_len = infohashes_max;
    workspace.collect(&.{@splat('z')});
    try std.testing.expect(workspace.full);
}
