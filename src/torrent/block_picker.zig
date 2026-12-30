const std = @import("std");
const builtin = @import("builtin");

pub const pieces_max = 65536;
pub const priority_max = 7;
pub const priority_default = 4;
pub const deadlines_max = 4096;
pub const deadlines_default = 1024;
pub const peers_max = 255;
pub const PeerMask = u256;
pub const block_bytes_default = 16 * 1024;
pub const duplicates_default = 1;

pub const Error = error{
    InvalidLayout,
    TooManyPieces,
    PieceTooLarge,
    BufferTooSmall,
    InvalidPeerIndex,
    InvalidPieceIndex,
    InvalidBlockIndex,
    InvalidPriority,
    TooManyDeadlines,
    UnrequestedBlock,
    InvalidBlockState,
    PieceNotDownloading,
    PieceIncomplete,
    SlotBusy,
    InvalidSlotIndex,
    PieceAlreadyDownloading,
};

pub const BlockState = enum(u8) { none, requested, writing, finished };

pub const Capacity = struct {
    downloading_max: u32,
    blocks_max: u32,
};

pub const Block = struct { piece_index: u32, block_index: u32 };

pub const Deadline = struct { piece_index: u32, deadline_ms: u64 };

pub const Layout = struct {
    piece_count: u32,
    piece_length_bytes: u32,
    last_piece_length_bytes: u32,
    block_bytes: u32 = block_bytes_default,

    pub fn blocks_in_piece(self: Layout, index: u32) u32 {
        const length = if (index + 1 == self.piece_count)
            self.last_piece_length_bytes
        else
            self.piece_length_bytes;
        return (length + self.block_bytes - 1) / self.block_bytes;
    }
};

pub const Pick = struct {
    peer: u8,
    available: []const u8,
    have: []const u8,
    counts: ?[]const u8 = null,
    priorities: ?[]const u8 = null,
    priority_min: u8 = 1,
    deadlines: []const Deadline = &.{},
    sequential: bool = false,
    fresh: bool = true,
    endgame: bool = true,
    owned: bool = false,
    now_ms: u64 = 0,
    urgent_ms: u64 = 0,
    duplicates_max: u8 = duplicates_default,
    duplicable: PeerMask = std.math.maxInt(PeerMask),
    duplicate_blocks_max: usize = std.math.maxInt(usize),
    pieces_max: u32 = std.math.maxInt(u32),
    started_max: u32 = std.math.maxInt(u32),
    output: []Block,
};

const Take = union(enum) { free, duplicate, shared: u32 };

pub const Received = struct {
    duplicate: bool,
    cancel_peers: PeerMask,
};

