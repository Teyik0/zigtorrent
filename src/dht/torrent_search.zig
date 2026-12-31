const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const bencode = @import("../bencode.zig");
const in_place = @import("../io/in_place.zig");
const message = @import("message.zig");
const identity = @import("identity.zig");
const candidates_module = @import("candidates.zig");
const driver = @import("query_driver.zig");
const torrents = @import("torrents.zig");

pub const searches_max = 4;
pub const query_timeout_ms: u32 = 2000;
pub const search_timeout_ms: u64 = 30000;
pub const token_bytes_max = 64;
pub const announce_nodes_max = driver.closest_max;
pub const query_bytes_max = 512;
pub const nodes_max = candidates_module.nodes_max;
const Candidates = candidates_module.Candidates;

pub const Init = struct {
    node_id: [20]u8,
    ipv6: bool,
    read_only: bool,
    branching: u8 = candidates_module.queries_in_flight_max,
};
pub const Start = struct {
    claim: torrents.Claim,
    seeds: []const message.Contact,
    now_ms: u64,
    transaction_seed: u32,
};
pub const Outbound = struct { address: Io.net.IpAddress, data: []const u8 };
pub const Receive = struct {
    registry: *torrents.Registry,
    source: Io.net.IpAddress,
    packet: []const u8,
    now_ms: u64,
};
pub const Consumed = struct { responder: ?message.Contact = null };
pub const Advance = struct { registry: *torrents.Registry, now_ms: u64, interval_ms: u32 };
pub const Snapshot = struct {
    started: u64 = 0,
    completed: u64 = 0,
    queries_sent: u64 = 0,
    responses: u64 = 0,
    rejected: u64 = 0,
    announces_sent: u64 = 0,
    announces_acknowledged: u64 = 0,
    peers_delivered: u64 = 0,
};

const Token = struct {
    bytes: [token_bytes_max]u8 = undefined,
    len: u8 = 0,
    valid: bool = false,
};
const AnnounceStatus = enum { pending, active, acknowledged, failed };
const Announce = struct {
    candidate: u8,
    transaction: [4]u8 = undefined,
    deadline_ms: u64 = 0,
    status: AnnounceStatus = .pending,
};
const Phase = enum { idle, lookup, announce };
const Search = struct {
    phase: Phase = .idle,
    claim: torrents.Claim = undefined,
    candidates: Candidates = .{},
    tokens: [nodes_max]Token = @splat(.{}),
    announces: [announce_nodes_max]Announce = undefined,
    announces_len: u8 = 0,
    deadline_ms: u64 = 0,
    responders: u16 = 0,
    acknowledged: u8 = 0,
    transaction_seed: u32 = 0,
};

