const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;
const listener_module = @import("../dht/listener.zig");
const node_module = @import("../dht/node.zig");
const item_lookup = @import("../dht/item_lookup.zig");
const scrape_lookup = @import("../dht/scrape_lookup.zig");
const sample_crawl = @import("../dht/sample_crawl.zig");
const mutable_item = @import("../dht/mutable_item.zig");
const query_driver = @import("../dht/query_driver.zig");
const magnet = @import("../torrent/magnet.zig");
const mutable_torrent = @import("../torrent/mutable_torrent.zig");

pub const timeout_ms_max = query_driver.timeout_ms_max;
pub const value_bytes_max = mutable_item.value_bytes_max;
pub const salt_bytes_max = mutable_item.salt_bytes_max;
pub const key_bytes = mutable_item.key_bytes;
pub const signature_bytes = mutable_item.signature_bytes;
pub const infohashes_max = sample_crawl.infohashes_max;
pub const queries_max = sample_crawl.nodes_max;
pub const link_bytes_max = mutable_item.value_bytes_max;
pub const seed_bytes = Ed25519.KeyPair.seed_length;

pub const Kind = enum(u32) {
    get_item = 1,
    put_item = 2,
    scrape = 3,
    sample_infohashes = 4,
    resolve_mutable_torrent = 5,
    publish_mutable_torrent = 6,
};
pub const ItemKind = item_lookup.Kind;
pub const Signing = item_lookup.Signing;
pub const Item = item_lookup.Item;
pub const PutResult = item_lookup.PutResult;
pub const Estimate = scrape_lookup.Estimate;
pub const MutableSource = mutable_torrent.Source;
pub const MutableResolved = mutable_torrent.Resolved;
pub const MutableUpdate = enum(u32) { changed = 1, republished = 2, unchanged = 3 };

pub const MutableQuery = struct {
    source: MutableSource,
    current: ?MutableResolved = null,
};

pub const MutableResolution = struct {
    update: MutableUpdate,
    info_hash: [20]u8,
    seq: i64,
};

pub const MutablePublish = struct {
    seed: [seed_bytes]u8,
    salt: []const u8 = "",
    info_hash: [20]u8,
    seq: ?i64 = null,
    cas: ?i64 = null,
};

pub const MutablePublished = struct {
    key: [key_bytes]u8,
    info_hash: [20]u8,
    seq: i64,
    put: PutResult,
};

pub const Timing = struct {
    timeout_ms: u32,
    query_timeout_ms: u32 = 1000,
    bootstrap: ?Io.net.IpAddress = null,
};

pub const ItemQuery = struct {
    target: [20]u8,
    kind: ItemKind,
    salt: []const u8 = "",
    seq_min: ?i64 = null,
};

pub const ItemPut = struct { value: []const u8, signing: ?Signing = null };

pub const Sample = struct {
    target: [20]u8,
    queries_max: u8 = queries_max,
    reset: bool = false,
};

pub const Operation = union(Kind) {
    get_item: ItemQuery,
    put_item: ItemPut,
    scrape: [20]u8,
    sample_infohashes: Sample,
    resolve_mutable_torrent: MutableQuery,
    publish_mutable_torrent: MutablePublish,
};

pub const Request = struct { timing: Timing, operation: Operation };

pub const Samples = struct {
    infohashes: []const [20]u8,
    queried: u8,
    responded: u8,
    skipped: u8,
    full: bool,
};

pub const Outcome = union(Kind) {
    get_item: Item,
    put_item: PutResult,
    scrape: Estimate,
    sample_infohashes: Samples,
    resolve_mutable_torrent: MutableResolution,
    publish_mutable_torrent: MutablePublished,
};

pub const Workspace = struct {
    items: item_lookup.Workspace = .{},
    scrapes: scrape_lookup.Workspace = .{},
    crawl: sample_crawl.Workspace = .{},
};