pub fn Picker(comptime capacity: Capacity) type {
    if (capacity.downloading_max == 0 or capacity.downloading_max > 255)
        @compileError("downloading_max must be between 1 and 255");
    if (capacity.blocks_max == 0) @compileError("blocks_max must be positive");
    return struct {
        const Self = @This();
        const SlotSet = std.StaticBitSet(capacity.downloading_max);

        pub const Downloading = struct {
            piece_index: u32,
            block_count: u32,
            states: []const BlockState,
            requesters: []const PeerMask,

            fn count(self: Downloading, state: BlockState) u32 {
                var total: u32 = 0;
                for (self.states) |value| {
                    total += @intFromBool(value == state);
                }
                return total;
            }
        };

        const Active = struct {
            piece_index: u32,
            block_count: u32,
            states: []BlockState,
            requesters: []PeerMask,
        };
        const cells_max = @as(usize, capacity.downloading_max) * capacity.blocks_max;

        layout: Layout,
        state_cells: [cells_max]BlockState = undefined,
        requester_cells: [cells_max]PeerMask = undefined,
        row_blocks: u32 = capacity.blocks_max,
        occupied_slots: SlotSet = .empty,
        slot_pieces: [capacity.downloading_max]u32 = undefined,
        slot_blocks: [capacity.downloading_max]u32 = undefined,
        slot_free: [capacity.downloading_max]u32 = undefined,
        slot_finished: [capacity.downloading_max]u32 = undefined,
        slot_owners: [capacity.downloading_max]?u8 = undefined,
        downloading_pieces: [pieces_max / 8]u8 = @splat(0),
        cursor: u32 = 0,
        slots_active: u32 = capacity.downloading_max,
        block_counts: ?[]const u16 = null,
        budget_left: u32 = std.math.maxInt(u32),

        pub fn init(layout: Layout) Error!Self {
            const valid = try validate_layout(layout);
            return .{ .layout = valid, .row_blocks = row_length(valid) };
        }

        fn row_length(layout: Layout) u32 {
            if (layout.piece_count == 0) return 1;
            return (layout.piece_length_bytes + layout.block_bytes - 1) / layout.block_bytes;
        }

        fn validate_layout(layout: Layout) Error!Layout {
            if (layout.piece_count > pieces_max) return error.TooManyPieces;
            if (layout.block_bytes == 0) return error.InvalidLayout;
            if (layout.piece_count != 0) {
                if (layout.piece_length_bytes == 0 or layout.last_piece_length_bytes == 0 or
                    layout.last_piece_length_bytes > layout.piece_length_bytes)
                    return error.InvalidLayout;
                const blocks = (layout.piece_length_bytes + layout.block_bytes - 1) /
                    layout.block_bytes;
                if (blocks > capacity.blocks_max) return error.PieceTooLarge;
            }
            return layout;
        }

        fn active_len(self: *const Self) usize {
            return @min(self.slots_active, capacity.downloading_max);
        }

        fn view(self: *const Self, slot: usize) Downloading {
            const first = slot * self.row_blocks;
            const count = self.slot_blocks[slot];
            return .{
                .piece_index = self.slot_pieces[slot],
                .block_count = count,
                .states = self.state_cells[first..][0..count],
                .requesters = self.requester_cells[first..][0..count],
            };
        }

        pub fn slot_cells(self: *Self, slot: usize) Active {
            const first = slot * self.row_blocks;
            const count = self.slot_blocks[slot];
            return .{
                .piece_index = self.slot_pieces[slot],
                .block_count = count,
                .states = self.state_cells[first..][0..count],
                .requesters = self.requester_cells[first..][0..count],
            };
        }

        fn piece_active(self: *const Self, piece_index: u32) bool {
            if (piece_index >= pieces_max) return false;
            return has_bit(&self.downloading_pieces, piece_index);
        }

        fn set_piece_active(self: *Self, piece_index: u32, active: bool) void {
            const bit = @as(u8, 0x80) >> @intCast(piece_index % 8);
            const byte = &self.downloading_pieces[piece_index / 8];
            byte.* = if (active) byte.* | bit else byte.* & ~bit;
        }

        fn vacate(self: *Self, slot: usize) void {
            if (!self.occupied_slots.isSet(slot)) return;
            self.set_piece_active(self.slot_pieces[slot], false);
            self.occupied_slots.unset(slot);
        }

        fn find_slot(self: *const Self, piece_index: u32) ?usize {
            if (!self.piece_active(piece_index)) return null;
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| if (self.slot_pieces[slot] == piece_index) return slot;
            return null;
        }

        pub const Progress = struct { states: []const BlockState, finished: u32 };

        pub fn progress(self: *const Self, piece_index: u32) ?Progress {
            const slot = self.find_slot(piece_index) orelse return null;
            return .{ .states = self.view(slot).states, .finished = self.slot_finished[slot] };
        }

        pub fn entry(self: *const Self, piece_index: u32) ?Downloading {
            const slot = self.find_slot(piece_index) orelse return null;
            return self.view(slot);
        }

        fn occupy(
            self: *Self,
            slot: usize,
            piece_index: u32,
            block_count: u32,
        ) void {
            std.debug.assert(!self.occupied_slots.isSet(slot));
            std.debug.assert(block_count <= self.row_blocks);
            self.set_piece_active(piece_index, true);
            self.occupied_slots.set(slot);
            self.slot_pieces[slot] = piece_index;
            self.slot_blocks[slot] = block_count;
            self.slot_free[slot] = block_count;
            self.slot_finished[slot] = 0;
            self.slot_owners[slot] = null;
            const active = self.slot_cells(slot);
            @memset(active.states, .none);
            @memset(active.requesters, 0);
        }

        pub fn reset(self: *Self) void {
            self.occupied_slots = .empty;
            @memset(&self.downloading_pieces, 0);
            self.cursor = 0;
        }

        pub fn blocks_of(self: *const Self, piece_index: u32) u32 {
            const counts = self.block_counts orelse return self.layout.blocks_in_piece(piece_index);
            if (piece_index >= counts.len) return self.layout.blocks_in_piece(piece_index);
            return @min(counts[piece_index], self.row_blocks);
        }

        pub fn limit_slots(self: *Self, slots_len: u32) Error!void {
            if (slots_len == 0 or slots_len > capacity.downloading_max)
                return error.InvalidSlotIndex;
            for (slots_len..capacity.downloading_max) |slot| {
                if (self.occupied_slots.isSet(slot)) return error.SlotBusy;
            }
            self.slots_active = slots_len;
        }

        pub fn init_in_place(self: *Self, layout: Layout) Error!void {
            _ = try validate_layout(layout);
            self.layout = layout;
            self.row_blocks = row_length(layout);
            self.slots_active = capacity.downloading_max;
            self.block_counts = null;
            self.budget_left = std.math.maxInt(u32);
            self.reset();
        }

        pub fn slot_index(self: *const Self, piece_index: u32) ?usize {
            return self.slot_of(piece_index) catch null;
        }

        pub fn slot_piece(self: *const Self, slot: usize) ?u32 {
            if (slot >= self.active_len() or !self.occupied_slots.isSet(slot)) return null;
            return self.slot_pieces[slot];
        }

        pub fn begin_piece(self: *Self, slot: usize, piece_index: u32) Error!void {
            if (slot >= self.slots_active) return error.InvalidSlotIndex;
            if (piece_index >= self.layout.piece_count) return error.InvalidPieceIndex;
            if (self.occupied_slots.isSet(slot)) return error.SlotBusy;
            if (self.entry(piece_index) != null) return error.PieceAlreadyDownloading;
            self.occupy(slot, piece_index, self.blocks_of(piece_index));
        }

        pub fn idle(self: *const Self, piece_index: u32) bool {
            const active = self.entry(piece_index) orelse return true;
            const settling = active.count(.finished) == active.block_count;
            return !settling and active.count(.requested) == 0 and active.count(.writing) == 0;
        }

        pub fn free_below(self: *const Self, priorities: []const u8, priority: u8) bool {
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| {
                if (self.slot_free[slot] == 0) continue;
                if (priorities[self.slot_pieces[slot]] < priority) return true;
            }
            return false;
        }

        pub fn written_elsewhere(self: *const Self, block: Block) bool {
            const active = self.entry(block.piece_index) orelse return false;
            const own = self.block_state(block) == .writing;
            return active.count(.writing) > @intFromBool(own);
        }

        pub fn write_failed(self: *Self, block: Block) Error!void {
            const slot = try self.block_slot(block);
            const active = self.slot_cells(slot);
            if (active.states[block.block_index] != .writing) return error.InvalidBlockState;
            active.states[block.block_index] = .none;
            self.slot_free[slot] += 1;
        }

        pub fn requested_count(self: *const Self) u32 {
            var total: u32 = 0;
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| total += self.view(slot).count(.requested);
            return total;
        }

        pub fn downloading_count(self: *const Self) u32 {
            return @intCast(self.occupied_slots.count());
        }

        pub fn block_state(self: *const Self, block: Block) BlockState {
            const active = self.entry(block.piece_index) orelse return .none;
            if (block.block_index >= active.block_count) return .none;
            return active.states[block.block_index];
        }

        pub fn requesters(self: *const Self, block: Block) PeerMask {
            const active = self.entry(block.piece_index) orelse return 0;
            if (block.block_index >= active.block_count) return 0;
            return active.requesters[block.block_index];
        }

        pub fn pick(self: *Self, options: Pick) Error![]Block {
            try self.validate(options);
            self.budget_left = self.piece_budget(options);
            var picked = self.pick_deadlines(options, 0);
            picked = self.pick_ordered(options, picked);
            if (picked == 0 and options.endgame and self.in_endgame(options)) {
                picked = self.pick_busy(options, picked);
            }
            return options.output[0..picked];
        }

        pub fn pick_duplicates(self: *Self, options: Pick) Error![]Block {
            try self.validate(options);
            self.budget_left = self.piece_budget(options);
            if (!self.in_endgame(options)) return options.output[0..0];
            return options.output[0..self.pick_busy(options, 0)];
        }

        pub fn abort(self: *Self, peer: u8, block: Block) Error!void {
            if (peer >= peers_max) return error.InvalidPeerIndex;
            const slot = try self.block_slot(block);
            const active = self.slot_cells(slot);
            const bit = peer_bit(peer);
            if (active.requesters[block.block_index] & bit == 0) return;
            active.requesters[block.block_index] &= ~bit;
            if (active.requesters[block.block_index] != 0 or
                active.states[block.block_index] != .requested) return;
            active.states[block.block_index] = .none;
            self.slot_free[slot] += 1;
        }

        pub fn abort_peer(self: *Self, peer: u8) Error!void {
            if (peer >= peers_max) return error.InvalidPeerIndex;
            const bit = peer_bit(peer);
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| {
                const active = self.slot_cells(slot);
                for (active.states, active.requesters) |*state, *mask| {
                    if (mask.* & bit == 0) continue;
                    mask.* &= ~bit;
                    if (mask.* != 0 or state.* != .requested) continue;
                    state.* = .none;
                    self.slot_free[slot] += 1;
                }
            }
        }

        pub fn mark_writing(self: *Self, peer: u8, block: Block) Error!Received {
            if (peer >= peers_max) return error.InvalidPeerIndex;
            const slot = self.block_slot(block) catch |err| {
                if (err == error.PieceNotDownloading) return error.UnrequestedBlock;
                return err;
            };
            const active = self.slot_cells(slot);
            const state = &active.states[block.block_index];
            if (state.* == .writing or state.* == .finished) {
                return .{ .duplicate = true, .cancel_peers = 0 };
            }
            const others = active.requesters[block.block_index] & ~peer_bit(peer);
            self.slot_free[slot] -= @intFromBool(state.* == .none);
            state.* = .writing;
            active.requesters[block.block_index] = 0;
            return .{ .duplicate = false, .cancel_peers = others };
        }

        pub fn mark_finished(self: *Self, block: Block) Error!bool {
            const slot = try self.block_slot(block);
            const active = self.slot_cells(slot);
            if (active.states[block.block_index] != .writing) return error.InvalidBlockState;
            active.states[block.block_index] = .finished;
            self.slot_finished[slot] += 1;
            return self.slot_finished[slot] == active.block_count;
        }

        pub fn restore_finished(self: *Self, block: Block) Error!void {
            const slot = try self.block_slot(block);
            const active = self.slot_cells(slot);
            if (active.states[block.block_index] != .none) return error.InvalidBlockState;
            if (self.slot_finished[slot] + 1 == active.block_count) return error.InvalidBlockState;
            active.states[block.block_index] = .finished;
            self.slot_free[slot] -= 1;
            self.slot_finished[slot] += 1;
        }

        pub fn piece_passed(self: *Self, piece_index: u32) Error!void {
            const slot = try self.slot_of(piece_index);
            if (self.slot_finished[slot] != self.slot_blocks[slot])
                return error.PieceIncomplete;
            self.vacate(slot);
        }

        pub fn piece_failed(self: *Self, piece_index: u32) Error!void {
            const slot = try self.slot_of(piece_index);
            const active = self.slot_cells(slot);
            @memset(active.states, .none);
            @memset(active.requesters, 0);
            self.slot_free[slot] = active.block_count;
            self.slot_finished[slot] = 0;
        }

        pub fn drop(self: *Self, piece_index: u32) void {
            const slot = self.slot_of(piece_index) catch return;
            self.vacate(slot);
        }

        fn slot_of(self: *const Self, piece_index: u32) Error!usize {
            if (piece_index >= self.layout.piece_count) return error.InvalidPieceIndex;
            return self.find_slot(piece_index) orelse error.PieceNotDownloading;
        }

        fn block_slot(self: *const Self, block: Block) Error!usize {
            const slot = try self.slot_of(block.piece_index);
            if (block.block_index >= self.slot_blocks[slot])
                return error.InvalidBlockIndex;
            return slot;
        }

        fn validate(self: *const Self, options: Pick) Error!void {
            const bytes_len = (self.layout.piece_count + 7) / 8;
            if (options.peer >= peers_max) return error.InvalidPeerIndex;
            if (options.available.len < bytes_len or options.have.len < bytes_len)
                return error.BufferTooSmall;
            if (options.counts) |counts| {
                if (counts.len < self.layout.piece_count) return error.BufferTooSmall;
            }
            if (options.priorities) |priorities| {
                if (priorities.len < self.layout.piece_count) return error.BufferTooSmall;
                for (priorities[0..self.layout.piece_count]) |priority| {
                    if (priority > priority_max) return error.InvalidPriority;
                }
            }
            if (options.deadlines.len > deadlines_max) return error.TooManyDeadlines;
            for (options.deadlines) |deadline| {
                if (deadline.piece_index >= self.layout.piece_count)
                    return error.InvalidPieceIndex;
            }
        }

        fn wanted(_: *const Self, options: Pick, index: u32) bool {
            if (has_bit(options.have, index) or !has_bit(options.available, index)) return false;
            return priority_of(options, index) >= options.priority_min;
        }

        fn pick_deadlines(self: *Self, options: Pick, start: usize) usize {
            var picked = start;
            var order: DeadlineOrder = .init(options.deadlines);
            while (picked < options.output.len) {
                const position = order.next() orelse return picked;
                const deadline = options.deadlines[position];
                const index = deadline.piece_index;
                if (has_bit(options.have, index) or !has_bit(options.available, index)) continue;
                if (!self.may_touch(index, options)) continue;
                const startable = self.downloading_count() < options.started_max;
                if (!startable and self.entry(index) == null) continue;
                const slot = self.ensure(index) orelse continue;
                picked = self.take_limited(slot, options, picked, .free);
                if (deadline.deadline_ms <= options.now_ms +| options.urgent_ms) {
                    picked = self.take_limited(slot, options, picked, .duplicate);
                }
            }
            return picked;
        }

        fn pick_ordered(self: *Self, options: Pick, start: usize) usize {
            var picked = start;
            var used: SlotSet = .empty;
            var candidate: ??u32 = null;
            while (picked < options.output.len) {
                const partial = self.best_partial(options, used);
                const slots_max = @min(self.slots_active, options.started_max);
                const table_full = self.downloading_count() >= slots_max;
                if (table_full or !options.fresh) candidate = @as(?u32, null);
                if (candidate == null) candidate = self.best_new(options);
                const fresh = candidate.?;
                if (partial) |slot| {
                    const partial_index = self.slot_pieces[slot];
                    const partial_priority = priority_of(options, partial_index);
                    const fresh_priority = if (fresh) |index| priority_of(options, index) else 0;
                    if (fresh == null or partial_priority >= fresh_priority) {
                        used.set(slot);
                        picked = self.take_limited(slot, options, picked, .free);
                        continue;
                    }
                }
                const index = fresh orelse return picked;
                if (self.budget_left == 0) return picked;
                const slot = self.ensure(index) orelse return picked;
                candidate = null;
                if (!options.sequential) self.cursor = (index + 1) % self.layout.piece_count;
                picked = self.take_limited(slot, options, picked, .free);
            }
            return picked;
        }

        fn piece_budget(self: *const Self, options: Pick) u32 {
            if (options.pieces_max == std.math.maxInt(u32)) return options.pieces_max;
            var held: u32 = 0;
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| held += @intFromBool(holds(self.view(slot), options.peer));
            return options.pieces_max -| held;
        }

        fn may_touch(self: *const Self, index: u32, options: Pick) bool {
            if (self.budget_left != 0) return true;
            const active = self.entry(index) orelse return false;
            return holds(active, options.peer);
        }

        fn take_limited(
            self: *Self,
            slot: usize,
            options: Pick,
            start: usize,
            mode: Take,
        ) usize {
            const active = self.slot_cells(slot);
            const unlimited = self.budget_left == std.math.maxInt(u32);
            const held = unlimited or holds(active, options.peer);
            if (!held and self.budget_left == 0) return start;
            const picked = switch (mode) {
                .free => free: {
                    const taken = take_blocks(active, options, start, .none);
                    self.slot_free[slot] -= @intCast(taken - start);
                    break :free taken;
                },
                .duplicate => take_duplicates(active, options, start),
                .shared => |count| take_shared(active, options, start, count),
            };
            if (!held and picked != start) self.budget_left -= 1;
            if (self.slot_owners[slot] == null and picked != start)
                self.slot_owners[slot] = options.peer;
            return picked;
        }

        fn best_partial(self: *const Self, options: Pick, used: SlotSet) ?usize {
            var best: ?usize = null;
            var best_priority: u8 = 0;
            var best_free: u32 = 0;
            var slots = self.occupied_slots.differenceWith(used).iterator(.{});
            while (slots.next()) |index| {
                const free = self.slot_free[index];
                if (free == 0) continue;
                if (options.owned and (self.slot_owners[index] orelse options.peer) != options.peer)
                    continue;
                const piece_index = self.slot_pieces[index];
                if (!self.wanted(options, piece_index)) continue;
                const priority = priority_of(options, piece_index);
                const rank = if (options.sequential) piece_index else free;
                const better = best == null or priority > best_priority or
                    (priority == best_priority and rank < best_free);
                if (!better) continue;
                best = index;
                best_priority = priority;
                best_free = rank;
            }
            return best;
        }

        fn best_new(self: *const Self, options: Pick) ?u32 {
            const count = self.layout.piece_count;
            if (count == 0) return null;
            const origin = if (options.sequential) 0 else @min(self.cursor, count - 1);
            var best: ?u32 = null;
            var best_priority: u8 = 0;
            var best_rarity: u16 = 0;
            for (0..count) |offset| {
                const index: u32 = @intCast((origin + offset) % count);
                if (!self.wanted(options, index) or self.entry(index) != null) continue;
                const priority = priority_of(options, index);
                const rarity: u16 = if (options.sequential) 0 else rarity_of(options, index);
                const better = best == null or priority > best_priority or
                    (priority == best_priority and rarity < best_rarity);
                if (!better) continue;
                best = index;
                best_priority = priority;
                best_rarity = rarity;
            }
            return best;
        }

        fn in_endgame(self: *const Self, options: Pick) bool {
            var downloading_wanted: u32 = 0;
            var slots = self.occupied_slots.iterator(.{});
            while (slots.next()) |slot| {
                if (self.slot_free[slot] != 0) return false;
                const piece_index = self.slot_pieces[slot];
                if (has_bit(options.have, piece_index)) continue;
                downloading_wanted += @intFromBool(priority_of(options, piece_index) != 0);
            }
            var remaining: u32 = 0;
            for (0..self.layout.piece_count) |offset| {
                const index: u32 = @intCast(offset);
                if (has_bit(options.have, index) or priority_of(options, index) == 0) continue;
                remaining += 1;
                if (remaining > downloading_wanted) return false;
            }
            return remaining == downloading_wanted;
        }

        fn pick_busy(self: *Self, requested: Pick, start: usize) usize {
            var picked = start;
            var options = requested;
            const room = @min(options.output.len - start, options.duplicate_blocks_max);
            options.output = options.output[0 .. start + room];
            const duplicates_max = @min(@as(usize, options.duplicates_max), peers_max - 1);
            for (1..duplicates_max + 1) |requesters_len| {
                var slots = self.occupied_slots.iterator(.{});
                while (slots.next()) |slot| {
                    if (!self.wanted(options, self.slot_pieces[slot])) continue;
                    if (self.slot_finished[slot] == self.slot_blocks[slot]) continue;
                    const mode: Take = .{ .shared = @intCast(requesters_len) };
                    picked = self.take_limited(slot, options, picked, mode);
                    if (picked == options.output.len) return picked;
                }
                if (picked != start) return picked;
            }
            return picked;
        }

        fn ensure(self: *Self, index: u32) ?usize {
            if (self.find_slot(index)) |slot| return slot;
            for (0..self.active_len()) |slot| {
                if (self.occupied_slots.isSet(slot)) continue;
                self.occupy(slot, index, self.blocks_of(index));
                return slot;
            }
            return null;
        }
    };
}

