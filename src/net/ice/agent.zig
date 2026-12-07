const std = @import("std");
const stun = @import("../stun/packet.zig");
const address_policy = @import("../utp/address.zig");
const credentials = @import("credentials.zig");
const wire = @import("wire.zig");
pub const types = @import("types.zig");
pub const Options = types.Options;
pub const Candidate = types.Candidate;
pub const Datagram = types.Datagram;
pub const Credentials = credentials.Credentials;
pub const Role = wire.Role;
pub const State = types.State;
pub const Selected = types.Selected;

pub const Agent = struct {
    options: Options,
    locals: [types.local_candidates_max]Candidate = undefined,
    remotes: [types.remote_candidates_max]Candidate = undefined,
    pairs: [types.pairs_max]types.Pair = undefined,
    transactions: [types.transactions_max]types.Transaction = @splat(.{}),
    responses: [types.responses_max]types.Response = undefined,
    local_count: u8 = 0,
    remote_count: u8 = 0,
    pair_count: u16 = 0,
    response_head: u8 = 0,
    response_count: u8 = 0,
    selected: ?u8 = null,
    state: types.State = .checking,
    failure: ?anyerror = null,
    generation: u32 = 0,
    sequence: u64 = 0,
    trigger_sequence: u64 = 0,
    packets: u32 = 0,
    last_ms: u64,
    deadline_ms: u64,
    pacing_at_ms: u64,
    consent_at_ms: u64 = 0,
    started: bool = false,

    pub fn init(options: Options) !Agent {
        try options.local.validate_stored();
        try options.remote.validate_stored();
        if (options.connect_timeout_ms == 0 or options.connect_timeout_ms > 60000)
            return error.IceInvalidTimeout;
        try validate_time(options.now_ms);
        return .{
            .options = options,
            .last_ms = options.now_ms,
            .deadline_ms = options.now_ms + options.connect_timeout_ms,
            .pacing_at_ms = options.now_ms,
        };
    }

    pub fn restart(self: *Agent, options: Options) !void {
        var next = try Agent.init(options);
        if (std.mem.eql(u8, self.options.local.ufrag(), options.local.ufrag()) or
            std.mem.eql(u8, self.options.local.password(), options.local.password()))
            return error.IceRestartCredentialsRequired;
        if (options.now_ms < self.last_ms) return error.ClockWentBackwards;
        const generation = std.math.add(u32, self.generation, 1) catch
            return error.IceGenerationExhausted;
        next.generation = generation;
        self.* = next;
    }

    pub fn add_local(self: *Agent, candidate: Candidate) !u8 {
        if (self.state != .checking or self.started) return error.IceCandidatesFrozen;
        try validate_candidate(candidate);
        if (candidate.base) |base| {
            if (base >= self.local_count or !socket_kind(self.locals[base].kind) or
                socket_kind(candidate.kind) or
                (candidate.kind == .server_reflexive and self.locals[base].kind != .host) or
                !address_policy.same_family(candidate.address, self.locals[base].address))
                return error.IceInvalidBase;
        } else if (!socket_kind(candidate.kind)) return error.IceInvalidBase;
        for (self.locals[0..self.local_count], 0..) |existing, index| {
            if (!existing.address.eql(&candidate.address)) continue;
            if (candidate.base) |base| {
                if (self.local_socket(@intCast(index)) != base) continue;
            } else if (existing.kind != candidate.kind) return error.IceCandidateSocketConflict;
            return @intCast(index);
        }
        if (self.local_count == self.locals.len) return error.IceLocalCandidatesFull;
        var count: usize = 0;
        if (socket_kind(candidate.kind)) {
            for (self.remotes[0..self.remote_count]) |remote| {
                if (address_policy.same_family(candidate.address, remote.address)) count += 1;
            }
        }
        if (count > self.pairs.len - self.pair_count) return error.IcePairsFull;
        const index = self.local_count;
        self.locals[index] = candidate;
        self.local_count += 1;
        if (socket_kind(candidate.kind)) {
            for (self.remotes[0..self.remote_count], 0..) |remote, remote_slot| {
                if (address_policy.same_family(candidate.address, remote.address))
                    _ = self.insert_pair(index, @intCast(remote_slot));
            }
        }
        return index;
    }

    pub fn add_remote(self: *Agent, candidate: Candidate) !u8 {
        if (self.state != .checking) return error.IceCandidatesFrozen;
        try validate_candidate(candidate);
        if (candidate.base != null) return error.IceInvalidBase;
        if (self.remote_index(candidate.address)) |index| return index;
        if (self.remote_count == self.remotes.len) return error.IceRemoteCandidatesFull;
        var count: usize = 0;
        for (self.locals[0..self.local_count]) |local| {
            if (socket_kind(local.kind) and
                address_policy.same_family(local.address, candidate.address))
                count += 1;
        }
        if (count > self.pairs.len - self.pair_count) return error.IcePairsFull;
        const index = self.remote_count;
        self.remotes[index] = candidate;
        self.remote_count += 1;
        for (self.locals[0..self.local_count], 0..) |local, local_index| {
            if (socket_kind(local.kind) and
                address_policy.same_family(local.address, candidate.address))
                _ = self.insert_pair(@intCast(local_index), index);
        }
        return index;
    }

    fn insert_pair(self: *Agent, local: u8, remote: u8) u8 {
        std.debug.assert(self.pair_count < self.pairs.len);
        const index: u8 = @intCast(self.pair_count);
        self.pairs[index] = .{
            .local = local,
            .remote = remote,
            .priority = types.pair_priority(
                self.locals[local].priority,
                self.remotes[remote].priority,
                self.options.role,
            ),
            .valid_pair = index,
        };
        self.pair_count += 1;
        return index;
    }

    fn remote_index(self: *const Agent, address: std.Io.net.IpAddress) ?u8 {
        for (self.remotes[0..self.remote_count], 0..) |remote, index| {
            if (remote.address.eql(&address)) return @intCast(index);
        }
        return null;
    }

    fn pair_index(self: *const Agent, local: u8, remote: u8) ?u8 {
        for (self.pairs[0..self.pair_count], 0..) |pair, index| {
            if (pair.local == local and pair.remote == remote) return @intCast(index);
        }
        return null;
    }

    pub fn local_socket(self: *const Agent, local: u8) u8 {
        return self.locals[local].base orelse local;
    }

    pub fn receive(self: *Agent, input: struct {
        local_socket: u8,
        from: std.Io.net.IpAddress,
        bytes: []const u8,
        now_ms: u64,
    }) !void {
        try self.advance_time(input.now_ms);
        if (input.local_socket >= self.local_count or
            !socket_kind(self.locals[input.local_socket].kind)) return error.IceInvalidBase;
        try address_policy.validate_peer(input.from);
        if (!address_policy.same_family(self.locals[input.local_socket].address, input.from))
            return error.IceWrongSource;
        if (overlap(std.mem.asBytes(self), input.bytes)) return error.IceAliasedBuffer;
        var attributes: [stun.attributes_max]stun.Attribute = undefined;
        const parsed = try stun.parse(input.bytes, &attributes);
        if (parsed.header.class == .request) {
            const request = try wire.decode_request(input.bytes, .{
                .local = &self.options.local,
                .remote = &self.options.remote,
            }, &attributes);
            try self.accept_request(input.local_socket, input.from, request, input.now_ms);
        } else if (parsed.header.class == .success or parsed.header.class == .failure) {
            const index = self.find_transaction(parsed.header.transaction) orelse
                return error.IceUnknownTransaction;
            const transaction = self.transactions[index];
            const pair = self.pairs[transaction.pair];
            if (self.local_socket(pair.local) != input.local_socket or
                !self.remotes[pair.remote].address.eql(&input.from)) return error.IceWrongSource;
            if (input.now_ms >= transaction.finish_ms) return error.IceUnknownTransaction;
            const response = try wire.decode_response(
                input.bytes,
                &self.options.remote,
                &attributes,
            );
            try self.accept_response(index, response, input.now_ms);
        } else return error.IceUnexpectedClass;
        self.packets +|= 1;
    }

    fn accept_request(
        self: *Agent,
        local: u8,
        from: std.Io.net.IpAddress,
        request: wire.Request,
        now_ms: u64,
    ) !void {
        if (self.response_count == self.responses.len) return error.IceResponsesFull;
        const conflict = self.role_conflict(request);
        if (!conflict) {
            var remote = self.remote_index(from);
            if (remote == null) {
                const priority = request.priority orelse return error.IceMissingPriority;
                if (self.remote_count == self.remotes.len) return error.IceRemoteCandidatesFull;
                if (self.pair_count == self.pairs.len) return error.IcePairsFull;
                const index = self.remote_count;
                self.remotes[index] = .{
                    .address = from,
                    .priority = priority,
                    .foundation = try next_foundation(self.remotes[0..self.remote_count]),
                    .kind = .peer_reflexive,
                };
                self.remote_count += 1;
                remote = index;
            }
            var pair = self.pair_index(local, remote.?);
            if (pair == null) {
                if (self.pair_count == self.pairs.len) return error.IcePairsFull;
                pair = self.insert_pair(local, remote.?);
            }
            if (request.priority == null and self.selected != self.pairs[pair.?].valid_pair)
                return error.IceMissingPriority;
            if (request.role) |role| {
                if (role == self.options.role) self.change_role(opposite(role));
            }
            if (request.nominate) self.pairs[pair.?].nomination_received = true;
            if (self.pairs[pair.?].state == .succeeded) {
                if (request.nominate) {
                    const valid = self.pairs[pair.?].valid_pair;
                    const consent = self.pairs[valid].consent_ms;
                    if (consent != null and now_ms - consent.? < types.consent_expiry_ms)
                        try self.select(valid, now_ms)
                    else
                        try self.trigger(pair.?);
                }
            } else try self.trigger(pair.?);
        }
        const tail = (self.response_head + self.response_count) % types.responses_max;
        self.responses[tail] = .{
            .transaction = request.transaction,
            .destination = from,
            .local = local,
            .role_conflict = conflict,
        };
        self.response_count += 1;
    }

    fn role_conflict(self: *const Agent, request: wire.Request) bool {
        const role = request.role orelse return false;
        if (role != self.options.role) return false;
        return if (role == .controlling)
            self.options.tiebreaker >= request.tiebreaker
        else
            self.options.tiebreaker < request.tiebreaker;
    }

    fn change_role(self: *Agent, role: wire.Role) void {
        self.options.role = role;
        for (self.pairs[0..self.pair_count]) |*pair| {
            pair.priority = types.pair_priority(
                self.locals[pair.local].priority,
                self.remotes[pair.remote].priority,
                role,
            );
        }
    }

    fn trigger(self: *Agent, index: u8) !void {
        if (self.pairs[index].trigger_order == 0) {
            self.trigger_sequence = std.math.add(u64, self.trigger_sequence, 1) catch
                return error.IceCounterExhausted;
            self.pairs[index].trigger_order = self.trigger_sequence;
        }
        for (&self.transactions) |*transaction| {
            if (transaction.active and transaction.pair == index and
                transaction.purpose == .connectivity) transaction.canceled = true;
        }
        self.pairs[index].state = .waiting;
    }

    fn find_transaction(self: *const Agent, id: [12]u8) ?u8 {
        for (self.transactions, 0..) |transaction, index| {
            if (transaction.active and std.mem.eql(u8, &transaction.id, &id))
                return @intCast(index);
        }
        return null;
    }

    fn accept_response(self: *Agent, index: u8, response: wire.Response, now_ms: u64) !void {
        const transaction = self.transactions[index];
        if (response.error_code) |code| {
            self.transactions[index].active = false;
            if (code == 403 and transaction.purpose == .consent)
                return self.fail(error.IceConsentRevoked);
            if (code == 487) {
                if (transaction.role == self.options.role)
                    self.change_role(opposite(transaction.role));
                const random = try self.entropy_block();
                self.options.tiebreaker = std.mem.readInt(u64, random[16..24], .big);
                try self.trigger(transaction.pair);
            } else if (transaction.purpose != .consent) {
                self.pairs[transaction.pair].state = .failed;
            }
            return;
        }
        const valid = try self.valid_pair(transaction.pair, response.mapped.?);
        self.transactions[index].active = false;
        self.pairs[transaction.pair].trigger_order = 0;
        self.pairs[transaction.pair].state = .succeeded;
        self.pairs[transaction.pair].valid_pair = valid;
        self.pairs[valid].state = .succeeded;
        self.pairs[valid].consent_ms = now_ms;
        if (transaction.purpose == .nomination or
            self.pairs[transaction.pair].nomination_received) try self.select(valid, now_ms);
    }

    fn valid_pair(self: *Agent, original: u8, mapped: std.Io.net.IpAddress) !u8 {
        try address_policy.validate_peer(mapped);
        const pair = self.pairs[original];
        const base = self.local_socket(pair.local);
        if (!address_policy.same_family(mapped, self.locals[base].address))
            return error.IceWrongMappedFamily;
        var local: ?u8 = null;
        for (self.locals[0..self.local_count], 0..) |candidate, index| {
            if (self.local_socket(@intCast(index)) == base and candidate.address.eql(&mapped)) {
                local = @intCast(index);
                break;
            }
        }
        if (local) |index| {
            if (self.pair_index(index, pair.remote)) |valid| return valid;
        }
        if (self.pair_count == self.pairs.len) return error.IcePairsFull;
        if (local == null) {
            if (self.local_count == self.locals.len) return error.IceLocalCandidatesFull;
            const index = self.local_count;
            self.locals[index] = .{
                .address = mapped,
                .priority = types.reflexive_priority(self.locals[pair.local].priority),
                .foundation = try next_foundation(self.locals[0..self.local_count]),
                .kind = .peer_reflexive,
                .base = base,
            };
            self.local_count += 1;
            local = index;
        }
        return self.insert_pair(local.?, pair.remote);
    }

    fn select(self: *Agent, index: u8, now_ms: u64) !void {
        if (self.selected) |current| {
            if (current != index) return error.IceRenominationUnsupported;
            return;
        }
        if (self.pairs[index].consent_ms == null) return error.IceConsentNotEstablished;
        const random = try self.entropy_block();
        self.pairs[index].nominated = true;
        self.selected = index;
        self.state = .connected;
        self.consent_at_ms = now_ms + 4000 + std.mem.readInt(u16, random[0..2], .big) % 2001;
        for (&self.transactions) |*transaction| transaction.active = false;
    }

    pub fn selected_pair(self: *const Agent, now_ms: u64) ?types.Selected {
        if (!self.can_send(now_ms)) return null;
        const pair = self.pairs[self.selected.?];
        return .{
            .local = self.locals[pair.local],
            .remote = self.remotes[pair.remote],
            .local_socket = self.local_socket(pair.local),
            .consent_ms = pair.consent_ms.?,
        };
    }

    pub fn can_send(self: *const Agent, now_ms: u64) bool {
        if (self.state != .connected or now_ms < self.last_ms) return false;
        const index = self.selected orelse return false;
        const consent = self.pairs[index].consent_ms orelse return false;
        return now_ms >= consent and now_ms - consent < types.consent_expiry_ms;
    }

    pub fn tick(self: *Agent, now_ms: u64) !void {
        try self.advance_time(now_ms);
    }

    pub fn poll(self: *Agent, now_ms: u64, output: []u8) !?Datagram {
        try self.advance_time(now_ms);
        if (overlap(std.mem.asBytes(self), output)) return error.IceAliasedBuffer;
        if (self.response_count != 0) {
            const response = self.responses[self.response_head];
            const bytes = try wire.encode_response(.{
                .transaction = response.transaction,
                .source = response.destination,
                .local = &self.options.local,
                .role_conflict = response.role_conflict,
            }, output);
            self.response_head = (self.response_head + 1) % types.responses_max;
            self.response_count -= 1;
            return .{
                .local_socket = response.local,
                .destination = response.destination,
                .bytes = bytes,
            };
        }
        for (&self.transactions) |*transaction| {
            if (!transaction.active) continue;
            if (now_ms >= transaction.finish_ms) {
                transaction.active = false;
                if (!transaction.canceled and transaction.purpose != .consent)
                    self.pairs[transaction.pair].state = .failed;
            } else if (!transaction.canceled and now_ms >= transaction.next_ms and
                transaction.purpose != .consent)
            {
                return try self.transmit(transaction, now_ms, output);
            }
        }
        if (now_ms < self.pacing_at_ms) return null;
        const free = self.free_transaction() orelse return null;
        if (self.state == .connected) {
            if (now_ms < self.consent_at_ms) return null;
            const bytes = try self.start_transaction(
                free,
                self.selected.?,
                .consent,
                now_ms,
                output,
            );
            const random = try self.entropy_block();
            self.consent_at_ms = now_ms + 4000 + std.mem.readInt(u16, random[0..2], .big) % 2001;
            return bytes;
        }
        if (self.next_triggered()) |index|
            return try self.start_transaction(free, index, .connectivity, now_ms, output);
        if (self.options.role == .controlling) {
            if (self.best_valid()) |index|
                return try self.start_transaction(free, index, .nomination, now_ms, output);
        }
        self.unfreeze();
        const index = self.best_waiting() orelse return null;
        return try self.start_transaction(free, index, .connectivity, now_ms, output);
    }

    fn free_transaction(self: *const Agent) ?u8 {
        for (self.transactions, 0..) |transaction, index| {
            if (!transaction.active) return @intCast(index);
        }
        return null;
    }

    fn next_triggered(self: *const Agent) ?u8 {
        var result: ?u8 = null;
        var order: u64 = std.math.maxInt(u64);
        for (self.pairs[0..self.pair_count], 0..) |pair, index| {
            if (pair.trigger_order != 0 and pair.trigger_order < order) {
                result = @intCast(index);
                order = pair.trigger_order;
            }
        }
        return result;
    }

    fn best_valid(self: *const Agent) ?u8 {
        for (self.transactions) |transaction| {
            if (transaction.active and transaction.purpose == .nomination) return null;
        }
        var result: ?u8 = null;
        for (self.pairs[0..self.pair_count], 0..) |pair, index| {
            if (pair.state != .succeeded or pair.valid_pair != index) continue;
            var active = false;
            for (self.transactions) |transaction| {
                if (transaction.active and transaction.pair == index and
                    transaction.purpose == .nomination) active = true;
            }
            if (!active and (result == null or pair.priority > self.pairs[result.?].priority))
                result = @intCast(index);
        }
        return result;
    }

    fn best_waiting(self: *const Agent) ?u8 {
        var result: ?u8 = null;
        for (self.pairs[0..self.pair_count], 0..) |pair, index| {
            if (pair.state != .waiting) continue;
            if (result == null or pair.priority > self.pairs[result.?].priority)
                result = @intCast(index);
        }
        return result;
    }

    fn same_foundation(self: *const Agent, first: types.Pair, second: types.Pair) bool {
        return self.locals[first.local].foundation == self.locals[second.local].foundation and
            self.remotes[first.remote].foundation == self.remotes[second.remote].foundation;
    }

    fn unfreeze(self: *Agent) void {
        for (self.pairs[0..self.pair_count]) |*pair| {
            if (pair.state != .frozen) continue;
            var blocked = false;
            for (self.pairs[0..self.pair_count]) |other| {
                if (!self.same_foundation(pair.*, other)) continue;
                if (other.state == .waiting or other.state == .in_progress or
                    (other.state == .frozen and other.priority > pair.priority)) blocked = true;
            }
            if (!blocked) pair.state = .waiting;
        }
    }

    fn start_transaction(
        self: *Agent,
        slot: u8,
        pair_index_value: u8,
        purpose: types.Purpose,
        now_ms: u64,
        output: []u8,
    ) !Datagram {
        const random = try self.entropy_block();
        var active: u32 = 0;
        for (self.pairs[0..self.pair_count]) |pair| {
            if (pair.state == .waiting or pair.state == .in_progress) active += 1;
        }
        const rto_ms = @max(500, active * types.pacing_ms);
        const lifetime_ms: u64 = if (purpose == .consent) 30000 else @as(u64, rto_ms) * 79;
        var transaction: types.Transaction = .{
            .active = true,
            .id = random[0..12].*,
            .pair = pair_index_value,
            .purpose = purpose,
            .role = self.options.role,
            .tiebreaker = self.options.tiebreaker,
            .rto_ms = rto_ms,
            .next_ms = now_ms,
            .finish_ms = now_ms + lifetime_ms,
        };
        const result = try self.transmit(&transaction, now_ms, output);
        self.transactions[slot] = transaction;
        if (purpose == .connectivity) {
            self.pairs[pair_index_value].state = .in_progress;
            self.pairs[pair_index_value].trigger_order = 0;
        }
        self.started = true;
        self.pacing_at_ms = now_ms + types.pacing_ms;
        return result;
    }

    fn transmit(
        self: *Agent,
        transaction: *types.Transaction,
        now_ms: u64,
        output: []u8,
    ) !Datagram {
        const pair = self.pairs[transaction.pair];
        const bytes = try wire.encode_check(.{
            .local = &self.options.local,
            .remote = &self.options.remote,
            .transaction = transaction.id,
            .role = transaction.role,
            .tiebreaker = transaction.tiebreaker,
            .priority = types.reflexive_priority(self.locals[pair.local].priority),
            .nominate = transaction.purpose == .nomination,
        }, output);
        transaction.attempts += 1;
        const exponent: u5 = @intCast(transaction.attempts - 1);
        const multiplier: u32 = if (transaction.attempts >= 7) 16 else @as(u32, 1) << exponent;
        transaction.next_ms = if (transaction.purpose == .consent or transaction.attempts >= 7)
            transaction.finish_ms
        else
            now_ms + @as(u64, transaction.rto_ms) * multiplier;
        return .{
            .local_socket = self.local_socket(pair.local),
            .destination = self.remotes[pair.remote].address,
            .bytes = bytes,
        };
    }

    fn entropy_block(self: *Agent) ![32]u8 {
        const sequence = std.math.add(u64, self.sequence, 1) catch return error.IceCounterExhausted;
        var input: [12]u8 = undefined;
        std.mem.writeInt(u32, input[0..4], self.generation, .big);
        std.mem.writeInt(u64, input[4..12], sequence, .big);
        var result: [32]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&result, &input, &self.options.seed);
        self.sequence = sequence;
        return result;
    }

    fn check_time(self: *const Agent, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        try validate_time(now_ms);
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (self.state == .checking and now_ms >= self.deadline_ms) return error.IceTimeout;
        if (self.state == .connected and !self.can_send(now_ms)) return error.IceConsentExpired;
    }

    fn advance_time(self: *Agent, now_ms: u64) !void {
        self.check_time(now_ms) catch |err| {
            if (err == error.IceTimeout or err == error.IceConsentExpired) return self.fail(err);
            return err;
        };
        self.last_ms = now_ms;
    }

    fn fail(self: *Agent, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Agent, failure: anyerror) void {
        if (self.failure == null) self.failure = failure;
        self.state = .failed;
        self.response_count = 0;
        for (&self.transactions) |*transaction| transaction.active = false;
    }

    pub fn cancel(self: *Agent) void {
        self.stop(error.IceCanceled);
        self.state = .closed;
    }
};

