const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const message = @import("message.zig");
const scrape_bloom = @import("scrape_bloom.zig");
const driver = @import("query_driver.zig");
const candidates_module = @import("candidates.zig");

pub const nodes_max = driver.nodes_max;
pub const closest_max = driver.closest_max;

pub const Options = struct {
    node_id: [20]u8,
    info_hash: [20]u8,
    seeds: driver.Seeds,
    timing: driver.Timing,
    transaction_seed: ?u32 = null,
};

pub const Estimate = struct {
    seeds: f64,
    peers: f64,
    responders: u8,
};

pub const Workspace = struct {
    candidates: driver.Candidates = .{},
    buffers: driver.Buffers = .{},
    peers: [candidates_module.peers_max]Io.net.IpAddress = undefined,
    tokens: [nodes_max]driver.Token = @splat(.{}),
    retried: [nodes_max]bool = @splat(false),
    scraped: [nodes_max]bool = @splat(false),
    filters: [nodes_max]scrape_bloom.Scrape = undefined,
    merged: scrape_bloom.Scrape = .{ .seeds = .{}, .peers = .{} },
    node_id: [20]u8 = @splat(0),
    info_hash: [20]u8 = @splat(0),

    fn begin(self: *Workspace, options: Options) void {
        self.tokens = @splat(.{});
        self.retried = @splat(false);
        self.scraped = @splat(false);
        self.merged = .{ .seeds = .{}, .peers = .{} };
        self.node_id = options.node_id;
        self.info_hash = options.info_hash;
    }

    pub fn merge_closest(self: *Workspace) Estimate {
        var output: [closest_max]u8 = undefined;
        const selected = driver.closest(&self.candidates, self.info_hash, &self.scraped, &output);
        self.merged = .{ .seeds = .{}, .peers = .{} };
        for (selected) |index| {
            self.merged.seeds.merge(&self.filters[index].seeds);
            self.merged.peers.merge(&self.filters[index].peers);
        }
        return .{
            .seeds = estimate_entries(&self.merged.seeds),
            .peers = estimate_entries(&self.merged.peers),
            .responders = @intCast(selected.len),
        };
    }
};

fn estimate_entries(bloom: *const scrape_bloom.Bloom) f64 {
    const empty = std.mem.allEqual(u8, &bloom.bits, 0);
    return if (empty) 0 else bloom.estimate();
}

pub fn scrape(io: Io, options: Options, workspace: *Workspace) !Estimate {
    const socket = try driver.bind(io, try driver.family(options.seeds));
    defer socket.close(io);
    return scrape_with_socket(io, options, socket, workspace);
}

pub fn scrape_with_socket(
    io: Io,
    options: Options,
    socket: Io.net.Socket,
    workspace: *Workspace,
) !Estimate {
    try driver.validate(io, options.timing, options.seeds);
    workspace.begin(options);
    try driver.seed(&workspace.candidates, options.seeds, options.node_id, socket);
    var handler: Handler = .{ .workspace = workspace, .ipv6 = socket.address == .ip6 };
    var search: driver.Driver = .{
        .io = io,
        .socket = socket,
        .config = .{
            .node_id = options.node_id,
            .target = options.info_hash,
            .timing = options.timing,
            .converge = true,
            .transaction_seed = driver.transaction_seed(io, options.transaction_seed),
        },
        .candidates = &workspace.candidates,
        .buffers = &workspace.buffers,
    };
    const finish = try search.run(&handler);
    const estimate = workspace.merge_closest();
    if (estimate.responders != 0) return estimate;
    return if (finish == .deadline) error.Timeout else error.DhtScrapeUnavailable;
}

const Handler = struct {
    workspace: *Workspace,
    ipv6: bool,

    pub fn encode(self: *Handler, index: u8, transaction: [4]u8, output: []u8) !?[]const u8 {
        const workspace = self.workspace;
        const token = if (workspace.retried[index]) workspace.tokens[index].slice() else "";
        return try scrape_bloom.encode_query(.{
            .id = workspace.node_id,
            .info_hash = workspace.info_hash,
            .transaction = transaction,
            .ipv6 = self.ipv6,
            .token = token,
        }, output);
    }

    pub fn reset(self: *Handler, index: u8) void {
        self.workspace.tokens[index] = .{};
        self.workspace.retried[index] = false;
        self.workspace.scraped[index] = false;
    }

    pub fn receive(self: *Handler, reply: driver.Reply) !driver.Result {
        const workspace = self.workspace;
        const response = message.decode(reply.parsed, .{
            .contacts = reply.contacts,
            .peers = &workspace.peers,
        }) catch |err| return .{ .outcome = driver.decode_failure(err) };
        if (response == .failure) return .{ .outcome = .failed };
        const found = response.success;
        if (!driver.accept_identity(&workspace.candidates, .{
            .node_id = workspace.node_id,
            .index = reply.index,
            .address = reply.address,
            .id = found.id,
        })) return .{ .outcome = .failed };
        const tree = reply.parsed.tree;
        const result_index = tree.get(tree.root_index, "r") orelse return .{ .outcome = .failed };
        const fields = scrape_bloom.decode_fields(tree, result_index) catch
            return .{ .outcome = .failed };
        workspace.tokens[reply.index].store(found.token);
        if (fields) |filters| {
            workspace.filters[reply.index] = filters;
            workspace.scraped[reply.index] = true;
            return .{ .outcome = .done, .contacts = found.contacts };
        }
        if (!workspace.retried[reply.index] and workspace.tokens[reply.index].valid) {
            workspace.retried[reply.index] = true;
            return .{ .outcome = .retry, .contacts = found.contacts };
        }
        return .{ .outcome = .done, .contacts = found.contacts };
    }
};