fn holds(active: anytype, peer: u8) bool {
    const bit = peer_bit(peer);
    for (active.requesters) |mask| if (mask & bit != 0) return true;
    return false;
}

fn take_blocks(active: anytype, options: Pick, start: usize, state: BlockState) usize {
    var picked = start;
    const bit = peer_bit(options.peer);
    for (0..active.block_count) |index| {
        if (picked == options.output.len) return picked;
        if (active.states[index] != state) continue;
        if (active.requesters[index] & bit != 0) continue;
        active.states[index] = .requested;
        active.requesters[index] |= bit;
        options.output[picked] = .{
            .piece_index = active.piece_index,
            .block_index = @intCast(index),
        };
        picked += 1;
    }
    return picked;
}

fn take_duplicates(active: anytype, options: Pick, start: usize) usize {
    var picked = start;
    const bit = peer_bit(options.peer);
    for (0..active.block_count) |index| {
        if (picked == options.output.len) return picked;
        if (active.states[index] != .requested) continue;
        const mask = active.requesters[index];
        if (mask & bit != 0 or @popCount(mask) > options.duplicates_max) continue;
        active.requesters[index] |= bit;
        options.output[picked] = .{
            .piece_index = active.piece_index,
            .block_index = @intCast(index),
        };
        picked += 1;
    }
    return picked;
}