fn socket_kind(kind: types.Kind) bool {
    return kind == .host or kind == .relay;
}

fn validate_candidate(candidate: Candidate) !void {
    try address_policy.validate_peer(candidate.address);
    if (candidate.priority == 0 or candidate.priority > std.math.maxInt(i32))
        return error.IceInvalidPriority;
}

fn validate_time(now_ms: u64) !void {
    if (now_ms > std.math.maxInt(u64) - 1048576) return error.TimeOverflow;
}

fn next_foundation(candidates: []const Candidate) !u32 {
    for (0..types.remote_candidates_max + 1) |attempt| {
        const proposed: u32 = @intCast(attempt + 1);
        var found = false;
        for (candidates) |candidate| {
            if (candidate.foundation == proposed) found = true;
        }
        if (!found) return proposed;
    }
    return error.IceFoundationsFull;
}

fn opposite(role: wire.Role) wire.Role {
    return if (role == .controlling) .controlled else .controlling;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

const Fixture = struct {
    first: Agent,
    second: Agent,
    now_ms: u64 = 0,
    output: [2][stun.datagram_bytes_max]u8 = undefined,

    fn init(options: struct {
        roles: [2]wire.Role = .{ .controlling, .controlled },
        learn_remote: bool = false,
        ipv6: bool = false,
        relay: bool = false,
    }) !Fixture {
        const first = try credentials.Credentials.init(.{
            .ufrag = "aaaa",
            .password = "aaaaaaaaaaaaaaaaaaaaaa",
        });
        const second = try credentials.Credentials.init(.{
            .ufrag = "bbbb",
            .password = "bbbbbbbbbbbbbbbbbbbbbb",
        });
        var result: Fixture = .{
            .first = try Agent.init(.{
                .local = first,
                .remote = second,
                .seed = @splat(1),
                .tiebreaker = 1,
                .role = options.roles[0],
                .now_ms = 0,
            }),
            .second = try Agent.init(.{
                .local = second,
                .remote = first,
                .seed = @splat(2),
                .tiebreaker = 2,
                .role = options.roles[1],
                .now_ms = 0,
            }),
        };
        const a: std.Io.net.IpAddress = if (options.ipv6)
            .{ .ip6 = .loopback(40001) }
        else
            .{ .ip4 = .loopback(40001) };
        const b: std.Io.net.IpAddress = if (options.ipv6)
            .{ .ip6 = .loopback(40002) }
        else
            .{ .ip4 = .loopback(40002) };
        _ = try result.first.add_local(.{
            .address = a,
            .kind = if (options.relay) .relay else .host,
            .priority = if (options.relay) 16777215 else 2130706431,
        });
        _ = try result.second.add_local(.{ .address = b });
        _ = try result.first.add_remote(.{ .address = b });
        if (!options.learn_remote) _ = try result.second.add_remote(.{ .address = a });
        return result;
    }

    fn step(self: *Fixture, drop: bool) !void {
        for (0..2) |side| {
            const sender = if (side == 0) &self.first else &self.second;
            const receiver = if (side == 0) &self.second else &self.first;
            for (0..16) |_| {
                const datagram = try sender.poll(self.now_ms, &self.output[side]) orelse break;
                if (drop) continue;
                try receiver.receive(.{
                    .local_socket = 0,
                    .from = sender.locals[datagram.local_socket].address,
                    .bytes = datagram.bytes,
                    .now_ms = self.now_ms,
                });
            }
        }
        self.now_ms += 50;
    }

    fn connect(self: *Fixture) !void {
        for (0..200) |_| {
            try self.step(false);
            if (self.first.can_send(self.now_ms) and self.second.can_send(self.now_ms)) return;
        }
        return error.TestIceNotConnected;
    }
};

test "ICE agent: authenticated checks and regular nomination require mutual success" {
    var fixture = try Fixture.init(.{});
    try std.testing.expect(!fixture.first.can_send(0));
    try fixture.connect();
    try std.testing.expectEqual(types.State.connected, fixture.first.state);
    try std.testing.expectEqual(types.State.connected, fixture.second.state);
    try std.testing.expect(fixture.first.pairs[fixture.first.selected.?].nominated);
    try std.testing.expect(fixture.second.pairs[fixture.second.selected.?].nominated);
    try std.testing.expectEqual(
        @as(u16, 40002),
        fixture.first.selected_pair(fixture.now_ms).?.remote.address.getPort(),
    );
}

test "ICE agent: the authenticated packet statistic saturates and consent keeps renewing" {
    var fixture = try Fixture.init(.{});
    try fixture.connect();
    fixture.first.packets = 8388608;
    fixture.second.packets = std.math.maxInt(u32);
    for (0..800) |_| try fixture.step(false);
    try std.testing.expect(fixture.first.packets > 8388608);
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.second.packets);
    try std.testing.expect(fixture.first.can_send(fixture.now_ms));
    try std.testing.expect(fixture.second.can_send(fixture.now_ms));
}