pub const Job = struct {
    generation: u32 = 0,
    active: bool = false,
    future: ?Io.Future(void) = null,
    done: std.atomic.Value(bool) = .init(false),
    failure: ?anyerror = null,
    outcome: ?Outcome = null,
    reported: bool = false,
    request: ?Request = null,
    deadline_ms: i64 = 0,
    listener: ?*listener_module.Listener = null,
    value: [value_bytes_max]u8 = undefined,
    salt: [salt_bytes_max]u8 = undefined,
    workspace_ready: bool = false,
    workspace: Workspace = undefined,

    pub fn start(
        self: *Job,
        io: Io,
        listener: *listener_module.Listener,
        request: Request,
    ) !u32 {
        if (self.active) return error.DhtOperationBusy;
        if (self.generation == std.math.maxInt(u32) - 1) return error.GenerationExhausted;
        try validate(request);
        const owned = try self.copy_request(request);
        self.request = owned;
        errdefer self.request = null;
        self.listener = listener;
        self.deadline_ms = now_ms(io) + request.timing.timeout_ms;
        self.failure = null;
        self.outcome = null;
        self.done.store(false, .release);
        self.prepare_workspace();
        if (owned.operation == .sample_infohashes and owned.operation.sample_infohashes.reset)
            self.workspace.crawl.forget();
        self.future = try io.concurrent(run, .{ self, io });
        self.generation += 1;
        self.active = true;
        self.reported = false;
        return self.generation;
    }

    fn prepare_workspace(self: *Job) void {
        if (self.workspace_ready) return;
        in_place.assign_defaults(Workspace, &self.workspace);
        self.workspace_ready = true;
    }

    pub fn start_on_node(self: *Job, io: Io, node: *node_module.Node, request: Request) !u32 {
        const listener = node.listener(.ip4) orelse node.listener(.ip6) orelse &node.ip4;
        return self.start(io, listener, request);
    }

    pub fn poll(self: *Job, io: Io, id: u32) !?Outcome {
        try self.validate_id(id);
        if (!self.done.load(.acquire)) return null;
        if (self.future) |*future| future.await(io);
        self.future = null;
        if (self.failure) |failure| {
            self.active = false;
            self.request = null;
            return failure;
        }
        return self.outcome orelse error.DhtOperationFailed;
    }

    pub fn claim_report(self: *Job) bool {
        if (self.reported) return false;
        self.reported = true;
        return true;
    }

    pub fn release(self: *Job, io: Io, id: u32) !void {
        try self.validate_id(id);
        self.close(io);
    }

    pub fn close(self: *Job, io: Io) void {
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.active = false;
        self.request = null;
        self.outcome = null;
        self.done.store(false, .release);
    }

    fn validate_id(self: *const Job, id: u32) !void {
        if (!self.active or id == 0 or id != self.generation) return error.InvalidDhtOperation;
    }

    fn copy_request(self: *Job, request: Request) !Request {
        var owned = request;
        switch (owned.operation) {
            .get_item => |*query| query.salt = self.copy_salt(query.salt),
            .put_item => |*put| {
                @memcpy(self.value[0..put.value.len], put.value);
                put.value = self.value[0..put.value.len];
                if (put.signing) |*signing| signing.salt = self.copy_salt(signing.salt);
            },
            .publish_mutable_torrent => |*publish| publish.salt = self.copy_salt(publish.salt),
            .scrape, .sample_infohashes, .resolve_mutable_torrent => {},
        }
        return owned;
    }

    fn copy_salt(self: *Job, salt: []const u8) []const u8 {
        @memcpy(self.salt[0..salt.len], salt);
        return self.salt[0..salt.len];
    }

    fn run(self: *Job, io: Io) void {
        defer self.done.store(true, .release);
        defer self.forget_seed();
        self.outcome = self.execute(io) catch |err| {
            self.failure = err;
            return;
        };
    }

    fn forget_seed(self: *Job) void {
        const request = if (self.request) |*owned| owned else return;
        switch (request.operation) {
            .publish_mutable_torrent => |*publish| std.crypto.secureZero(u8, &publish.seed),
            else => {},
        }
    }

    fn execute(self: *Job, io: Io) !Outcome {
        const request = self.request orelse return error.InvalidDhtOperation;
        const listener = self.listener orelse return error.InvalidDhtOperation;
        const client: listener_module.ClientRequest = .{
            .bootstrap = request.timing.bootstrap,
            .timing = .{
                .deadline_ms = self.deadline_ms,
                .timeout_ms = request.timing.query_timeout_ms,
            },
        };
        return switch (request.operation) {
            .get_item => |query| .{ .get_item = try listener.get_item(io, .{
                .client = client,
                .target = query.target,
                .kind = query.kind,
                .salt = query.salt,
                .seq_min = query.seq_min,
            }, &self.workspace.items) },
            .put_item => |put| .{ .put_item = try self.put_value(io, listener, client, put) },
            .scrape => |info_hash| .{ .scrape = try listener.scrape(io, .{
                .client = client,
                .info_hash = info_hash,
            }, &self.workspace.scrapes) },
            .sample_infohashes => |sample| .{
                .sample_infohashes = try self.sample_value(io, listener, client, sample),
            },
            .resolve_mutable_torrent => |query| .{
                .resolve_mutable_torrent = try self.resolve_value(io, listener, client, query),
            },
            .publish_mutable_torrent => |publish| .{
                .publish_mutable_torrent = try self.publish_value(io, listener, client, publish),
            },
        };
    }

    fn put_value(
        self: *Job,
        io: Io,
        listener: *listener_module.Listener,
        client: listener_module.ClientRequest,
        put_request: ItemPut,
    ) !PutResult {
        const query: ItemQuery = if (put_request.signing) |signing| .{
            .target = mutable_item.mutable_target(signing.key, signing.salt),
            .kind = .mutable,
            .salt = signing.salt,
        } else .{
            .target = mutable_item.immutable_target(put_request.value),
            .kind = .immutable,
        };
        _ = listener.get_item(io, .{
            .client = client,
            .target = query.target,
            .kind = query.kind,
            .salt = query.salt,
        }, &self.workspace.items) catch |err| switch (err) {
            error.DhtItemNotFound => {},
            else => return err,
        };
        return listener.put_item(io, .{
            .value = put_request.value,
            .signing = put_request.signing,
            .timing = client.timing,
        }, &self.workspace.items);
    }

    fn resolve_value(
        self: *Job,
        io: Io,
        listener: *listener_module.Listener,
        client: listener_module.ClientRequest,
        query: MutableQuery,
    ) !MutableResolution {
        const found = listener.get_item(io, .{
            .client = client,
            .target = query.source.target(),
            .kind = .mutable,
            .salt = query.source.salt(),
            .seq_min = if (query.current) |current| current.seq else null,
        }, &self.workspace.items) catch |err| switch (err) {
            error.DhtItemNotFound => {
                const current = query.current orelse return err;
                return resolution(current, .unchanged);
            },
            else => return err,
        };
        const latest = try mutable_torrent.resolved_from_item(&query.source, found);
        const current = query.current orelse return resolution(latest, .changed);
        return switch (mutable_torrent.compare(current, latest)) {
            .unchanged => resolution(current, .unchanged),
            .republished => |seq| .{
                .update = .republished,
                .info_hash = current.info_hash,
                .seq = seq,
            },
            .changed => |changed| resolution(changed, .changed),
        };
    }

    fn publish_value(
        self: *Job,
        io: Io,
        listener: *listener_module.Listener,
        client: listener_module.ClientRequest,
        request: MutablePublish,
    ) !MutablePublished {
        const key_pair = try Ed25519.KeyPair.generateDeterministic(request.seed);
        const source = try MutableSource.init(key_pair.public_key.toBytes(), request.salt);
        const found: ?Item = listener.get_item(io, .{
            .client = client,
            .target = source.target(),
            .kind = .mutable,
            .salt = source.salt(),
        }, &self.workspace.items) catch |err| switch (err) {
            error.DhtItemNotFound => null,
            else => return err,
        };
        const plan = try publish_plan(request, found);
        const prepared = try mutable_torrent.publication(.{
            .key_pair = key_pair,
            .source = &source,
            .info_hash = request.info_hash,
            .seq = plan.seq,
            .cas = plan.cas,
        });
        const put = try listener.put_item(io, .{
            .value = &prepared.value,
            .signing = prepared.signing,
            .timing = client.timing,
        }, &self.workspace.items);
        return .{ .key = source.key, .info_hash = request.info_hash, .seq = plan.seq, .put = put };
    }

    fn sample_value(
        self: *Job,
        io: Io,
        listener: *listener_module.Listener,
        client: listener_module.ClientRequest,
        request: Sample,
    ) !Samples {
        const crawl = try listener.crawl_samples(io, .{
            .client = client,
            .target = request.target,
            .queries_max = request.queries_max,
        }, &self.workspace.crawl);
        const added: usize = @min(crawl.added, crawl.infohashes.len);
        return .{
            .infohashes = crawl.infohashes[crawl.infohashes.len - added ..],
            .queried = crawl.queried,
            .responded = crawl.responded,
            .skipped = crawl.skipped,
            .full = crawl.full,
        };
    }
};