fn take_shared(active: anytype, options: Pick, start: usize, requesters_len: u32) usize {
    var picked = start;
    const bit = peer_bit(options.peer);
    for (0..active.block_count) |offset| {
        const index = active.block_count - 1 - offset;
        if (picked == options.output.len) return picked;
        if (active.states[index] != .requested) continue;
        const mask = active.requesters[index];
        if (mask & ~options.duplicable != 0) continue;
        if (mask & bit != 0 or @popCount(mask) != requesters_len) continue;
        active.requesters[index] |= bit;
        options.output[picked] = .{
            .piece_index = active.piece_index,
            .block_index = @intCast(index),
        };
        picked += 1;
    }
    return picked;
}

fn deadline_before(deadlines: []const Deadline, left: usize, right: usize) bool {
    const left_ms = deadlines[left].deadline_ms;
    const right_ms = deadlines[right].deadline_ms;
    return left_ms < right_ms or (left_ms == right_ms and left < right);
}

pub const DeadlineOrder = struct {
    deadlines: []const Deadline,
    sorted: bool,
    previous: ?usize = null,
    step: usize = 0,

    pub fn init(deadlines: []const Deadline) DeadlineOrder {
        return .{ .deadlines = deadlines, .sorted = deadlines_sorted(deadlines) };
    }

    pub fn next(self: *DeadlineOrder) ?usize {
        if (self.sorted) {
            if (self.step == self.deadlines.len) return null;
            self.step += 1;
            return self.step - 1;
        }
        const position = next_deadline(self.deadlines, self.previous) orelse return null;
        self.previous = position;
        return position;
    }
};