fn testing_reply(workspace: *Workspace, bytes: []const u8) !driver.Reply {
    return .{
        .index = 0,
        .address = .{ .ip4 = .loopback(5000) },
        .parsed = try message.envelope(bytes, &workspace.buffers.parser_nodes),
        .contacts = &workspace.buffers.contacts,
    };
}

fn testing_response(output: []u8, id: [20]u8, filters: ?*const scrape_bloom.Scrape) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:rd");
    if (filters) |value| try scrape_bloom.write_fields(&writer, value);
    try writer.writeAll("2:id20:");
    try writer.writeAll(&id);
    try writer.writeAll("5:nodes0:5:token3:abce1:t4:test1:y1:re");
    return writer.buffered();
}

fn testing_begin(workspace: *Workspace, address: Io.net.IpAddress, id: [20]u8) !u8 {
    try workspace.candidates.add(address, id);
    return (try workspace.candidates.take(workspace.info_hash, .{
        .now_ms = 0,
        .timeout_ms = 1000,
        .transaction_seed = 0x74657374,
    })).?;
}

test "BEP33 scrape lookup: closest responders merge filters with bitwise OR" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    workspace.begin(.{
        .node_id = @splat(0x11),
        .info_hash = @splat(0),
        .seeds = .{},
        .timing = .{ .deadline_ms = 0, .timeout_ms = 1 },
    });
    var handler: Handler = .{ .workspace = workspace, .ipv6 = false };
    var output: [1024]u8 = undefined;
    for (0..3) |index| {
        var filters: scrape_bloom.Scrape = .{ .seeds = .{}, .peers = .{} };
        filters.seeds.insert_ip_bytes(&.{ 198, 51, 100, @intCast(index) });
        filters.peers.insert_ip_bytes(&.{ 203, 0, 113, @intCast(index) });
        var id: [20]u8 = @splat(0);
        id[0] = @intCast(index + 1);
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(@intCast(5000 + index)) };
        const slot = try testing_begin(workspace, address, id);
        var reply = try testing_reply(workspace, try testing_response(&output, id, &filters));
        reply.index = slot;
        reply.address = address;
        const result = try handler.receive(reply);
        workspace.candidates.finish(slot, result.outcome == .done);
    }
    const estimate = workspace.merge_closest();
    try std.testing.expectEqual(@as(u8, 3), estimate.responders);
    try std.testing.expectApproxEqAbs(@as(f64, 3), estimate.seeds, 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 3), estimate.peers, 0.1);
    try std.testing.expect(workspace.merged.seeds.contains_ip_bytes(&.{ 198, 51, 100, 2 }));
}

test "BEP33 scrape lookup: missing filters retry with token and malformed filters fail" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var handler: Handler = .{ .workspace = workspace, .ipv6 = false };
    const id: [20]u8 = @splat(0x33);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(5000) };
    _ = try testing_begin(workspace, address, id);
    var output: [1024]u8 = undefined;
    const bare = try testing_response(&output, id, null);
    try std.testing.expectEqual(
        driver.Outcome.retry,
        (try handler.receive(try testing_reply(workspace, bare))).outcome,
    );
    const query = (try handler.encode(0, "test".*, &output)).?;
    try std.testing.expect(std.mem.indexOf(u8, query, "6:scrapei1e5:token3:abc") != null);
    const again = try testing_response(&output, id, null);
    try std.testing.expectEqual(
        driver.Outcome.done,
        (try handler.receive(try testing_reply(workspace, again))).outcome,
    );
    const malformed = "d1:rd4:BFpe1:x4:BFsd1:x2:id20:" ++ id ++
        "5:nodes0:5:token3:abce1:t4:test1:y1:re";
    try std.testing.expectEqual(
        driver.Outcome.failed,
        (try handler.receive(try testing_reply(workspace, malformed))).outcome,
    );
}