test "ICE agent: learned candidates and role conflicts converge" {
    const conflicts = [_][2]wire.Role{
        .{ .controlling, .controlling }, .{ .controlled, .controlled },
    };
    for (conflicts) |roles| {
        var fixture = try Fixture.init(.{ .roles = roles, .learn_remote = true });
        try fixture.connect();
        try std.testing.expect(fixture.first.options.role != fixture.second.options.role);
        try std.testing.expectEqual(@as(u8, 1), fixture.second.remote_count);
        try std.testing.expectEqual(types.Kind.peer_reflexive, fixture.second.remotes[0].kind);
    }
}

test "ICE agent: consent loss is terminal and an incoming request cannot renew consent" {
    var fixture = try Fixture.init(.{});
    try fixture.connect();
    const consent = fixture.first.selected_pair(fixture.now_ms).?.consent_ms;
    const request = try wire.encode_check(.{
        .local = &fixture.second.options.local,
        .remote = &fixture.first.options.local,
        .transaction = @splat(3),
        .role = fixture.second.options.role,
        .tiebreaker = fixture.second.options.tiebreaker,
        .priority = types.reflexive_priority(fixture.second.locals[0].priority),
    }, &fixture.output[1]);
    try fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = request,
        .now_ms = consent + types.consent_expiry_ms - 1,
    });
    try std.testing.expectEqual(
        consent,
        fixture.first.selected_pair(consent + types.consent_expiry_ms - 1).?.consent_ms,
    );
    fixture.now_ms = consent + types.consent_expiry_ms;
    try std.testing.expect(!fixture.first.can_send(fixture.now_ms));
    try std.testing.expectError(
        error.IceConsentExpired,
        fixture.first.poll(fixture.now_ms, &fixture.output[0]),
    );
    try std.testing.expectEqual(types.State.failed, fixture.first.state);
    try std.testing.expectEqual(@as(u8, 0), fixture.first.response_count);
}