const PublishPlan = struct { seq: i64, cas: ?i64 };

fn publish_plan(request: MutablePublish, found: ?Item) !PublishPlan {
    if (request.seq) |seq| return .{ .seq = seq, .cas = request.cas };
    const seq = try mutable_torrent.next_seq(found);
    const found_seq = if (found) |item| item.seq else null;
    return .{ .seq = seq, .cas = request.cas orelse found_seq };
}

fn resolution(resolved: MutableResolved, update: MutableUpdate) MutableResolution {
    return .{ .update = update, .info_hash = resolved.info_hash, .seq = resolved.seq };
}

pub fn mutable_query(link: []const u8, current: ?MutableResolved) !MutableQuery {
    if (link.len > link_bytes_max) return error.InputTooLarge;
    var parameters: [magnet.parameters_max]magnet.Parameter = undefined;
    var decoded: [link_bytes_max]u8 = undefined;
    const parsed = try magnet.parse_updatable(link, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const query: MutableQuery = .{
        .source = try mutable_torrent.source_from_magnet(parsed),
        .current = current,
    };
    try validate_mutable(query);
    return query;
}

fn validate_mutable(query: MutableQuery) !void {
    if (query.source.salt_len > salt_bytes_max) return error.DhtItemSaltTooLarge;
    const current = query.current orelse return;
    if (current.seq < 0) return error.DhtItemSequenceInvalid;
}

pub fn validate(request: Request) !void {
    const timing = request.timing;
    if (timing.timeout_ms == 0 or timing.timeout_ms > timeout_ms_max) return error.InvalidTimeout;
    if (timing.query_timeout_ms == 0 or timing.query_timeout_ms > timing.timeout_ms)
        return error.InvalidTimeout;
    if (timing.bootstrap) |address| if (address.getPort() == 0) return error.InvalidDhtBootstrap;
    switch (request.operation) {
        .get_item => |query| try validate_query(query),
        .put_item => |put| try validate_put(put),
        .scrape => {},
        .sample_infohashes => |sample| if (sample.queries_max == 0 or
            sample.queries_max > queries_max) return error.InvalidDhtCrawl,
        .resolve_mutable_torrent => |query| try validate_mutable(query),
        .publish_mutable_torrent => |publish| try validate_publish(publish),
    }
}

fn validate_publish(publish: MutablePublish) !void {
    if (publish.salt.len > salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (publish.seq) |seq| if (seq < 0) return error.DhtItemSequenceInvalid;
    if (publish.cas) |cas| if (cas < 0) return error.DhtItemSequenceInvalid;
}

fn validate_query(query: ItemQuery) !void {
    if (query.salt.len > salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (query.kind == .immutable and (query.salt.len != 0 or query.seq_min != null))
        return error.DhtItemKindMismatch;
    if (query.seq_min) |seq| if (seq < 0) return error.DhtItemSequenceInvalid;
}

fn validate_put(put: ItemPut) !void {
    if (put.value.len == 0) return error.InvalidDhtItemValue;
    if (put.value.len > value_bytes_max) return error.DhtItemValueTooLarge;
    const signing = put.signing orelse return;
    if (signing.salt.len > salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (signing.seq < 0) return error.DhtItemSequenceInvalid;
    if (signing.cas) |cas| if (cas < 0) return error.DhtItemSequenceInvalid;
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

test "dht operations: validation rejects hostile bounds before any job starts" {
    const salt: [salt_bytes_max + 1]u8 = @splat('s');
    const value: [value_bytes_max + 1]u8 = @splat('v');
    const target: [20]u8 = @splat(1);
    const timing: Timing = .{ .timeout_ms = 1000 };
    try std.testing.expectError(error.InvalidTimeout, validate(.{
        .timing = .{ .timeout_ms = 0 },
        .operation = .{ .scrape = target },
    }));
    try std.testing.expectError(error.InvalidTimeout, validate(.{
        .timing = .{ .timeout_ms = timeout_ms_max + 1 },
        .operation = .{ .scrape = target },
    }));
    try std.testing.expectError(error.InvalidTimeout, validate(.{
        .timing = .{ .timeout_ms = 10, .query_timeout_ms = 11 },
        .operation = .{ .scrape = target },
    }));
    try std.testing.expectError(error.DhtItemSaltTooLarge, validate(.{
        .timing = timing,
        .operation = .{ .get_item = .{ .target = target, .kind = .mutable, .salt = &salt } },
    }));
    try std.testing.expectError(error.DhtItemKindMismatch, validate(.{
        .timing = timing,
        .operation = .{ .get_item = .{ .target = target, .kind = .immutable, .seq_min = 1 } },
    }));
    try std.testing.expectError(error.DhtItemValueTooLarge, validate(.{
        .timing = timing,
        .operation = .{ .put_item = .{ .value = &value } },
    }));
    try std.testing.expectError(error.InvalidDhtItemValue, validate(.{
        .timing = timing,
        .operation = .{ .put_item = .{ .value = "" } },
    }));
    try std.testing.expectError(error.InvalidDhtCrawl, validate(.{
        .timing = timing,
        .operation = .{ .sample_infohashes = .{ .target = target, .queries_max = 0 } },
    }));
    try validate(.{ .timing = timing, .operation = .{ .scrape = target } });
}

test "dht operations: jobs require a listening node and release stale identifiers" {
    const io = testing_io;
    const job = try std.testing.allocator.create(Job);
    defer std.testing.allocator.destroy(job);
    in_place.assign_defaults(@TypeOf(job.*), job);
    defer job.close(io);
    var listener: listener_module.Listener = undefined;
    in_place.assign_defaults(listener_module.Listener, &listener);
    const id = try job.start(io, &listener, .{
        .timing = .{ .timeout_ms = 1000, .bootstrap = .{ .ip4 = .loopback(9) } },
        .operation = .{ .get_item = .{ .target = @splat(2), .kind = .immutable } },
    });
    try std.testing.expectError(error.DhtOperationBusy, job.start(io, &listener, .{
        .timing = .{ .timeout_ms = 1000 },
        .operation = .{ .scrape = @splat(3) },
    }));
    try std.testing.expectError(error.InvalidDhtOperation, job.poll(io, id + 1));
    while (true) {
        const result = job.poll(io, id) catch |err| {
            try std.testing.expectEqual(error.DhtListenerNotListening, err);
            break;
        };
        try std.testing.expect(result == null);
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectError(error.InvalidDhtOperation, job.release(io, id));
}

test "dht operations: put requests own value and salt bytes after start" {
    const io = testing_io;
    const job = try std.testing.allocator.create(Job);
    defer std.testing.allocator.destroy(job);
    in_place.assign_defaults(@TypeOf(job.*), job);
    defer job.close(io);
    var listener: listener_module.Listener = undefined;
    in_place.assign_defaults(listener_module.Listener, &listener);
    var value: [5]u8 = "3:abc".*;
    try std.testing.expect(!job.workspace_ready);
    const id = try job.start(io, &listener, .{
        .timing = .{ .timeout_ms = 1000, .bootstrap = .{ .ip4 = .loopback(9) } },
        .operation = .{ .put_item = .{ .value = &value } },
    });
    try std.testing.expect(job.workspace_ready);
    @memset(&value, 0);
    const owned = job.request.?.operation.put_item.value;
    try std.testing.expectEqualStrings("3:abc", owned);
    try std.testing.expect(@intFromPtr(owned.ptr) == @intFromPtr(&job.value));
    try job.release(io, id);
    try std.testing.expectError(error.InvalidDhtOperation, job.poll(io, id));
}

test "dht operations: mutable torrent queries parse BEP46 magnets and reject hostile links" {
    const key = "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";
    const query = try mutable_query("magnet:?xs=urn:btpk:" ++ key ++ "&s=6e", null);
    try std.testing.expectEqualStrings("n", query.source.salt());
    try std.testing.expectError(
        error.MissingPublicKey,
        mutable_query("magnet:?xt=urn:btih:" ++ key[0..40], null),
    );
    try std.testing.expectError(error.InvalidScheme, mutable_query("", null));
    const long: [link_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.InputTooLarge, mutable_query(&long, null));
    try std.testing.expectError(
        error.DhtItemSequenceInvalid,
        mutable_query("magnet:?xs=urn:btpk:" ++ key, .{ .info_hash = @splat(1), .seq = -1 }),
    );
}

const TestSwarm = struct {
    nodes: [3]*listener_module.Listener,

    fn init(io: Io) !TestSwarm {
        var result: TestSwarm = undefined;
        for (&result.nodes) |*node| {
            node.* = try std.testing.allocator.create(listener_module.Listener);
            in_place.assign_defaults(listener_module.Listener, node.*);
        }
        errdefer result.deinit(io);
        const first = try result.nodes[0].start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        const root = first.bound_address.?;
        for (result.nodes[1..]) |node| {
            _ = try node.start(io, .{ .address = .{ .ip4 = .loopback(0) }, .bootstrap = root });
        }
        for (0..400) |_| {
            var ready = true;
            for (result.nodes) |node| ready = ready and (try node.snapshot(io)).contacts_len >= 1;
            if (ready) return result;
            try io.sleep(.fromMilliseconds(50), .awake);
        }
        return error.DhtRoutesNotConverged;
    }

    fn deinit(self: *TestSwarm, io: Io) void {
        for (self.nodes) |node| {
            node.close(io);
            std.testing.allocator.destroy(node);
        }
    }
};

fn test_run(io: Io, job: *Job, node: *listener_module.Listener, operation: Operation) !Outcome {
    const timing: Timing = .{ .timeout_ms = 5000, .query_timeout_ms = 500 };
    const id = try job.start(io, node, .{ .timing = timing, .operation = operation });
    for (0..2000) |_| {
        if (try job.poll(io, id)) |outcome| {
            job.close(io);
            return outcome;
        }
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    job.close(io);
    return error.Timeout;
}

fn test_resolve(
    io: Io,
    job: *Job,
    node: *listener_module.Listener,
    query: MutableQuery,
) !MutableResolution {
    const outcome = try test_run(io, job, node, .{ .resolve_mutable_torrent = query });
    return outcome.resolve_mutable_torrent;
}

test "dht operations: loopback BEP46 mutable torrent resolves and polls by sequence" {
    const io = testing_io;
    var swarm = try TestSwarm.init(io);
    defer swarm.deinit(io);
    const job = try std.testing.allocator.create(Job);
    defer std.testing.allocator.destroy(job);
    in_place.assign_defaults(@TypeOf(job.*), job);
    defer job.close(io);
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(21));
    var link_bytes: [256]u8 = undefined;
    const source = try MutableSource.init(key_pair.public_key.toBytes(), "feed");
    const link = try mutable_torrent.encode_link(&source, &link_bytes);
    const query = try mutable_query(link, null);
    const node = swarm.nodes[2];
    try std.testing.expectError(error.DhtItemNotFound, test_resolve(io, job, node, query));
    const prepared = try mutable_torrent.publication(.{
        .key_pair = key_pair,
        .source = &source,
        .info_hash = @splat(0x6d),
        .seq = 3,
    });
    const put = try test_run(io, job, node, .{ .put_item = .{
        .value = &prepared.value,
        .signing = prepared.signing,
    } });
    try std.testing.expect(put.put_item.acknowledged >= 1);
    const first = try test_resolve(io, job, node, query);
    try std.testing.expectEqual(MutableUpdate.changed, first.update);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0x6d)), &first.info_hash);
    try std.testing.expectEqual(@as(i64, 3), first.seq);
    var known = query;
    known.current = .{ .info_hash = first.info_hash, .seq = 3 };
    try std.testing.expectEqual(MutableUpdate.unchanged, (try test_resolve(io, job, node, known))
        .update);
    known.current = .{ .info_hash = first.info_hash, .seq = 1 };
    const republished = try test_resolve(io, job, node, known);
    try std.testing.expectEqual(MutableUpdate.republished, republished.update);
    try std.testing.expectEqual(@as(i64, 3), republished.seq);
    known.current = .{ .info_hash = @splat(1), .seq = 2 };
    const changed = try test_resolve(io, job, node, known);
    try std.testing.expectEqual(MutableUpdate.changed, changed.update);
    try std.testing.expectEqualSlices(u8, &first.info_hash, &changed.info_hash);
}

fn test_publish(
    io: Io,
    job: *Job,
    node: *listener_module.Listener,
    publish: MutablePublish,
) !MutablePublished {
    const outcome = try test_run(io, job, node, .{ .publish_mutable_torrent = publish });
    return outcome.publish_mutable_torrent;
}

test "dht operations: loopback BEP46 publish signs, increments, republishes and resolves" {
    const io = testing_io;
    var swarm = try TestSwarm.init(io);
    defer swarm.deinit(io);
    const job = try std.testing.allocator.create(Job);
    defer std.testing.allocator.destroy(job);
    in_place.assign_defaults(@TypeOf(job.*), job);
    defer job.close(io);
    const seed: [seed_bytes]u8 = @splat(33);
    const key_pair = try Ed25519.KeyPair.generateDeterministic(seed);
    const source = try MutableSource.init(key_pair.public_key.toBytes(), "channel");
    var link_bytes: [256]u8 = undefined;
    const query = try mutable_query(try mutable_torrent.encode_link(&source, &link_bytes), null);
    const node = swarm.nodes[1];
    const first = try test_publish(io, job, node, .{
        .seed = seed,
        .salt = "channel",
        .info_hash = @splat(0x11),
    });
    try std.testing.expectEqual(@as(i64, 1), first.seq);
    try std.testing.expectEqualSlices(u8, &source.key, &first.key);
    try std.testing.expect(first.put.acknowledged >= 1);
    try std.testing.expectEqual(@as(?u16, null), first.put.failure_code);
    const second = try test_publish(io, job, node, .{
        .seed = seed,
        .salt = "channel",
        .info_hash = @splat(0x22),
    });
    try std.testing.expectEqual(@as(i64, 2), second.seq);
    try std.testing.expect(second.put.acknowledged >= 1);
    const resolved = try test_resolve(io, job, swarm.nodes[2], query);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0x22)), &resolved.info_hash);
    try std.testing.expectEqual(@as(i64, 2), resolved.seq);
    const again = try test_publish(io, job, node, .{
        .seed = seed,
        .salt = "channel",
        .info_hash = @splat(0x22),
        .seq = 2,
    });
    try std.testing.expectEqual(@as(i64, 2), again.seq);
    try std.testing.expect(again.put.acknowledged >= 1);
    try std.testing.expectError(error.DhtItemCasMismatch, test_publish(io, job, node, .{
        .seed = seed,
        .salt = "channel",
        .info_hash = @splat(0x33),
        .seq = 3,
        .cas = 1,
    }));
    const unchanged = try test_resolve(io, job, swarm.nodes[0], query);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0x22)), &unchanged.info_hash);
}