pub const Searches = struct {
    slots: [searches_max]Search = undefined,
    slots_used: u8 = 0,
    nodes: [message.packet_bytes_max / 2 + 1]bencode.Node = undefined,
    contacts: [nodes_max]message.Contact = undefined,
    peers: [candidates_module.peers_max]Io.net.IpAddress = undefined,
    node_id: [20]u8 = @splat(0),
    ipv6: bool = false,
    read_only: bool = false,
    branching: u8 = candidates_module.queries_in_flight_max,
    counters: Snapshot = .{},

    pub fn init(self: *Searches, options: Init) void {
        self.slots_used = 0;
        self.node_id = options.node_id;
        self.ipv6 = options.ipv6;
        self.read_only = options.read_only;
        self.branching = options.branching;
        self.counters = .{};
    }

    pub fn has_free_slot(self: *const Searches) bool {
        if (self.slots_used < searches_max) return true;
        for (self.slots[0..self.slots_used]) |*slot| if (slot.phase == .idle) return true;
        return false;
    }

    fn free_slot(self: *Searches) ?*Search {
        for (self.slots[0..self.slots_used]) |*slot| {
            if (slot.phase == .idle) return slot;
        }
        if (self.slots_used == searches_max) return null;
        self.slots_used += 1;
        return &self.slots[self.slots_used - 1];
    }

    pub fn active_count(self: *const Searches) u8 {
        var count: u8 = 0;
        for (self.slots[0..self.slots_used]) |*slot| count += @intFromBool(slot.phase != .idle);
        return count;
    }

    pub fn start(self: *Searches, options: Start) !void {
        if (options.seeds.len == 0) return error.DhtBootstrapRequired;
        const slot = self.free_slot() orelse return error.TooManyDhtSearches;
        slot.* = .{
            .phase = .lookup,
            .claim = options.claim,
            .deadline_ms = options.now_ms +| search_timeout_ms,
            .transaction_seed = options.transaction_seed,
            .candidates = .{ .branching = self.branching },
        };
        for (options.seeds) |seed| {
            if ((seed.address == .ip6) != self.ipv6) continue;
            slot.candidates.add(seed.address, seed.id) catch |err| {
                if (err == error.TooManyDhtNodes) break;
                continue;
            };
        }
        self.counters.started +|= 1;
    }

    pub fn abandon(self: *Searches, io: Io, registry: *torrents.Registry, now_ms: u64) void {
        for (self.slots[0..self.slots_used]) |*slot| {
            if (slot.phase == .idle) continue;
            registry.defer_claim(io, self.family(), slot.claim.handle, now_ms);
            slot.phase = .idle;
        }
    }

    pub fn take(self: *Searches, now_ms: u64, output: []u8) !?Outbound {
        if (output.len < query_bytes_max) return error.BufferTooSmall;
        const timing: candidates_module.Timing = .{
            .now_ms = try signed_ms(now_ms),
            .timeout_ms = query_timeout_ms,
            .transaction_seed = 0,
        };
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => {
                    var slot_timing = timing;
                    slot_timing.transaction_seed = slot.transaction_seed;
                    const index = try slot.candidates.take(
                        slot.claim.info_hash,
                        slot_timing,
                    ) orelse continue;
                    const record = slot.candidates.records[index];
                    self.counters.queries_sent +|= 1;
                    return .{
                        .address = record.address,
                        .data = try self.encode_get_peers(slot, record.transaction, output),
                    };
                },
                .announce => if (try self.take_announce(slot, now_ms, output)) |outbound|
                    return outbound,
            }
        }
        return null;
    }

    fn take_announce(self: *Searches, slot: *Search, now_ms: u64, output: []u8) !?Outbound {
        for (slot.announces[0..slot.announces_len], 0..) |*announce, position| {
            if (announce.status != .pending) continue;
            const record = slot.candidates.records[announce.candidate];
            const token = &slot.tokens[announce.candidate];
            var transaction: [4]u8 = undefined;
            const sequence = slot.candidates.sequence +% @as(u32, @intCast(position)) +% 1;
            std.mem.writeInt(u32, &transaction, slot.transaction_seed ^ ~sequence, .big);
            announce.transaction = transaction;
            announce.deadline_ms = now_ms +| query_timeout_ms;
            announce.status = .active;
            self.counters.announces_sent +|= 1;
            return .{ .address = record.address, .data = try encode_announce(.{
                .id = self.node_id,
                .info_hash = slot.claim.info_hash,
                .port = slot.claim.port,
                .implied_port = slot.claim.implied_port,
                .seed = slot.claim.seed,
                .read_only = self.read_only,
                .token = token.bytes[0..token.len],
                .transaction = transaction,
            }, output) };
        }
        return null;
    }

    fn encode_get_peers(
        self: *const Searches,
        slot: *const Search,
        transaction: [4]u8,
        output: []u8,
    ) ![]const u8 {
        return encode_get_peers_query(.{
            .id = self.node_id,
            .info_hash = slot.claim.info_hash,
            .read_only = self.read_only,
            .transaction = transaction,
        }, output);
    }

    pub fn send_failed(self: *Searches, address: Io.net.IpAddress) void {
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => for (slot.candidates.records[0..slot.candidates.len], 0..) |r, i| {
                    if (r.status == .active and r.address.eql(&address))
                        slot.candidates.finish(@intCast(i), false);
                },
                .announce => for (slot.announces[0..slot.announces_len]) |*announce| {
                    const record = slot.candidates.records[announce.candidate];
                    if (announce.status == .active and record.address.eql(&address))
                        announce.status = .failed;
                },
            }
        }
    }

    pub fn expected_source(self: *const Searches, address: Io.net.IpAddress) bool {
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => if (slot.candidates.expected_source(address)) return true,
                .announce => for (slot.announces[0..slot.announces_len]) |announce| {
                    const record = slot.candidates.records[announce.candidate];
                    if (announce.status == .active and record.address.eql(&address)) return true;
                },
            }
        }
        return false;
    }

    pub fn receive(self: *Searches, io: Io, options: Receive) !?Consumed {
        if (options.packet.len > message.packet_bytes_max) return null;
        if (!self.expected_source(options.source)) return null;
        const parsed = message.envelope(options.packet, &self.nodes) catch return null;
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => {
                    const index = slot.candidates.matches(
                        options.source,
                        parsed.transaction,
                    ) orelse continue;
                    return try self.receive_peers(io, slot, index, parsed, options);
                },
                .announce => for (slot.announces[0..slot.announces_len]) |*announce| {
                    if (announce.status != .active) continue;
                    const record = slot.candidates.records[announce.candidate];
                    if (!record.address.eql(&options.source)) continue;
                    if (!std.mem.eql(u8, &announce.transaction, parsed.transaction)) continue;
                    self.receive_announce(slot, announce, parsed, options.now_ms);
                    return .{};
                },
            }
        }
        return null;
    }

    fn receive_announce(
        self: *Searches,
        slot: *Search,
        announce: *Announce,
        parsed: message.Envelope,
        now_ms: u64,
    ) void {
        announce.status = .failed;
        if (now_ms >= announce.deadline_ms) return;
        const response = message.decode_announce(parsed) catch return;
        const id = switch (response) {
            .success => |value| value,
            .failure => return,
        };
        const expected = slot.candidates.records[announce.candidate].id orelse return;
        if (!std.mem.eql(u8, &id, &expected)) return;
        announce.status = .acknowledged;
        slot.acknowledged += 1;
        self.counters.announces_acknowledged +|= 1;
    }

    fn receive_peers(
        self: *Searches,
        io: Io,
        slot: *Search,
        index: u8,
        parsed: message.Envelope,
        options: Receive,
    ) !Consumed {
        const candidates = &slot.candidates;
        if (try signed_ms(options.now_ms) >= candidates.records[index].deadline_ms) {
            candidates.finish(index, false);
            return .{};
        }
        const response = message.decode(parsed, .{
            .contacts = &self.contacts,
            .peers = &self.peers,
        }) catch {
            candidates.finish(index, false);
            self.counters.rejected +|= 1;
            return .{};
        };
        const value = switch (response) {
            .success => |success| success,
            .failure => {
                candidates.finish(index, false);
                return .{};
            },
        };
        const expected = candidates.records[index].id;
        const substituted = expected != null and !std.mem.eql(u8, &expected.?, &value.id);
        if (std.mem.eql(u8, &value.id, &self.node_id) or substituted) {
            candidates.finish(index, false);
            self.counters.rejected +|= 1;
            return .{};
        }
        const compliant = compliant_identity(options.source, value.id);
        slot.tokens[index] = .{};
        if (compliant and value.token.len <= token_bytes_max) {
            @memcpy(slot.tokens[index].bytes[0..value.token.len], value.token);
            slot.tokens[index].len = @intCast(value.token.len);
            slot.tokens[index].valid = value.token.len != 0;
        }
        candidates.records[index].id = value.id;
        candidates.finish(index, compliant);
        if (!compliant) return .{};
        slot.responders +|= 1;
        self.counters.responses +|= 1;
        for (value.peers) |peer| {
            options.registry.deliver(io, slot.claim.handle, peer);
            self.counters.peers_delivered +|= 1;
        }
        self.admit_contacts(slot, value.contacts);
        return .{ .responder = .{ .id = value.id, .address = options.source } };
    }

    fn admit_contacts(
        self: *const Searches,
        slot: *Search,
        contacts: []const message.Contact,
    ) void {
        for (contacts) |contact| {
            if ((contact.address == .ip6) != self.ipv6) continue;
            if (std.mem.eql(u8, &contact.id, &self.node_id)) continue;
            _ = slot.candidates.admit(contact, slot.claim.info_hash) catch continue;
        }
    }

    pub fn advance(self: *Searches, io: Io, options: Advance) !void {
        const now_signed = try signed_ms(options.now_ms);
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => {
                    slot.candidates.expire(now_signed);
                    if (!lookup_finished(slot, options.now_ms)) continue;
                    self.begin_announce(slot);
                    if (slot.announces_len == 0) self.complete(io, slot, options);
                },
                .announce => {
                    var open: u8 = 0;
                    for (slot.announces[0..slot.announces_len]) |*announce| {
                        if (announce.status == .active and options.now_ms >= announce.deadline_ms)
                            announce.status = .failed;
                        open += @intFromBool(announce.status == .active or
                            announce.status == .pending);
                    }
                    if (open == 0) self.complete(io, slot, options);
                },
            }
        }
    }

    fn begin_announce(self: *const Searches, slot: *Search) void {
        _ = self;
        slot.announces_len = 0;
        if (!slot.claim.announce) return;
        var eligible: [nodes_max]bool = @splat(false);
        for (slot.tokens[0..slot.candidates.len], 0..) |token, index| eligible[index] = token.valid;
        var closest: [driver.closest_max]u8 = undefined;
        const target = slot.claim.info_hash;
        const selected = driver.closest(&slot.candidates, target, &eligible, &closest);
        for (selected) |candidate| {
            slot.announces[slot.announces_len] = .{ .candidate = candidate };
            slot.announces_len += 1;
        }
        slot.phase = .announce;
    }

    fn complete(self: *Searches, io: Io, slot: *Search, options: Advance) void {
        options.registry.complete(io, .{
            .family = self.family(),
            .handle = slot.claim.handle,
            .now_ms = options.now_ms,
            .responders = slot.responders,
            .announces_sent = slot.announces_len,
            .announces_acknowledged = slot.acknowledged,
        }, options.interval_ms);
        slot.phase = .idle;
        self.counters.completed +|= 1;
    }

    pub fn next_deadline(self: *const Searches, global_ms: u64) u64 {
        var result = global_ms;
        for (self.slots[0..self.slots_used]) |*slot| {
            switch (slot.phase) {
                .idle => {},
                .lookup => {
                    const candidate_ms = slot.candidates.next_deadline(std.math.maxInt(i64));
                    result = @min(result, slot.deadline_ms, unsigned_ms(candidate_ms));
                },
                .announce => for (slot.announces[0..slot.announces_len]) |announce| {
                    if (announce.status == .active) result = @min(result, announce.deadline_ms);
                },
            }
        }
        return result;
    }

    fn family(self: *const Searches) torrents.Family {
        return if (self.ipv6) .ip6 else .ip4;
    }
};