test "ICE agent: deterministic loss retransmits unchanged IDs and integrity before convergence" {
    var fixture = try Fixture.init(.{});
    const first = (try fixture.first.poll(0, &fixture.output[0])).?;
    const length = first.bytes.len;
    var saved: [stun.datagram_bytes_max]u8 = undefined;
    @memcpy(saved[0..length], first.bytes);
    const repeated = (try fixture.first.poll(500, &fixture.output[0])).?;
    try std.testing.expectEqualSlices(u8, saved[0..length], repeated.bytes);
    fixture.now_ms = 500;
    try fixture.connect();
}

test "ICE agent: invalid authentication and wrong response source cannot change role or consent" {
    var fixture = try Fixture.init(.{});
    var wrong = fixture.first.options.remote;
    wrong.secret[0] = 'z';
    const request = try wire.encode_check(.{
        .local = &fixture.first.options.local,
        .remote = &wrong,
        .transaction = @splat(3),
        .role = .controlling,
        .tiebreaker = 99,
        .priority = types.reflexive_priority(2130706431),
    }, &fixture.output[0]);
    try std.testing.expectError(error.StunInvalidIntegrity, fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = request,
        .now_ms = 0,
    }));
    try std.testing.expectEqual(@as(u8, 0), fixture.second.response_count);
    try std.testing.expectEqual(wire.Role.controlled, fixture.second.options.role);
    const check = (try fixture.first.poll(0, &fixture.output[0])).?;
    try fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = check.bytes,
        .now_ms = 0,
    });
    const response = (try fixture.second.poll(0, &fixture.output[1])).?;
    try std.testing.expectError(error.IceWrongSource, fixture.first.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40003) },
        .bytes = response.bytes,
        .now_ms = 0,
    }));
    try std.testing.expect(!fixture.first.can_send(0));
    try fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = response.bytes,
        .now_ms = 0,
    });
    try std.testing.expect(!fixture.first.can_send(0));
    try std.testing.expectError(error.IceUnknownTransaction, fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = response.bytes,
        .now_ms = 0,
    }));
}