pub fn deadlines_sorted(deadlines: []const Deadline) bool {
    if (deadlines.len < 2) return true;
    for (deadlines[0 .. deadlines.len - 1], deadlines[1..]) |left, right| {
        if (left.deadline_ms > right.deadline_ms) return false;
    }
    return true;
}

pub fn sort_deadlines(deadlines: []Deadline) void {
    std.sort.insertion(Deadline, deadlines, {}, deadline_less);
}

fn deadline_less(_: void, left: Deadline, right: Deadline) bool {
    return left.deadline_ms < right.deadline_ms;
}

fn next_deadline(deadlines: []const Deadline, previous: ?usize) ?usize {
    var best: ?usize = null;
    for (0..deadlines.len) |index| {
        if (previous) |floor| if (!deadline_before(deadlines, floor, index)) continue;
        if (best == null or deadline_before(deadlines, index, best.?)) best = index;
    }
    return best;
}

fn priority_of(options: Pick, index: u32) u8 {
    const priorities = options.priorities orelse return priority_default;
    return priorities[index];
}

fn rarity_of(options: Pick, index: u32) u16 {
    const counts = options.counts orelse return 1;
    return @max(counts[index], 1);
}

fn peer_bit(peer: u8) PeerMask {
    return @as(PeerMask, 1) << peer;
}

fn has_bit(bits: []const u8, index: u32) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

fn set_bit(bits: []u8, index: u32) void {
    bits[index / 8] |= @as(u8, 0x80) >> @intCast(index % 8);
}

const TestPicker = Picker(.{ .downloading_max = 4, .blocks_max = 4 });

fn pick_plain(picker: *TestPicker, peer: u8, available: []const u8, output: []Block) ![]Block {
    const none: [2]u8 = @splat(0);
    return picker.pick(.{ .peer = peer, .available = available, .have = &none, .output = output });
}

fn test_layout(piece_count: u32) Layout {
    return .{
        .piece_count = piece_count,
        .piece_length_bytes = 4 * block_bytes_default,
        .last_piece_length_bytes = 2 * block_bytes_default,
    };
}

test "block picker: an owned pick leaves pieces another peer opened alone" {
    var picker = try TestPicker.init(test_layout(4));
    var output: [2]Block = undefined;
    const none: [2]u8 = @splat(0);
    _ = try pick_plain(&picker, 0, &.{ 0xf0, 0 }, &output);
    var options: Pick = .{
        .peer = 1,
        .available = &.{ 0xf0, 0 },
        .have = &none,
        .fresh = false,
        .endgame = false,
        .owned = true,
        .output = &output,
    };
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick(options)).len);
    try picker.begin_piece(1, 2);
    const own = try picker.pick(options);
    try std.testing.expectEqual(@as(usize, 2), own.len);
    for (own) |block| try std.testing.expectEqual(@as(u32, 2), block.piece_index);
    options.owned = false;
    options.peer = 2;
    try std.testing.expectEqual(@as(usize, 2), (try picker.pick(options)).len);
}

test "block picker: two peers share one piece by distinct blocks before a new piece" {
    var picker = try TestPicker.init(.{
        .piece_count = 1,
        .piece_length_bytes = 4 * block_bytes_default,
        .last_piece_length_bytes = 4 * block_bytes_default,
    });
    const all = [_]u8{0x80};
    var first: [2]Block = undefined;
    var second: [4]Block = undefined;
    const a = try pick_plain(&picker, 0, &all, &first);
    try std.testing.expectEqual(@as(usize, 2), a.len);
    const b = try pick_plain(&picker, 1, &all, &second);
    try std.testing.expectEqual(@as(usize, 2), b.len);
    try std.testing.expectEqual(@as(u32, 2), b[0].block_index);
    try std.testing.expectEqual(@as(u32, 3), b[1].block_index);
    try std.testing.expectEqual(BlockState.requested, picker.block_state(a[0]));
    try std.testing.expectEqual(@as(PeerMask, 1), picker.requesters(a[0]));
    try std.testing.expectEqual(@as(u32, 1), picker.downloading_count());
}

test "block picker: partial pieces precede rarer new pieces and priority beats rarity" {
    var picker = try TestPicker.init(test_layout(4));
    const all = [_]u8{0xf0};
    const none = [_]u8{0x00};
    const counts = [_]u8{ 3, 1, 2, 5 };
    var one: [1]Block = undefined;
    _ = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .counts = &counts,
        .output = &one,
    });
    try std.testing.expectEqual(@as(u32, 1), one[0].piece_index);
    var more: [4]Block = undefined;
    const next = try picker.pick(.{
        .peer = 1,
        .available = &all,
        .have = &none,
        .counts = &counts,
        .output = &more,
    });
    for (next[0..3]) |block| try std.testing.expectEqual(@as(u32, 1), block.piece_index);
    try std.testing.expectEqual(@as(u32, 2), next[3].piece_index);
    const priorities = [_]u8{ 1, 1, 1, 7 };
    const urgent = try picker.pick(.{
        .peer = 2,
        .available = &all,
        .have = &none,
        .counts = &counts,
        .priorities = &priorities,
        .output = &one,
    });
    try std.testing.expectEqual(@as(u32, 3), urgent[0].piece_index);
}

test "block picker: sequential order takes the highest priority first" {
    var picker = try TestPicker.init(test_layout(4));
    var output: [8]Block = undefined;
    const picked = try picker.pick(.{
        .peer = 0,
        .available = &.{0xf0},
        .have = &.{0x00},
        .priorities = &.{ 4, 4, 7, 4 },
        .sequential = true,
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 8), picked.len);
    try std.testing.expectEqual(@as(u32, 2), picked[0].piece_index);
    try std.testing.expectEqual(@as(u32, 0), picked[4].piece_index);
}