fn lookup_finished(slot: *const Search, now_ms: u64) bool {
    const candidates = &slot.candidates;
    if (now_ms >= slot.deadline_ms) return candidates.active == 0 or
        now_ms >= slot.deadline_ms +| query_timeout_ms;
    if (candidates.active != 0) return false;
    if (driver.converged(candidates, slot.claim.info_hash)) return true;
    for (candidates.records[0..candidates.len]) |record| {
        if (record.status == .queued) return false;
    }
    return true;
}

fn compliant_identity(address: Io.net.IpAddress, id: [20]u8) bool {
    identity.validate(.{ .address = address, .id = id }) catch return false;
    return true;
}

fn signed_ms(now_ms: u64) !i64 {
    return std.math.cast(i64, now_ms) orelse error.DhtTimerOverflow;
}

fn unsigned_ms(value_ms: i64) u64 {
    return std.math.cast(u64, value_ms) orelse 0;
}

pub const GetPeersQuery = struct {
    id: [20]u8,
    info_hash: [20]u8,
    read_only: bool,
    transaction: [4]u8,
};

pub fn encode_get_peers_query(options: GetPeersQuery, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&options.info_hash);
    try writer.writeAll("e1:q9:get_peers");
    if (options.read_only) try writer.writeAll("2:roi1e");
    try writer.writeAll("1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return writer.buffered();
}