test "ICE agent: IPv6 nomination and consent renewal remain bounded beyond initial expiry" {
    var fixture = try Fixture.init(.{ .ipv6 = true });
    try fixture.connect();
    for (0..800) |_| try fixture.step(false);
    try std.testing.expect(fixture.first.can_send(fixture.now_ms));
    try std.testing.expect(fixture.second.can_send(fixture.now_ms));
    try std.testing.expect(fixture.first.selected_pair(fixture.now_ms).?.consent_ms > 30000);
    try std.testing.expectEqual(@as(u8, 1), fixture.first.local_count);
    try std.testing.expectEqual(@as(u16, 1), fixture.first.pair_count);
}

test "ICE agent: restart changes transaction generation and rejects old credentials and response" {
    var fixture = try Fixture.init(.{});
    const check = (try fixture.first.poll(0, &fixture.output[0])).?;
    try fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = check.bytes,
        .now_ms = 0,
    });
    const response = (try fixture.second.poll(0, &fixture.output[1])).?;
    var saved: [stun.datagram_bytes_max]u8 = undefined;
    @memcpy(saved[0..response.bytes.len], response.bytes);
    var options = fixture.first.options;
    try std.testing.expectError(
        error.IceRestartCredentialsRequired,
        fixture.first.restart(options),
    );
    options.local = try credentials.Credentials.init(.{
        .ufrag = "cccc",
        .password = "cccccccccccccccccccccc",
    });
    options.now_ms = 50;
    try fixture.first.restart(options);
    try std.testing.expectEqual(@as(u32, 1), fixture.first.generation);
    _ = try fixture.first.add_local(.{ .address = .{ .ip4 = .loopback(40001) } });
    _ = try fixture.first.add_remote(.{ .address = .{ .ip4 = .loopback(40002) } });
    const next = (try fixture.first.poll(50, &fixture.output[0])).?;
    try std.testing.expect(!std.mem.eql(u8, next.bytes[8..20], saved[8..20]));
    try std.testing.expectError(error.IceUnknownTransaction, fixture.first.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = saved[0..response.bytes.len],
        .now_ms = 50,
    }));
    try std.testing.expect(!fixture.first.can_send(50));
}