test "block picker: sequential order skips priority zero and verified pieces" {
    var picker = try TestPicker.init(test_layout(4));
    const all = [_]u8{0xf0};
    const have = [_]u8{0x80};
    const priorities = [_]u8{ 4, 0, 4, 4 };
    const counts = [_]u8{ 9, 9, 9, 1 };
    var output: [4]Block = undefined;
    const picked = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &have,
        .counts = &counts,
        .priorities = &priorities,
        .sequential = true,
        .output = &output,
    });
    try std.testing.expectEqual(@as(u32, 2), picked[0].piece_index);
    try std.testing.expectEqual(@as(usize, 4), picked.len);
}

test "block picker: deadlines go first and urgent deadlines duplicate busy blocks" {
    var picker = try TestPicker.init(test_layout(4));
    const all = [_]u8{0xf0};
    const none = [_]u8{0x00};
    var output: [4]Block = undefined;
    const deadlines = [_]Deadline{
        .{ .piece_index = 2, .deadline_ms = 900 },
        .{ .piece_index = 3, .deadline_ms = 100 },
    };
    const first = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .deadlines = &deadlines,
        .output = &output,
    });
    try std.testing.expectEqual(@as(u32, 3), first[0].piece_index);
    try std.testing.expectEqual(@as(u32, 3), first[1].piece_index);
    try std.testing.expectEqual(@as(u32, 2), first[2].piece_index);
    var duplicate: [2]Block = undefined;
    const urgent = try picker.pick(.{
        .peer = 1,
        .available = &all,
        .have = &none,
        .deadlines = deadlines[1..],
        .now_ms = 50,
        .urgent_ms = 100,
        .output = &duplicate,
    });
    try std.testing.expectEqual(@as(u32, 3), urgent[0].piece_index);
    try std.testing.expectEqual(@as(PeerMask, 3), picker.requesters(urgent[0]));
}

test "block picker: endgame duplicates only when all pieces are requested and cancels losers" {
    var picker = try TestPicker.init(test_layout(2));
    const all = [_]u8{0xc0};
    const none = [_]u8{0x00};
    var output: [8]Block = undefined;
    const first = try pick_plain(&picker, 0, &all, &output);
    try std.testing.expectEqual(@as(usize, 6), first.len);
    var second: [8]Block = undefined;
    const busy = try pick_plain(&picker, 1, &all, &second);
    try std.testing.expectEqual(@as(usize, 6), busy.len);
    var disabled: [1]Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick(.{
        .peer = 2,
        .available = &all,
        .have = &none,
        .endgame = false,
        .output = &disabled,
    })).len);
    const received = try picker.mark_writing(1, busy[0]);
    try std.testing.expect(!received.duplicate);
    try std.testing.expectEqual(@as(PeerMask, 1), received.cancel_peers);
    try std.testing.expect((try picker.mark_writing(0, busy[0])).duplicate);
    try std.testing.expect(!try picker.mark_finished(busy[0]));
    try std.testing.expectError(error.InvalidBlockState, picker.mark_finished(busy[0]));
}

test "block picker: aborts free blocks failure resets and passed pieces leave the table" {
    var picker = try TestPicker.init(test_layout(1));
    const all = [_]u8{0x80};
    var output: [4]Block = undefined;
    const picked = try pick_plain(&picker, 3, &all, &output);
    try picker.abort(3, picked[0]);
    try std.testing.expectEqual(BlockState.none, picker.block_state(picked[0]));
    try picker.abort_peer(3);
    for (picked) |block| try std.testing.expectEqual(BlockState.none, picker.block_state(block));
    const again = try pick_plain(&picker, 4, &all, &output);
    for (again) |block| {
        _ = try picker.mark_writing(4, block);
        _ = try picker.mark_finished(block);
    }
    try picker.piece_failed(0);
    try std.testing.expectEqual(BlockState.none, picker.block_state(again[0]));
    try std.testing.expectError(error.PieceIncomplete, picker.piece_passed(0));
    const retry = try pick_plain(&picker, 4, &all, &output);
    for (retry) |block| {
        _ = try picker.mark_writing(4, block);
        _ = try picker.mark_finished(block);
    }
    try picker.piece_passed(0);
    try std.testing.expectEqual(@as(u32, 0), picker.downloading_count());
    try std.testing.expectError(error.UnrequestedBlock, picker.mark_writing(4, again[0]));
}

test "block picker: a fully received piece stays busy until it passes or fails" {
    var picker = try TestPicker.init(test_layout(1));
    const all = [_]u8{0x80};
    var output: [4]Block = undefined;
    try std.testing.expect(picker.idle(0));
    const picked = try pick_plain(&picker, 1, &all, &output);
    try std.testing.expect(!picker.idle(0));
    try picker.abort_peer(1);
    try std.testing.expect(picker.idle(0));
    const again = try pick_plain(&picker, 2, &all, &output);
    try std.testing.expectEqual(picked.len, again.len);
    for (again) |block| {
        _ = try picker.mark_writing(2, block);
        _ = try picker.mark_finished(block);
    }
    try std.testing.expect(!picker.idle(0));
    try picker.piece_failed(0);
    try std.testing.expect(picker.idle(0));
}

test "block picker: aborting a peer keeps blocks other peers still request" {
    var picker = try TestPicker.init(test_layout(2));
    const all = [_]u8{0xc0};
    const none = [_]u8{0};
    var output: [8]Block = undefined;
    const first = try pick_plain(&picker, 1, &all, &output);
    try std.testing.expectEqual(@as(usize, 6), first.len);
    const shared_block = first[3];
    var duplicate: [1]Block = undefined;
    _ = try picker.pick(.{
        .peer = 2,
        .available = &all,
        .have = &none,
        .endgame = true,
        .output = &duplicate,
    });
    try std.testing.expectEqual(shared_block, duplicate[0]);
    _ = try picker.mark_writing(1, first[1]);
    try picker.abort_peer(1);
    try std.testing.expectEqual(BlockState.requested, picker.block_state(shared_block));
    try std.testing.expectEqual(peer_bit(2), picker.requesters(shared_block));
    try std.testing.expectEqual(BlockState.writing, picker.block_state(first[1]));
    for ([_]usize{ 0, 2, 4, 5 }) |index| {
        try std.testing.expectEqual(BlockState.none, picker.block_state(first[index]));
    }
    try std.testing.expectError(error.InvalidPeerIndex, picker.abort_peer(peers_max));
}