pub const AnnounceQuery = struct {
    id: [20]u8,
    info_hash: [20]u8,
    port: u16,
    implied_port: bool,
    seed: bool,
    read_only: bool,
    token: []const u8,
    transaction: [4]u8,
};

pub fn encode_announce(options: AnnounceQuery, output: []u8) ![]const u8 {
    if (options.port == 0 and !options.implied_port) return error.InvalidPort;
    if (options.token.len == 0 or options.token.len > token_bytes_max)
        return error.DhtTokenTooLarge;
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    if (options.implied_port) try writer.writeAll("12:implied_porti1e");
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&options.info_hash);
    const port: u16 = if (options.port == 0) 1 else options.port;
    try writer.print("4:porti{d}e", .{port});
    if (options.seed) try writer.writeAll("4:seedi1e");
    try writer.print("5:token{d}:", .{options.token.len});
    try writer.writeAll(options.token);
    try writer.writeAll("e1:q13:announce_peer");
    if (options.read_only) try writer.writeAll("2:roi1e");
    try writer.writeAll("1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return writer.buffered();
}

test "DHT torrent search: query encoders are canonical bencode with sorted keys" {
    var output: [query_bytes_max]u8 = undefined;
    const query = try encode_get_peers_query(.{
        .id = @splat('a'),
        .info_hash = @splat('b'),
        .read_only = true,
        .transaction = "tx01".*,
    }, &output);
    var nodes: [64]bencode.Node = undefined;
    const parsed = try message.envelope(query, &nodes);
    try std.testing.expectEqualStrings("tx01", parsed.transaction);
    try std.testing.expect(std.mem.indexOf(u8, query, "2:roi1e") != null);
    var announce_output: [query_bytes_max]u8 = undefined;
    const announce = try encode_announce(.{
        .id = @splat('a'),
        .info_hash = @splat('b'),
        .port = 0,
        .implied_port = true,
        .seed = true,
        .read_only = false,
        .token = "tok",
        .transaction = "an01".*,
    }, &announce_output);
    _ = try message.envelope(announce, &nodes);
    try std.testing.expect(std.mem.indexOf(u8, announce, "12:implied_porti1e9:info_hash") != null);
    try std.testing.expect(std.mem.indexOf(u8, announce, "4:seedi1e5:token3:tok") != null);
    try std.testing.expectError(error.InvalidPort, encode_announce(.{
        .id = @splat('a'),
        .info_hash = @splat('b'),
        .port = 0,
        .implied_port = false,
        .seed = false,
        .read_only = false,
        .token = "tok",
        .transaction = "an01".*,
    }, &announce_output));
}