test "ICE agent: response queue exhaustion and small output preserve pending work" {
    var fixture = try Fixture.init(.{});
    const check = (try fixture.first.poll(0, &fixture.output[0])).?;
    for (0..types.responses_max) |_| try fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = check.bytes,
        .now_ms = 0,
    });
    try std.testing.expectError(error.IceResponsesFull, fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = check.bytes,
        .now_ms = 0,
    }));
    try std.testing.expectEqual(@as(u8, types.responses_max), fixture.second.response_count);
    try std.testing.expectError(error.BufferTooSmall, fixture.second.poll(0, &.{}));
    try std.testing.expectEqual(@as(u8, types.responses_max), fixture.second.response_count);
    _ = (try fixture.second.poll(0, &fixture.output[1])).?;
    try std.testing.expectEqual(@as(u8, types.responses_max - 1), fixture.second.response_count);
}

test "ICE agent: candidate and pair capacities saturate without growth" {
    var fixture = try Fixture.init(.{});
    fixture.first = try Agent.init(fixture.first.options);
    for (0..types.local_candidates_max) |index| {
        _ = try fixture.first.add_local(.{
            .address = .{ .ip4 = .loopback(@intCast(41000 + index)) },
        });
    }
    for (0..types.remote_candidates_max) |index| {
        _ = try fixture.first.add_remote(.{
            .address = .{ .ip4 = .loopback(@intCast(42000 + index)) },
        });
    }
    try std.testing.expectEqual(@as(u16, types.pairs_max), fixture.first.pair_count);
    try std.testing.expectError(error.IceLocalCandidatesFull, fixture.first.add_local(.{
        .address = .{ .ip4 = .loopback(43000) },
    }));
    try std.testing.expectError(error.IceRemoteCandidatesFull, fixture.first.add_remote(.{
        .address = .{ .ip4 = .loopback(43000) },
    }));
    try std.testing.expectEqual(@as(u8, 0), try fixture.first.add_remote(.{
        .address = .{ .ip4 = .loopback(42000) },
    }));
    try std.testing.expect(@sizeOf(Agent) <= 65536);
}