test "block picker: hostile layouts indices priorities and buffers fail before mutation" {
    try std.testing.expectError(error.PieceTooLarge, TestPicker.init(.{
        .piece_count = 1,
        .piece_length_bytes = 5 * block_bytes_default,
        .last_piece_length_bytes = 1,
    }));
    try std.testing.expectError(error.TooManyPieces, TestPicker.init(.{
        .piece_count = pieces_max + 1,
        .piece_length_bytes = 1,
        .last_piece_length_bytes = 1,
    }));
    try std.testing.expectError(error.InvalidLayout, TestPicker.init(.{
        .piece_count = 1,
        .piece_length_bytes = 1,
        .last_piece_length_bytes = 2,
    }));
    var picker = try TestPicker.init(test_layout(9));
    var output: [4]Block = undefined;
    const two = [_]u8{ 0xff, 0x80 };
    try std.testing.expectError(error.BufferTooSmall, picker.pick(.{
        .peer = 0,
        .available = two[0..1],
        .have = &two,
        .output = &output,
    }));
    const bad_priorities = [_]u8{ 1, 1, 1, 1, 1, 1, 1, 1, 8 };
    try std.testing.expectError(error.InvalidPriority, picker.pick(.{
        .peer = 0,
        .available = &two,
        .have = &.{ 0, 0 },
        .priorities = &bad_priorities,
        .output = &output,
    }));
    try std.testing.expectError(error.InvalidPieceIndex, picker.pick(.{
        .peer = 0,
        .available = &two,
        .have = &.{ 0, 0 },
        .deadlines = &.{.{ .piece_index = 9, .deadline_ms = 0 }},
        .output = &output,
    }));
    try std.testing.expectError(error.InvalidPeerIndex, picker.abort(peers_max, .{
        .piece_index = 0,
        .block_index = 0,
    }));
    try std.testing.expectError(error.PieceNotDownloading, picker.piece_failed(0));
    try std.testing.expectEqual(@as(u32, 0), picker.downloading_count());
}

const SimulatedPeer = struct {
    available: [2]u8,
    pending: [8]?Block = @splat(null),
    speed: u32,
};

test "block picker: seeded multi peer simulation completes without unneeded duplicates" {
    const SimulationPicker = Picker(.{ .downloading_max = 6, .blocks_max = 4 });
    var picker = try SimulationPicker.init(test_layout(12));
    var have: [2]u8 = @splat(0);
    var counts: [12]u8 = @splat(0);
    var peers = [_]SimulatedPeer{
        .{ .available = .{ 0xff, 0xf0 }, .speed = 1 },
        .{ .available = .{ 0xf0, 0xf0 }, .speed = 3 },
        .{ .available = .{ 0x0f, 0x00 }, .speed = 2 },
        .{ .available = .{ 0xff, 0xf0 }, .speed = 4 },
    };
    for (peers) |peer| for (0..12) |index| {
        counts[index] += @intFromBool(has_bit(&peer.available, @intCast(index)));
    };
    var random_state: u64 = 0x5eed;
    var passed: u32 = 0;
    var cancels: u32 = 0;
    for (0..4000) |_| {
        if (passed == 12) break;
        random_state = random_state *% 6364136223846793005 +% 1442695040888963407;
        const peer_index: u8 = @intCast((random_state >> 33) % peers.len);
        const peer = &peers[peer_index];
        try simulate_pick(&picker, peer_index, peer, &have, &counts);
        for (0..peer.speed) |_| {
            const outcome = try simulate_deliver(&picker, peer_index, peer, &have, &peers);
            passed += outcome.passed;
            cancels += outcome.cancels;
        }
    }
    try std.testing.expectEqual(@as(u32, 12), passed);
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0xf0 }, &have);
    try std.testing.expectEqual(@as(u32, 0), picker.downloading_count());
    try std.testing.expect(cancels > 0);
}

fn simulate_pick(
    picker: anytype,
    peer_index: u8,
    peer: *SimulatedPeer,
    have: *[2]u8,
    counts: *const [12]u8,
) !void {
    var free: usize = 0;
    for (peer.pending) |slot| free += @intFromBool(slot == null);
    var output: [8]Block = undefined;
    const picked = try picker.pick(.{
        .peer = peer_index,
        .available = &peer.available,
        .have = have,
        .counts = counts,
        .output = output[0..free],
    });
    for (picked) |block| {
        for (&peer.pending) |*slot| {
            if (slot.* != null) continue;
            slot.* = block;
            break;
        }
        const shared = @popCount(picker.requesters(block)) > 1;
        if (shared) {
            for (0..picker.slots_active) |slot| {
                const active = picker.view(slot);
                if (!picker.occupied_slots.isSet(slot)) continue;
                try std.testing.expectEqual(@as(u32, 0), active.count(.none));
            }
        }
    }
}

const Delivery = struct { passed: u32, cancels: u32 };

fn simulate_deliver(
    picker: anytype,
    peer_index: u8,
    peer: *SimulatedPeer,
    have: *[2]u8,
    peers: []SimulatedPeer,
) !Delivery {
    var result: Delivery = .{ .passed = 0, .cancels = 0 };
    for (&peer.pending) |*slot| {
        const block = slot.* orelse continue;
        slot.* = null;
        const received = picker.mark_writing(peer_index, block) catch |err| {
            if (err == error.UnrequestedBlock) return result;
            return err;
        };
        if (received.duplicate) return result;
        for (peers, 0..) |*other, other_index| {
            if (received.cancel_peers & peer_bit(@intCast(other_index)) == 0) continue;
            for (&other.pending) |*pending| {
                const value = pending.* orelse continue;
                if (std.meta.eql(value, block)) pending.* = null;
            }
            result.cancels += 1;
        }
        if (try picker.mark_finished(block)) {
            try picker.piece_passed(block.piece_index);
            set_bit(have, block.piece_index);
            result.passed += 1;
        }
        return result;
    }
    return result;
}

test "block picker: slot addressed starts restrict picks and failed writes reopen blocks" {
    var picker = try TestPicker.init(test_layout(3));
    const all: [1]u8 = .{0xe0};
    const none: [1]u8 = .{0};
    var output: [8]Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .fresh = false,
        .output = &output,
    })).len);
    try picker.begin_piece(2, 1);
    try std.testing.expectError(error.SlotBusy, picker.begin_piece(2, 0));
    try std.testing.expectError(error.PieceAlreadyDownloading, picker.begin_piece(0, 1));
    try std.testing.expectError(error.InvalidSlotIndex, picker.begin_piece(4, 0));
    try std.testing.expectEqual(@as(?usize, 2), picker.slot_index(1));
    try std.testing.expectEqual(@as(?u32, 1), picker.slot_piece(2));
    const picked = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .fresh = false,
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 4), picked.len);
    for (picked) |block| try std.testing.expectEqual(@as(u32, 1), block.piece_index);
    _ = try picker.mark_writing(0, picked[0]);
    try picker.write_failed(picked[0]);
    try std.testing.expectEqual(BlockState.none, picker.block_state(picked[0]));
    try std.testing.expectError(error.InvalidBlockState, picker.write_failed(picked[0]));
    picker.reset();
    try std.testing.expectEqual(@as(u32, 0), picker.downloading_count());
}