const SearchHarness = struct {
    searches: Searches = .{},
    registry: torrents.Registry = .{},
    peers: [4]Io.net.IpAddress = undefined,
    peers_len: usize = 0,

    fn deliver(context: *anyopaque, _: Io, address: Io.net.IpAddress) void {
        const self: *SearchHarness = @ptrCast(@alignCast(context));
        if (self.peers_len == self.peers.len) return;
        self.peers[self.peers_len] = address;
        self.peers_len += 1;
    }
};

fn test_reply(output: []u8, id: [20]u8, transaction: []const u8, token: []const u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&id);
    try writer.print("5:nodes0:5:token{d}:", .{token.len});
    try writer.writeAll(token);
    try writer.writeAll("6:valuesl6:");
    try writer.writeAll(&[_]u8{ 127, 0, 0, 1, 0x1a, 0xe1 });
    try writer.print("ee1:t{d}:", .{transaction.len});
    try writer.writeAll(transaction);
    try writer.writeAll("1:y1:re");
    return writer.buffered();
}

const test_responder: message.Contact = .{
    .id = @splat(0x23),
    .address = .{ .ip4 = .loopback(4000) },
};

fn start_test_search(harness: *SearchHarness, now_ms: u64, output: []u8) ![4]u8 {
    const io = testing_io;
    const claim = harness.registry.claim_due(io, .{ .family = .ip4, .now_ms = now_ms }).?;
    try harness.searches.start(.{
        .claim = claim,
        .seeds = &.{test_responder},
        .now_ms = now_ms,
        .transaction_seed = @intCast(now_ms + 9),
    });
    const query = (try harness.searches.take(now_ms, output)).?;
    try std.testing.expect(query.address.eql(&test_responder.address));
    var nodes: [64]bencode.Node = undefined;
    return (try message.envelope(query.data, &nodes)).transaction[0..4].*;
}