test "ICE agent: invalid restart credentials cannot bypass validation" {
    var fixture = try Fixture.init(.{});
    var options = fixture.first.options;
    options.local.fragment_length = 255;
    try std.testing.expectError(error.IceInvalidCredentials, fixture.first.restart(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.first.generation);
    try std.testing.expectEqual(@as(u8, 1), fixture.first.local_count);
}

test "ICE agent: expired receive and cancel cannot revive permission with an older timestamp" {
    var fixture = try Fixture.init(.{});
    try fixture.connect();
    const consent = fixture.first.selected_pair(fixture.now_ms).?.consent_ms;
    try std.testing.expectError(error.IceConsentExpired, fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = &.{},
        .now_ms = consent + types.consent_expiry_ms,
    }));
    try std.testing.expect(!fixture.first.can_send(consent));
    fixture.second.cancel();
    try std.testing.expect(!fixture.second.can_send(fixture.now_ms));
    try std.testing.expectError(
        error.IceCanceled,
        fixture.second.poll(fixture.now_ms, &fixture.output[1]),
    );
}

test "ICE agent: consent probes have fresh transaction IDs and are never retransmitted" {
    var fixture = try Fixture.init(.{});
    try fixture.connect();
    const time = fixture.first.consent_at_ms;
    const first = (try fixture.first.poll(time, &fixture.output[0])).?;
    const transaction = first.bytes[8..20].*;
    try std.testing.expect((try fixture.first.poll(time + 500, &fixture.output[0])) == null);
    const second = (try fixture.first.poll(fixture.first.consent_at_ms, &fixture.output[0])).?;
    try std.testing.expect(!std.mem.eql(u8, &transaction, second.bytes[8..20]));
}

test "ICE agent: mapped local candidate retains its base socket through nomination" {
    var fixture = try Fixture.init(.{});
    const mapped: std.Io.net.IpAddress = .{ .ip4 = .loopback(45001) };
    var attributes: [stun.attributes_max]stun.Attribute = undefined;
    for (0..2) |phase| {
        const now_ms: u64 = @intCast(phase * 50);
        const check = (try fixture.first.poll(now_ms, &fixture.output[0])).?;
        const request = try wire.decode_request(check.bytes, .{
            .local = &fixture.second.options.local,
            .remote = &fixture.first.options.local,
        }, &attributes);
        try std.testing.expectEqual(phase == 1, request.nominate);
        try std.testing.expectEqual(@as(u8, 0), check.local_socket);
        const response = try wire.encode_response(.{
            .transaction = request.transaction,
            .source = mapped,
            .local = &fixture.second.options.local,
        }, &fixture.output[1]);
        try fixture.first.receive(.{
            .local_socket = 0,
            .from = fixture.second.locals[0].address,
            .bytes = response,
            .now_ms = now_ms,
        });
    }
    const selected = fixture.first.selected_pair(50).?;
    try std.testing.expect(selected.local.address.eql(&mapped));
    try std.testing.expectEqual(types.Kind.peer_reflexive, selected.local.kind);
    try std.testing.expectEqual(@as(?u8, 0), selected.local.base);
    try std.testing.expectEqual(@as(u8, 0), selected.local_socket);
    try std.testing.expectEqual(@as(u8, 2), fixture.first.local_count);
    try std.testing.expectEqual(@as(u16, 2), fixture.first.pair_count);
}

test "ICE agent: reordered triggered check accepts a canceled transaction response once" {
    var fixture = try Fixture.init(.{});
    const check = (try fixture.first.poll(0, &fixture.output[0])).?;
    try fixture.second.receive(.{
        .local_socket = 0,
        .from = fixture.first.locals[0].address,
        .bytes = check.bytes,
        .now_ms = 0,
    });
    const response = (try fixture.second.poll(0, &fixture.output[1])).?;
    var saved: [stun.datagram_bytes_max]u8 = undefined;
    const length = response.bytes.len;
    @memcpy(saved[0..length], response.bytes);
    const triggered = (try fixture.second.poll(0, &fixture.output[1])).?;
    try fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = triggered.bytes,
        .now_ms = 0,
    });
    try std.testing.expect(fixture.first.transactions[0].canceled);
    try fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = saved[0..length],
        .now_ms = 0,
    });
    try std.testing.expectError(error.IceUnknownTransaction, fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = saved[0..length],
        .now_ms = 0,
    }));
    try fixture.connect();
}

test "ICE agent: hostile and authenticated requests never establish unilateral consent" {
    try std.testing.fuzz({}, fuzz_requests, .{});
}