test "block picker: strict endgame caps duplicates and urgent deadlines respect the cap" {
    var picker = try TestPicker.init(test_layout(1));
    const all = [_]u8{0x80};
    const none = [_]u8{0x00};
    var first: [2]Block = undefined;
    try std.testing.expectEqual(@as(usize, 2), (try pick_plain(&picker, 0, &all, &first)).len);
    var second: [2]Block = undefined;
    try std.testing.expectEqual(@as(usize, 2), (try pick_plain(&picker, 1, &all, &second)).len);
    try std.testing.expectEqual(@as(PeerMask, 3), picker.requesters(second[0]));
    var third: [2]Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try pick_plain(&picker, 2, &all, &third)).len);
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick(.{
        .peer = 2,
        .available = &all,
        .have = &none,
        .deadlines = &.{.{ .piece_index = 0, .deadline_ms = 0 }},
        .output = &third,
    })).len);
    try std.testing.expectEqual(@as(usize, 2), (try picker.pick(.{
        .peer = 2,
        .available = &all,
        .have = &none,
        .duplicates_max = 2,
        .output = &third,
    })).len);
    try std.testing.expectEqual(@as(PeerMask, 7), picker.requesters(third[0]));
}

test "block picker: endgame takes the last blocks of the peers named duplicable" {
    var picker = try TestPicker.init(test_layout(2));
    const none = [_]u8{0x00};
    var output: [8]Block = undefined;
    const punctual = try pick_plain(&picker, 0, &.{0x80}, &output);
    try std.testing.expectEqual(@as(usize, 4), punctual.len);
    var late_output: [8]Block = undefined;
    var early: [8]Block = undefined;
    const unstarted: Pick = .{
        .peer = 2,
        .available = &.{0xc0},
        .have = &none,
        .output = &early,
    };
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick_duplicates(unstarted)).len);
    const late = try pick_plain(&picker, 1, &.{0x40}, &late_output);
    try std.testing.expectEqual(@as(usize, 2), late.len);
    var again: [8]Block = undefined;
    var options: Pick = .{
        .peer = 2,
        .available = &.{0xc0},
        .have = &none,
        .duplicable = 0,
        .output = &again,
    };
    try std.testing.expectEqual(@as(usize, 0), (try picker.pick_duplicates(options)).len);
    options.duplicable = peer_bit(1);
    options.duplicate_blocks_max = 1;
    const taken = try picker.pick_duplicates(options);
    try std.testing.expectEqual(@as(usize, 1), taken.len);
    try std.testing.expectEqual(late[1], taken[0]);
    options.duplicate_blocks_max = 8;
    const rest = try picker.pick_duplicates(options);
    try std.testing.expectEqual(@as(usize, 1), rest.len);
    try std.testing.expectEqual(late[0], rest[0]);
}

test "block picker: slot limits block fresh pieces and per piece block counts override layout" {
    var picker = try TestPicker.init(test_layout(3));
    const counts = [_]u16{ 1, 3, 2 };
    picker.block_counts = &counts;
    try picker.limit_slots(1);
    try std.testing.expectError(error.InvalidSlotIndex, picker.limit_slots(0));
    const all = [_]u8{0xe0};
    var output: [8]Block = undefined;
    const picked = try pick_plain(&picker, 0, &all, &output);
    try std.testing.expectEqual(@as(usize, 1), picked.len);
    try std.testing.expectEqual(@as(u32, 1), picker.downloading_count());
    try std.testing.expectEqual(@as(u32, 3), picker.blocks_of(1));
    var more: [8]Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try pick_plain(&picker, 1, &all, &more)).len);
    try picker.limit_slots(4);
    try std.testing.expectEqual(@as(usize, 5), (try pick_plain(&picker, 1, &all, &more)).len);
    try std.testing.expectError(error.SlotBusy, picker.limit_slots(1));
}

test "block picker: a per peer piece budget keeps requests inside held pieces" {
    var picker = try TestPicker.init(test_layout(3));
    const all = [_]u8{0xe0};
    const none = [_]u8{0x00};
    var output: [8]Block = undefined;
    const first = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .pieces_max = 1,
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 4), first.len);
    for (first) |block| try std.testing.expectEqual(@as(u32, 0), block.piece_index);
    _ = try picker.mark_writing(0, first[0]);
    try picker.abort(0, first[1]);
    const again = try picker.pick(.{
        .peer = 0,
        .available = &all,
        .have = &none,
        .pieces_max = 1,
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 1), again.len);
    try std.testing.expectEqual(first[1], again[0]);
    const other = try picker.pick(.{
        .peer = 1,
        .available = &all,
        .have = &none,
        .pieces_max = 1,
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 4), other.len);
    for (other) |block| try std.testing.expectEqual(@as(u32, 1), block.piece_index);
}

fn modified_pages(bytes: []align(std.heap.page_size_min) const u8) !usize {
    const page_bytes = std.heap.pageSize();
    var vector: [4096]u8 = undefined;
    const pages = bytes.len / page_bytes;
    if (pages > vector.len) return error.TestBufferTooSmall;
    try std.posix.mincore(@constCast(bytes.ptr), pages * page_bytes, &vector);
    var modified: usize = 0;
    for (vector[0..pages]) |flags| modified += @intFromBool(flags & 0x4 != 0);
    return modified;
}

test "block picker: reset and begun pieces dirty only used blocks" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    const LargePicker = Picker(.{ .downloading_max = 255, .blocks_max = 4096 });
    const lazy_memory = @import("../io/lazy_memory.zig");
    const allocator = std.heap.page_allocator;
    const alignment = comptime std.mem.Alignment.fromByteUnits(std.heap.page_size_min);
    const memory = try lazy_memory.alloc_aligned(allocator, LargePicker, alignment, 1);
    defer lazy_memory.free(allocator, memory);
    const picker = &memory[0];
    const bytes: []align(std.heap.page_size_min) const u8 = @alignCast(std.mem.asBytes(picker));
    try picker.init_in_place(.{
        .piece_count = 400,
        .piece_length_bytes = 1 << 20,
        .last_piece_length_bytes = 1 << 20,
    });
    for (0..8) |slot| try picker.begin_piece(slot, @intCast(slot));
    const pages_total = bytes.len / std.heap.pageSize();
    const pages_bound = 8 * 2 + 4;
    try std.testing.expect(pages_total > 4 * pages_bound);
    try std.testing.expect(try modified_pages(bytes) <= pages_bound);
    picker.reset();
    try std.testing.expect(try modified_pages(bytes) <= pages_bound);
}