fn reject_hostile_replies(harness: *SearchHarness, transaction: [4]u8) !void {
    const io = testing_io;
    var reply_bytes: [256]u8 = undefined;
    const genuine = try test_reply(&reply_bytes, test_responder.id, &transaction, "tok");
    var receive: Receive = .{
        .registry = &harness.registry,
        .source = .{ .ip4 = .loopback(4001) },
        .packet = genuine,
        .now_ms = 1,
    };
    try std.testing.expect(try harness.searches.receive(io, receive) == null);
    receive.source = test_responder.address;
    receive.packet = try test_reply(&reply_bytes, test_responder.id, "zzzz", "tok");
    try std.testing.expect(try harness.searches.receive(io, receive) == null);
    receive.packet = try test_reply(&reply_bytes, @splat(0x01), &transaction, "tok");
    try std.testing.expect(try harness.searches.receive(io, receive) != null);
    try std.testing.expectEqual(@as(usize, 0), harness.peers_len);
    try std.testing.expectEqual(@as(u64, 1), harness.searches.counters.rejected);
}

fn acknowledge(harness: *SearchHarness, announce: Outbound, now_ms: u64) !void {
    var nodes: [64]bencode.Node = undefined;
    const transaction = (try message.envelope(announce.data, &nodes)).transaction;
    var ack_bytes: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&ack_bytes);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&test_responder.id);
    try writer.writeAll("e1:t4:");
    try writer.writeAll(transaction);
    try writer.writeAll("1:y1:re");
    try std.testing.expect(try harness.searches.receive(testing_io, .{
        .registry = &harness.registry,
        .source = test_responder.address,
        .packet = writer.buffered(),
        .now_ms = now_ms,
    }) != null);
}

test "DHT torrent search: hostile replies are ignored and verified tokens are announced" {
    const io = testing_io;
    const harness = try std.testing.allocator.create(SearchHarness);
    defer std.testing.allocator.destroy(harness);
    in_place.assign_defaults(SearchHarness, harness);
    harness.searches.init(.{ .node_id = @splat(0x01), .ipv6 = false, .read_only = false });
    const registry = &harness.registry;
    const handle = try registry.add(io, .{
        .info_hash = @splat(0x22),
        .port = 7000,
        .sink = .{ .context = harness, .deliver = SearchHarness.deliver },
    });
    var output: [query_bytes_max]u8 = undefined;
    try reject_hostile_replies(harness, try start_test_search(harness, 0, &output));
    try harness.searches.advance(io, .{ .registry = registry, .now_ms = 2, .interval_ms = 1000 });
    try std.testing.expectEqual(@as(u8, 0), harness.searches.active_count());
    try std.testing.expect(!(try registry.stats(io, handle)).in_flight);
    try registry.request_announce(io, handle);
    const transaction = try start_test_search(harness, 3, &output);
    var reply_bytes: [256]u8 = undefined;
    const consumed = (try harness.searches.receive(io, .{
        .registry = registry,
        .source = test_responder.address,
        .packet = try test_reply(&reply_bytes, test_responder.id, &transaction, "tok"),
        .now_ms = 4,
    })).?;
    try std.testing.expect(consumed.responder != null);
    try std.testing.expectEqual(@as(usize, 1), harness.peers_len);
    try std.testing.expectEqual(@as(u16, 6881), harness.peers[0].getPort());
    try harness.searches.advance(io, .{ .registry = registry, .now_ms = 5, .interval_ms = 1000 });
    const announce = (try harness.searches.take(5, &output)).?;
    try std.testing.expect(std.mem.indexOf(u8, announce.data, "5:token3:tok") != null);
    try std.testing.expect(std.mem.indexOf(u8, announce.data, "4:porti7000e") != null);
    try acknowledge(harness, announce, 6);
    try harness.searches.advance(io, .{ .registry = registry, .now_ms = 7, .interval_ms = 1000 });
    const stats = try registry.stats(io, handle);
    try std.testing.expectEqual(@as(u32, 1), stats.announces_acknowledged);
    try std.testing.expect(!stats.in_flight);
}