test "ICE agent: two restarted agents reconnect and reject the previous authenticated request" {
    var fixture = try Fixture.init(.{});
    const previous = (try fixture.first.poll(0, &fixture.output[0])).?;
    const length = previous.bytes.len;
    var saved: [stun.datagram_bytes_max]u8 = undefined;
    @memcpy(saved[0..length], previous.bytes);
    try fixture.connect();
    const first = try Credentials.init(.{ .ufrag = "cccc", .password = "cccccccccccccccccccccc" });
    const second = try Credentials.init(.{ .ufrag = "dddd", .password = "dddddddddddddddddddddd" });
    var options = fixture.first.options;
    options.local = first;
    options.remote = second;
    options.now_ms = fixture.now_ms;
    try fixture.first.restart(options);
    options = fixture.second.options;
    options.local = second;
    options.remote = first;
    options.now_ms = fixture.now_ms;
    try fixture.second.restart(options);
    _ = try fixture.first.add_local(.{ .address = .{ .ip4 = .loopback(40001) } });
    _ = try fixture.first.add_remote(.{ .address = .{ .ip4 = .loopback(40002) } });
    _ = try fixture.second.add_local(.{ .address = .{ .ip4 = .loopback(40002) } });
    try std.testing.expectError(error.StunInvalidIntegrity, fixture.second.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40001) },
        .bytes = saved[0..length],
        .now_ms = fixture.now_ms,
    }));
    try std.testing.expect(!fixture.second.can_send(fixture.now_ms));
    try fixture.connect();
    try std.testing.expectEqual(@as(u32, 1), fixture.first.generation);
    try std.testing.expectEqual(@as(u32, 1), fixture.second.generation);
}

test "ICE agent: authenticated consent refusal revokes sending and aliased buffers reject" {
    var fixture = try Fixture.init(.{});
    try std.testing.expectError(
        error.IceAliasedBuffer,
        fixture.first.poll(0, std.mem.asBytes(&fixture.first)),
    );
    try std.testing.expectError(error.IceAliasedBuffer, fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = std.mem.asBytes(&fixture.first),
        .now_ms = 0,
    }));
    try fixture.connect();
    const time = fixture.first.consent_at_ms;
    const request = (try fixture.first.poll(time, &fixture.output[0])).?;
    const response = try stun.encode(.{
        .header = .{ .class = .failure, .transaction = request.bytes[8..20].* },
        .attributes = &.{.{ .kind = wire.error_kind, .value = "\x00\x00\x04\x03Forbidden" }},
        .key = fixture.second.options.local.password(),
    }, &fixture.output[1]);
    try std.testing.expectError(error.IceConsentRevoked, fixture.first.receive(.{
        .local_socket = 0,
        .from = fixture.second.locals[0].address,
        .bytes = response,
        .now_ms = time,
    }));
    try std.testing.expect(!fixture.first.can_send(time));
    try std.testing.expect(!fixture.first.can_send(0));
    try std.testing.expectError(
        error.IceConsentRevoked,
        fixture.first.poll(time, &fixture.output[0]),
    );
}

fn fuzz_requests(_: void, smith: *std.testing.Smith) !void {
    var fixture = try Fixture.init(.{ .learn_remote = true });
    for (0..16) |step| {
        const now_ms: u64 = @intCast(step * 50);
        var bytes = fixture.output[0][0..smith.index(stun.datagram_bytes_max + 1)];
        for (bytes) |*byte| byte.* = smith.value(u8);
        if (smith.value(bool)) {
            const role: wire.Role = if (smith.value(bool)) .controlling else .controlled;
            const encoded = try wire.encode_check(.{
                .local = &fixture.first.options.local,
                .remote = &fixture.second.options.local,
                .transaction = smith.value([12]u8),
                .role = role,
                .tiebreaker = smith.value(u64),
                .priority = @max(1, smith.value(u31)),
                .nominate = role == .controlling and smith.value(bool),
            }, &fixture.output[0]);
            bytes = fixture.output[0][0..encoded.len];
            if (smith.value(bool)) bytes[smith.index(bytes.len)] ^= smith.value(u8);
        }
        fixture.second.receive(.{
            .local_socket = 0,
            .from = .{ .ip4 = .loopback(40001 + @as(u16, smith.value(u4))) },
            .bytes = bytes,
            .now_ms = now_ms,
        }) catch {};
        _ = fixture.second.poll(now_ms, &fixture.output[1]) catch null;
        try std.testing.expect(!fixture.second.can_send(now_ms));
        try std.testing.expect(fixture.second.selected == null);
        try std.testing.expect(fixture.second.remote_count <= types.remote_candidates_max);
        try std.testing.expect(fixture.second.pair_count <= types.pairs_max);
        try std.testing.expect(fixture.second.response_count <= types.responses_max);
    }
}

test "ICE relay: logical relay socket nominates independently of physical routing" {
    for ([_]bool{ false, true }) |ipv6| {
        var fixture = try Fixture.init(.{ .relay = true, .ipv6 = ipv6 });
        try fixture.connect();
        const selected = fixture.first.selected_pair(fixture.now_ms) orelse
            return error.TestIceNotConnected;
        try std.testing.expectEqual(types.Kind.relay, selected.local.kind);
        try std.testing.expectEqual(@as(u8, 0), selected.local_socket);
        try std.testing.expectEqual(@as(?u8, null), selected.local.base);
    }
}

test "ICE relay: relay bases cannot alias host sockets and peer reflexive children keep route" {
    var fixture = try Fixture.init(.{});
    try std.testing.expectError(error.IceCandidateSocketConflict, fixture.first.add_local(.{
        .address = fixture.first.locals[0].address,
        .kind = .relay,
    }));
    const relay: Candidate = .{ .address = .{ .ip4 = .loopback(50001) }, .kind = .relay };
    const slot = try fixture.first.add_local(relay);
    try std.testing.expectError(error.IceInvalidBase, fixture.first.add_local(.{
        .address = .{ .ip4 = .loopback(50002) },
        .kind = .relay,
        .base = 0,
    }));
    const child = try fixture.first.add_local(.{
        .address = .{ .ip4 = .loopback(50003) },
        .kind = .peer_reflexive,
        .base = slot,
    });
    try std.testing.expectEqual(slot, fixture.first.local_socket(child));
}
