const std = @import("std");

pub const workers_max = 2;
pub const pieces_max = 65536;
pub const Observed = struct { counts: []const u8, generation: u64, uniform: bool };
pub const StreamSelection = struct {
    wanted: []const u8,
    priorities: []const u8,
    required: []const u8,
    urgent: []const u8,
};

pub const Capacity = struct { slots_max: usize, availability_max: u8 };

pub fn SchedulerFor(comptime capacity: Capacity) type {
    return struct {
        const Self = @This();
        pub const slots_max = capacity.slots_max;
        pub const availability_max = capacity.availability_max;

        fn count_of(rarity: []const u8, index: u32) !u8 {
            return observed_count(availability_max, rarity, index);
        }

        piece_count: u32,
        verified: []u8,
        completed_count: u32,
        target_count: u32,
        wanted: ?[]const u8 = null,
        priorities: ?[]const u8 = null,
        priority_top: u8 = 0,
        priority_top_pieces: u32 = 0,
        required: ?[]const u8 = null,
        urgent: ?[]const u8 = null,
        leases: [slots_max]?u32 = @splat(null),
        normal_cursor: [slots_max]u32 = @splat(0),
        observed_generation: [slots_max]u64 = @splat(0),
        observed_floor: [slots_max]u8 = @splat(1),
        slots_len: usize = slots_max,

        pub fn init(piece_count: u32, verified: []u8) !Self {
            if (piece_count > pieces_max) return error.TooManyPieces;
            const length = try validate_bitmap(piece_count, verified);
            var count: u32 = 0;
            for (verified[0..length]) |byte| count += @popCount(byte);
            return .{
                .piece_count = piece_count,
                .verified = verified[0..length],
                .completed_count = count,
                .target_count = piece_count,
            };
        }

        pub fn limit_slots(self: *Self, slots_len: usize) !void {
            if (slots_len == 0 or slots_len > slots_max) return error.InvalidWorkerIndex;
            for (self.leases[slots_len..]) |lease| if (lease != null) return error.WorkerBusy;
            self.slots_len = slots_len;
        }

        pub fn select(self: *Self, wanted: []const u8) !void {
            for (self.leases[0..self.slots_len]) |lease| if (lease != null) return error.WorkerBusy;
            return self.retarget(wanted);
        }

        pub fn retarget(self: *Self, wanted: []const u8) !void {
            const length = try validate_bitmap(self.piece_count, wanted);
            var target_count: u32 = 0;
            var completed_count: u32 = 0;
            for (wanted[0..length], self.verified) |selected, verified| {
                target_count += @popCount(selected);
                completed_count += @popCount(selected & verified);
            }
            self.wanted = wanted[0..length];
            self.priorities = null;
            self.priority_top = 0;
            self.priority_top_pieces = 0;
            self.required = null;
            self.urgent = null;
            self.target_count = target_count;
            self.completed_count = completed_count;
            self.observed_generation = @splat(0);
            self.observed_floor = @splat(1);
            self.normal_cursor = @splat(0);
        }

        pub fn select_priorities(
            self: *Self,
            wanted: []const u8,
            priorities: []const u8,
        ) !void {
            for (self.leases[0..self.slots_len]) |lease| if (lease != null) return error.WorkerBusy;
            return self.retarget_priorities(wanted, priorities);
        }

        pub fn retarget_priorities(
            self: *Self,
            wanted: []const u8,
            priorities: []const u8,
        ) !void {
            _ = try validate_bitmap(self.piece_count, wanted);
            if (priorities.len < self.piece_count) return error.BufferTooSmall;
            const table = priorities[0..self.piece_count];
            if (overlap(table, self.verified) or overlap(table, wanted)) return error.BufferOverlap;
            for (priorities[0..self.piece_count], 0..) |priority, index| {
                if (priority > 7 or (priority != 0) != has_piece(wanted, @intCast(index)))
                    return error.InvalidFilePriority;
            }
            try self.retarget(wanted);
            self.prefer(table);
        }

        pub fn select_streams(self: *Self, options: StreamSelection) !void {
            for (self.leases[0..self.slots_len]) |lease| if (lease != null) return error.WorkerBusy;
            return self.retarget_streams(options);
        }

        pub fn retarget_streams(self: *Self, options: StreamSelection) !void {
            const length = try validate_bitmap(self.piece_count, options.wanted);
            _ = try validate_bitmap(self.piece_count, options.required);
            _ = try validate_bitmap(self.piece_count, options.urgent);
            if (options.priorities.len < self.piece_count) return error.BufferTooSmall;
            const masks = [_][]const u8{
                options.wanted[0..length],
                options.required[0..length],
                options.urgent[0..length],
                options.priorities[0..self.piece_count],
            };
            for (masks, 0..) |mask, index| {
                if (overlap(mask, self.verified)) return error.BufferOverlap;
                for (masks[index + 1 ..]) |other|
                    if (overlap(mask, other)) return error.BufferOverlap;
            }
            for (options.priorities[0..self.piece_count], 0..) |priority, index| {
                const piece_index: u32 = @intCast(index);
                const required = has_piece(options.required, piece_index);
                const urgent = has_piece(options.urgent, piece_index);
                const selected = priority != 0 or required or urgent;
                if (priority > 7 or (required and !urgent) or
                    selected != has_piece(options.wanted, piece_index))
                    return error.InvalidFilePriority;
            }
            try self.retarget(options.wanted);
            self.prefer(masks[3]);
            self.required = masks[1];
            self.urgent = masks[2];
        }

        fn prefer(self: *Self, priorities: []const u8) void {
            self.priorities = priorities;
            self.rank_remaining(priorities);
        }

        fn rank_remaining(self: *Self, priorities: []const u8) void {
            self.priority_top = 0;
            self.priority_top_pieces = 0;
            for (priorities, 0..) |priority, index| {
                if (priority == 0 or priority < self.priority_top) continue;
                if (has_piece(self.verified, @intCast(index))) continue;
                if (priority != self.priority_top) self.priority_top_pieces = 0;
                self.priority_top = priority;
                self.priority_top_pieces += 1;
            }
        }

        fn leave_priority(self: *Self, index: u32) void {
            const priorities = self.priorities orelse return;
            if (self.priority_top == 0 or priorities[index] != self.priority_top) return;
            self.priority_top_pieces -= 1;
            if (self.priority_top_pieces == 0) self.rank_remaining(priorities);
        }

        pub fn best_priority(self: *const Self, available: []const u8) u8 {
            const priorities = self.priorities orelse return 0;
            const index = self.first_preferred(available) orelse return 0;
            return priorities[index];
        }

        pub fn claim(
            self: *Self,
            worker: u8,
            available: []const u8,
            window: u64,
        ) !?u32 {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            _ = try validate_bitmap(self.piece_count, available);
            const first: u32 = @intCast(window >> 32);
            const end: u32 = @truncate(window);
            if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
            if (self.leases[worker] != null) return error.WorkerBusy;
            if (self.complete()) return null;
            if (try self.stream_claim(worker, available, null)) |index| return index;
            if (self.find(available, first, end)) |index| {
                self.leases[worker] = index;
                return index;
            }
            const cursor = @min(self.normal_cursor[worker], self.piece_count);
            const selected = (if (self.priorities != null)
                try self.priority_choice(available, null, cursor)
            else
                self.find(available, cursor, self.piece_count) orelse
                    self.find(available, 0, cursor)) orelse return null;
            self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
            self.leases[worker] = selected;
            return selected;
        }

        pub fn claim_rarest(
            self: *Self,
            worker: u8,
            available: []const u8,
            window: u64,
            rarity: []const u8,
        ) !?u32 {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            _ = try validate_bitmap(self.piece_count, available);
            try validate_rarity(availability_max, self.piece_count, available, rarity);
            const first: u32 = @intCast(window >> 32);
            const end: u32 = @truncate(window);
            if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
            if (self.leases[worker] != null) return error.WorkerBusy;
            if (self.complete()) return null;
            if (try self.stream_claim(worker, available, rarity)) |index| return index;
            if (self.find(available, first, end)) |index| {
                self.leases[worker] = index;
                return index;
            }
            const cursor = @min(self.normal_cursor[worker], self.piece_count);
            const selected = (if (self.priorities != null)
                try self.priority_choice(available, rarity, cursor)
            else rarest: {
                const after_cursor = self.rarest_range(available, rarity, .{
                    .first = cursor,
                    .end = self.piece_count,
                }, null);
                break :rarest self.rarest_range(available, rarity, .{
                    .first = 0,
                    .end = cursor,
                }, after_cursor);
            }) orelse return null;
            self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
            self.leases[worker] = selected;
            return selected;
        }

        pub fn claim_observed(
            self: *Self,
            worker: u8,
            available: []const u8,
            window: u64,
            observed: Observed,
        ) !?u32 {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            _ = try validate_bitmap(self.piece_count, available);
            if (observed.counts.len < self.piece_count) return error.BufferTooSmall;
            const first: u32 = @intCast(window >> 32);
            const end: u32 = @truncate(window);
            if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
            if (self.leases[worker] != null) return error.WorkerBusy;
            if (self.complete()) return null;
            if (try self.stream_claim(worker, available, observed.counts)) |index| return index;
            var floor: u8 = if (self.observed_generation[worker] == observed.generation)
                self.observed_floor[worker]
            else
                1;
            if (self.find(available, first, end)) |index| {
                floor = @min(floor, try count_of(observed.counts, index));
                self.observed_generation[worker] = observed.generation;
                self.observed_floor[worker] = floor;
                self.leases[worker] = index;
                return index;
            }
            const cursor = @min(self.normal_cursor[worker], self.piece_count);
            const selected = (if (self.priorities != null)
                try self.priority_choice(available, observed.counts, cursor)
            else if (observed.uniform or floor == availability_max)
                self.find(available, cursor, self.piece_count) orelse
                    self.find(available, 0, cursor)
            else select: {
                const after = try self.observed_range(available, observed.counts, .{
                    .first = cursor,
                    .end = self.piece_count,
                }, null);
                break :select try self.observed_range(available, observed.counts, .{
                    .first = 0,
                    .end = cursor,
                }, after);
            }) orelse return null;
            floor = try count_of(observed.counts, selected);
            self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
            self.observed_generation[worker] = observed.generation;
            self.observed_floor[worker] = floor;
            self.leases[worker] = selected;
            return selected;
        }

        pub fn claim_ordered(
            self: *Self,
            worker: u8,
            available: []const u8,
            window: u64,
        ) !?u32 {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            _ = try validate_bitmap(self.piece_count, available);
            const first: u32 = @intCast(window >> 32);
            const end: u32 = @truncate(window);
            if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
            if (self.leases[worker] != null) return error.WorkerBusy;
            if (self.complete()) return null;
            if (try self.stream_claim(worker, available, null)) |index| return index;
            const selected = self.find(available, first, end) orelse
                self.first_preferred(available) orelse return null;
            self.leases[worker] = selected;
            return selected;
        }

        pub fn claim_endgame(
            self: *Self,
            worker: u8,
            available: []const u8,
            window: u64,
        ) !?u32 {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            _ = try validate_bitmap(self.piece_count, available);
            const first: u32 = @intCast(window >> 32);
            const end: u32 = @truncate(window);
            if (first > end or end > self.piece_count) return error.InvalidPriorityWindow;
            if (self.leases[worker] != null) return error.WorkerBusy;
            if (self.complete()) return null;
            if (self.target_count - self.completed_count > self.slots_len) return null;
            if (self.find(available, 0, self.piece_count) != null) return null;
            const selected = self.stream_duplicate(available) orelse
                self.duplicate(available, first, end, null) orelse
                self.duplicate(available, 0, self.piece_count, null) orelse return null;
            self.leases[worker] = selected;
            return selected;
        }

        fn stream_duplicate(self: *const Self, available: []const u8) ?u32 {
            const required = self.required orelse return null;
            const urgent = self.urgent orelse return null;
            return self.duplicate(available, 0, self.piece_count, required) orelse
                self.duplicate(available, 0, self.piece_count, urgent);
        }

        fn duplicate(
            self: *const Self,
            available: []const u8,
            first: u32,
            end: u32,
            mask: ?[]const u8,
        ) ?u32 {
            var selected: ?u32 = null;
            for (self.leases[0..self.slots_len]) |lease| {
                const index = lease orelse continue;
                if (index < first or index >= end) continue;
                if (mask) |bits| if (!has_piece(bits, index)) continue;
                if (!has_piece(available, index) or has_piece(self.verified, index)) continue;
                if (self.wanted) |wanted| if (!has_piece(wanted, index)) continue;
                if (self.priorities) |priorities| {
                    if (selected == null or priorities[index] > priorities[selected.?])
                        selected = index;
                } else return index;
            }
            return selected;
        }

        pub fn commit(self: *Self, worker: u8, index: u32) !bool {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            if (index >= self.piece_count) return error.InvalidPieceIndex;
            if (self.leases[worker] != index) return error.InvalidPieceLease;
            if (has_piece(self.verified, index)) return error.PieceAlreadyVerified;
            if (self.wanted) |wanted| {
                if (!has_piece(wanted, index)) return error.InvalidPieceLease;
            }
            if (self.completed_count >= self.target_count) return error.InvalidPieceLease;
            mark(self.verified, index);
            self.leave_priority(index);
            self.completed_count += 1;
            self.leases[worker] = null;
            return self.complete();
        }

        pub fn commit_retargeted(self: *Self, worker: u8, index: u32) !bool {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            if (index >= self.piece_count) return error.InvalidPieceIndex;
            const wanted = self.wanted orelse return self.commit(worker, index);
            if (has_piece(wanted, index)) return self.commit(worker, index);
            if (self.leases[worker] != index) return error.InvalidPieceLease;
            if (has_piece(self.verified, index)) return error.PieceAlreadyVerified;
            mark(self.verified, index);
            self.leases[worker] = null;
            return self.complete();
        }

        pub fn release(self: *Self, worker: u8) !void {
            if (worker >= self.slots_len) return error.InvalidWorkerIndex;
            if (self.leases[worker] != null) self.observed_floor = @splat(1);
            self.leases[worker] = null;
        }

        pub fn complete(self: *const Self) bool {
            return self.completed_count == self.target_count;
        }

        fn stream_claim(
            self: *Self,
            worker: u8,
            available: []const u8,
            rarity: ?[]const u8,
        ) !?u32 {
            const required = self.required orelse return null;
            const urgent = self.urgent orelse return error.InvalidBuffers;
            const cursor = @min(self.normal_cursor[worker], self.piece_count);
            const selected = try self.mask_choice(available, required, rarity, cursor) orelse
                try self.mask_choice(available, urgent, rarity, cursor) orelse return null;
            self.normal_cursor[worker] = if (selected + 1 == self.piece_count) 0 else selected + 1;
            self.leases[worker] = selected;
            return selected;
        }

        fn mask_choice(
            self: *const Self,
            available: []const u8,
            mask: []const u8,
            rarity: ?[]const u8,
            cursor: u32,
        ) !?u32 {
            const after = try self.mask_range(available, mask, rarity, .{
                .first = cursor,
                .end = self.piece_count,
            }, null);
            return self.mask_range(available, mask, rarity, .{ .first = 0, .end = cursor }, after);
        }

        fn mask_range(
            self: *const Self,
            available: []const u8,
            mask: []const u8,
            rarity: ?[]const u8,
            range: Range,
            previous: ?u32,
        ) !?u32 {
            if (rarity == null and previous != null) return previous;
            var selected = previous;
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            var byte_index = range.first / 8;
            const bytes_end = (range.end + 7) / 8;
            while (byte_index < bytes_end) : (byte_index += 1) {
                if (mask[byte_index] == 0) continue;
                var eligible = self.eligible_byte(available, byte_index, range, leased) &
                    mask[byte_index];
                while (eligible != 0) {
                    const index = byte_index * 8 + @as(u32, @clz(eligible));
                    if (rarity) |counts| {
                        const count = try count_of(counts, index);
                        if (selected == null or count < try count_of(counts, selected.?))
                            selected = index;
                    } else return index;
                    eligible &= ~piece_mask(index);
                }
            }
            return selected;
        }

        fn find(self: *const Self, available: []const u8, first: u32, end: u32) ?u32 {
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            var byte_index = first / 8;
            const bytes_end = (end + 7) / 8;
            while (byte_index < bytes_end) : (byte_index += 1) {
                const eligible = self.eligible_byte(available, byte_index, .{
                    .first = first,
                    .end = end,
                }, leased);
                if (eligible != 0) return byte_index * 8 + @as(u32, @clz(eligible));
            }
            return null;
        }

        const Range = struct { first: u32, end: u32 };

        fn priority_choice(
            self: *const Self,
            available: []const u8,
            rarity: ?[]const u8,
            cursor: u32,
        ) !?u32 {
            const after = try self.priority_range(available, rarity, .{
                .first = cursor,
                .end = self.piece_count,
            }, null);
            return self.priority_range(available, rarity, .{ .first = 0, .end = cursor }, after);
        }

        fn priority_range(
            self: *const Self,
            available: []const u8,
            rarity: ?[]const u8,
            range: Range,
            previous: ?u32,
        ) !?u32 {
            const priorities = self.priorities.?;
            var selected = previous;
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            var byte_index = range.first / 8;
            const bytes_end = (range.end + 7) / 8;
            while (byte_index < bytes_end) : (byte_index += 1) {
                var eligible = self.eligible_byte(available, byte_index, range, leased);
                while (eligible != 0) {
                    const index = byte_index * 8 + @as(u32, @clz(eligible));
                    const count = if (rarity) |counts| try count_of(counts, index) else 0;
                    if (selected) |before| {
                        const old_count = if (rarity) |counts|
                            try count_of(counts, before)
                        else
                            0;
                        if (priorities[index] > priorities[before] or
                            (priorities[index] == priorities[before] and count < old_count))
                            selected = index;
                    } else selected = index;
                    eligible &= ~piece_mask(index);
                }
            }
            return selected;
        }

        fn first_preferred(self: *const Self, available: []const u8) ?u32 {
            const every: Range = .{ .first = 0, .end = self.piece_count };
            const priorities = self.priorities orelse
                return self.find(available, every.first, every.end);
            var selected: ?u32 = null;
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            for (0..(self.piece_count + 7) / 8) |byte_index| {
                const base: u32 = @intCast(byte_index);
                var eligible = self.eligible_byte(available, base, every, leased);
                while (eligible != 0) {
                    const index = base * 8 + @as(u32, @clz(eligible));
                    if (priorities[index] == self.priority_top) return index;
                    if (selected == null or priorities[index] > priorities[selected.?])
                        selected = index;
                    eligible &= ~piece_mask(index);
                }
            }
            return selected;
        }

        fn rarest_range(
            self: *const Self,
            available: []const u8,
            rarity: []const u8,
            range: Range,
            previous: ?u32,
        ) ?u32 {
            var selected = previous;
            if (selected) |index| if (rarity[index] == 1) return index;
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            var byte_index = range.first / 8;
            const bytes_end = (range.end + 7) / 8;
            while (byte_index < bytes_end) : (byte_index += 1) {
                var eligible = self.eligible_byte(available, byte_index, range, leased);
                while (eligible != 0) {
                    const index = byte_index * 8 + @as(u32, @clz(eligible));
                    if (selected == null or rarity[index] < rarity[selected.?]) selected = index;
                    if (rarity[index] == 1) return index;
                    eligible &= ~piece_mask(index);
                }
            }
            return selected;
        }

        fn observed_range(
            self: *const Self,
            available: []const u8,
            rarity: []const u8,
            range: Range,
            previous: ?u32,
        ) !?u32 {
            var selected = previous;
            var selected_count: u8 = if (previous) |index| try count_of(rarity, index) else 0;
            if (selected != null and selected_count == 1) return selected;
            var leased_buffer: [slots_max]u32 = undefined;
            const leased = self.active_leases(&leased_buffer);
            var byte_index = range.first / 8;
            const bytes_end = (range.end + 7) / 8;
            while (byte_index < bytes_end) : (byte_index += 1) {
                var eligible = self.eligible_byte(available, byte_index, range, leased);
                while (eligible != 0) {
                    const index = byte_index * 8 + @as(u32, @clz(eligible));
                    const count = try count_of(rarity, index);
                    if (count == 1) return index;
                    if (selected == null or count < selected_count) {
                        selected = index;
                        selected_count = count;
                    }
                    eligible &= ~piece_mask(index);
                }
            }
            return selected;
        }

        fn eligible_byte(
            self: *const Self,
            available: []const u8,
            byte_index: u32,
            range: Range,
            leased: []const u32,
        ) u8 {
            var eligible = available[byte_index] & ~self.verified[byte_index];
            if (self.wanted) |wanted| eligible &= wanted[byte_index];
            if (eligible == 0 or range.first == range.end) return 0;
            if (byte_index == range.first / 8) {
                eligible &= @as(u8, 0xff) >> @as(u3, @intCast(range.first % 8));
            }
            if (range.end - byte_index * 8 < 8) {
                const unused: u3 = @intCast(8 - (range.end - byte_index * 8));
                eligible &= @as(u8, 0xff) << unused;
            }
            for (leased) |index| {
                if (index / 8 == byte_index) eligible &= ~piece_mask(index);
            }
            return eligible;
        }

        fn active_leases(self: *const Self, buffer: *[slots_max]u32) []const u32 {
            var count: usize = 0;
            for (self.leases[0..self.slots_len]) |lease| {
                const index = lease orelse continue;
                buffer[count] = index;
                count += 1;
            }
            return buffer[0..count];
        }
    };
}

pub const Scheduler = SchedulerFor(.{ .slots_max = workers_max, .availability_max = workers_max });
pub const swarm_peers_max = 255;
pub const swarm_slots_max = swarm_peers_max;
pub const swarm_slots_default = 32;
pub const swarm_availability_max = swarm_peers_max;
pub const SwarmScheduler = SchedulerFor(.{
    .slots_max = swarm_slots_max,
    .availability_max = swarm_availability_max,
});

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

fn observed_count(availability_max: u8, rarity: []const u8, index: u32) !u8 {
    const count = rarity[index];
    if (count == 0 or count > availability_max) return error.InvalidAvailabilityCount;
    return count;
}

fn validate_rarity(
    availability_max: u8,
    piece_count: u32,
    available: []const u8,
    rarity: []const u8,
) !void {
    if (rarity.len < piece_count) return error.BufferTooSmall;
    for (rarity[0..piece_count], 0..) |count, index| {
        if (count > availability_max or (count == 0 and has_piece(available, @intCast(index)))) {
            return error.InvalidAvailabilityCount;
        }
    }
}

fn validate_bitmap(piece_count: u32, bits: []const u8) !usize {
    const length = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (bits.len < length) return error.BufferTooSmall;
    if (piece_count % 8 != 0) {
        const unused: u3 = @intCast(8 - piece_count % 8);
        const mask = (@as(u8, 1) << unused) - 1;
        if (bits[length - 1] & mask != 0) return error.InvalidBitfield;
    }
    return length;
}

fn piece_mask(index: u32) u8 {
    return @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn has_piece(bits: []const u8, index: u32) bool {
    return bits[index / 8] & piece_mask(index) != 0;
}

fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= piece_mask(index);
}

test "scheduler: complementary peers own disjoint leases and complete exact pieces" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(1, &.{0x50}, 0));
    try std.testing.expectError(error.WorkerBusy, scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expect(!try scheduler.commit(0, 0));
    try std.testing.expect(!try scheduler.commit(1, 1));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xa0}, 0));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim(1, &.{0x50}, 0));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expect(try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(u8, 0xf0), bits[0]);
    try std.testing.expectEqual(@as(?u32, null), try scheduler.claim(1, &.{0xf0}, 0));
}

test "scheduler: unavailable and leased pieces are skipped without losing released work" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0x80}, 0));
    try std.testing.expectEqual(@as(?u32, null), try scheduler.claim(1, &.{0x80}, 0));
    try scheduler.release(0);
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &.{0x80}, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try scheduler.release(0);
    try std.testing.expect(!try scheduler.commit(1, 0));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(try scheduler.commit(0, 1));
}

test "scheduler: changed priorities precede normal order and preserve active leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(8, &bits);
    const window = (@as(u64, 2) << 32) | 5;
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xff}, window));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim(1, &.{0xff}, window));
    try scheduler.release(0);
    const changed = (@as(u64, 6) << 32) | 8;
    try std.testing.expectEqual(@as(?u32, 6), try scheduler.claim(0, &.{0xff}, changed));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &.{0xff}, 0));
    try std.testing.expect(!try scheduler.commit(0, 6));
    try std.testing.expectEqual(@as(?u32, 7), try scheduler.claim(0, &.{0xff}, changed));
}

test "scheduler: resumed bitmap padding empty torrents and maximum capacity are checked" {
    var bits: [2]u8 = .{ 0xff, 0x80 };
    var scheduler = try Scheduler.init(9, &bits);
    try std.testing.expect(scheduler.complete());
    try std.testing.expectEqual(@as(u32, 9), scheduler.completed_count);
    bits[1] = 1;
    try std.testing.expectError(error.InvalidBitfield, Scheduler.init(9, &bits));
    try std.testing.expectError(error.BufferTooSmall, Scheduler.init(9, bits[0..1]));
    try std.testing.expectError(error.TooManyPieces, Scheduler.init(pieces_max + 1, &bits));
    var empty: [0]u8 = .{};
    var none = try Scheduler.init(0, &empty);
    try std.testing.expect(none.complete());
    try std.testing.expectEqual(@as(?u32, null), try none.claim(0, &.{}, 0));
    var maximum: [pieces_max / 8]u8 = @splat(0xff);
    const full = try Scheduler.init(pieces_max, &maximum);
    try std.testing.expect(full.complete());
    try std.testing.expectEqual(@as(u32, pieces_max), full.completed_count);
}

test "scheduler: hostile workers leases bitmaps and windows fail before mutation" {
    var bits: [2]u8 = .{ 0, 0 };
    var scheduler = try Scheduler.init(9, &bits);
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.claim(2, &bits, 0));
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.release(255));
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.commit(2, 0));
    try std.testing.expectError(error.InvalidPieceLease, scheduler.commit(0, 0));
    try std.testing.expectError(error.InvalidPieceIndex, scheduler.commit(0, 9));
    try std.testing.expectError(error.BufferTooSmall, scheduler.claim(0, &.{0xff}, 0));
    try std.testing.expectError(error.InvalidBitfield, scheduler.claim(0, &.{ 0xff, 1 }, 0));
    try std.testing.expectError(error.InvalidPriorityWindow, scheduler.claim(0, &bits, 10));
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim(0, &bits, (@as(u64, 8) << 32) | 7),
    );
    try std.testing.expectEqual(@as(u32, 0), scheduler.completed_count);
    try std.testing.expectEqual([workers_max]?u32{ null, null }, scheduler.leases);
}

test "scheduler: bounded fuzz preserves leases failures and changing priorities" {
    try std.testing.fuzz({}, fuzz_scheduler, .{});
}

fn fuzz_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(129));
    var bits: [16]u8 = @splat(0);
    var available: [workers_max][16]u8 = @splat(@splat(0));
    var seen: [128]bool = @splat(false);
    for (0..count) |index| {
        for (&available) |*peer| if (smith.value(bool)) {
            mark(peer, @intCast(index));
        };
        if (smith.value(bool)) {
            mark(&bits, @intCast(index));
            seen[index] = true;
        }
    }
    var scheduler = try Scheduler.init(count, &bits);
    for (0..256) |_| {
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (smith.value(bool)) {
                try std.testing.expect(!seen[index]);
                _ = try scheduler.commit(worker, index);
                seen[index] = true;
            } else try scheduler.release(worker);
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const selected = try scheduler.claim(
                worker,
                &available[worker],
                (@as(u64, first) << 32) | end,
            );
            if (selected) |index| {
                try std.testing.expect(index < count and !seen[index]);
                try std.testing.expect(has_piece(&available[worker], index));
                try std.testing.expect(scheduler.leases[1 - worker] != index);
            }
        }
    }
    for (0..workers_max) |worker| try scheduler.release(@intCast(worker));
    for (0..count) |index| mark(&available[0], @intCast(index));
    for (0..count) |_| {
        const index = (try scheduler.claim(0, &available[0], 0)) orelse break;
        try std.testing.expect(!seen[index]);
        _ = try scheduler.commit(0, index);
        seen[index] = true;
    }
    try std.testing.expect(scheduler.complete());
    for (seen[0..count]) |verified| try std.testing.expect(verified);
}

test "scheduler: priority boundaries clip bytes and the final partial byte" {
    var bits: [3]u8 = .{ 0, 0, 0 };
    var scheduler = try Scheduler.init(17, &bits);
    const available = [_]u8{ 0xff, 0xff, 0x80 };
    const crossing = (@as(u64, 7) << 32) | 10;
    try std.testing.expectEqual(@as(?u32, 7), try scheduler.claim(0, &available, crossing));
    try std.testing.expectEqual(@as(?u32, 8), try scheduler.claim(1, &available, crossing));
    try std.testing.expect(!try scheduler.commit(0, 7));
    try scheduler.release(1);
    const tail = (@as(u64, 16) << 32) | 17;
    try std.testing.expectEqual(@as(?u32, 16), try scheduler.claim(0, &available, tail));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(1, &available, tail));
    try std.testing.expect(!try scheduler.commit(0, 16));
    try std.testing.expect(!try scheduler.commit(1, 0));
    try std.testing.expectEqual(@as(?u32, 8), try scheduler.claim(1, &available, crossing));
}

test "rarest scheduler: minimum rarity precedes cursor and ties rotate with exclusive leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    const rarity = [_]u8{ 2, 2, 1, 1 };
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim_rarest(1, &.{0xf0}, 0, &rarity));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try std.testing.expect(!try scheduler.commit(1, 3));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_rarest(0, &.{0xf0}, 0, &rarity));
}

test "rarest scheduler: sequential stream window overrides rarity without revoking active leases" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(8, &bits);
    const rarity = [_]u8{ 1, 1, 1, 2, 2, 2, 1, 1 };
    const first_window = (@as(u64, 3) << 32) | 6;
    try std.testing.expectEqual(
        @as(?u32, 3),
        try scheduler.claim_rarest(0, &.{0xff}, first_window, &rarity),
    );
    const next_window = (@as(u64, 4) << 32) | 7;
    try std.testing.expectEqual(
        @as(?u32, 4),
        try scheduler.claim_rarest(1, &.{0xff}, next_window, &rarity),
    );
    try std.testing.expectEqual(@as(?u32, 3), scheduler.leases[0]);
    try scheduler.release(1);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(1, &.{0xff}, 0, &rarity));
    try std.testing.expect(!try scheduler.commit(0, 3));
    try std.testing.expect(!try scheduler.commit(1, 0));
}

test "rarest scheduler: resumed unavailable and leased pieces cannot become rare candidates" {
    var bits: [2]u8 = .{ 0x80, 0 };
    var scheduler = try Scheduler.init(9, &bits);
    const rarity = [_]u8{ 1, 2, 1, 2, 1, 2, 1, 2, 1 };
    try std.testing.expectEqual(
        @as(?u32, 8),
        try scheduler.claim_rarest(0, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
    try std.testing.expectEqual(
        @as(?u32, 1),
        try scheduler.claim_rarest(1, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
    try std.testing.expect(!try scheduler.commit(0, 8));
    try scheduler.release(1);
    const tail = (@as(u64, 8) << 32) | 9;
    try std.testing.expectEqual(
        @as(?u32, 1),
        try scheduler.claim_rarest(0, &.{ 0xc0, 0x80 }, tail, &rarity),
    );
    try std.testing.expectEqual(
        @as(?u32, null),
        try scheduler.claim_rarest(1, &.{ 0xc0, 0x80 }, 0, &rarity),
    );
}

test "rarest scheduler: hostile rarity vectors fail atomically even with a stream candidate" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const before = scheduler;
    const window = (@as(u64, 1) << 32) | 2;
    try std.testing.expectError(
        error.InvalidWorkerIndex,
        scheduler.claim_rarest(2, &.{0xe0}, window, &.{ 1, 1, 1 }),
    );
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim_rarest(0, &.{0xe0}, 4, &.{ 1, 1, 1 }),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1, 3 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0xe0}, window, &.{ 1, 1, 0 }),
    );
    try std.testing.expectError(
        error.InvalidAvailabilityCount,
        scheduler.claim_rarest(0, &.{0x40}, window, &.{ 1, 1, 255 }),
    );
    try std.testing.expectError(
        error.InvalidBitfield,
        scheduler.claim_rarest(0, &.{0xe1}, window, &.{ 1, 1, 1 }),
    );
    try std.testing.expectEqualDeep(before, scheduler);
    try std.testing.expectEqual(@as(u8, 0), bits[0]);
}

test "rarest scheduler: empty and maximum capacities remain caller bounded" {
    var empty: [0]u8 = .{};
    var none = try Scheduler.init(0, &empty);
    try std.testing.expect((try none.claim_rarest(0, &.{}, 0, &.{})) == null);
    var bits: [pieces_max / 8]u8 = @splat(0xff);
    bits[bits.len - 1] = 0xfe;
    const rarity: [pieces_max]u8 = @splat(1);
    var available: [pieces_max / 8]u8 = @splat(0);
    available[available.len - 1] = 1;
    var scheduler = try Scheduler.init(pieces_max, &bits);
    try std.testing.expectEqual(
        @as(?u32, pieces_max - 1),
        try scheduler.claim_rarest(0, &available, 0, &rarity),
    );
}

test "rarest scheduler: seeded rarity changes match independent selection" {
    try std.testing.fuzz({}, fuzz_rarest_scheduler, .{});
}

fn model_rarest(
    scheduler: Scheduler,
    worker: u8,
    available: []const u8,
    rarity: []const u8,
    window: u64,
) ?u32 {
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    for (first..end) |offset| {
        const index: u32 = @intCast(offset);
        if (model_eligible(scheduler, available, index)) return index;
    }
    var selected: ?u32 = null;
    for (0..scheduler.piece_count) |offset| {
        const index: u32 = @intCast((scheduler.normal_cursor[worker] + offset) %
            scheduler.piece_count);
        if (!model_eligible(scheduler, available, index)) continue;
        if (selected == null or rarity[index] < rarity[selected.?]) selected = index;
    }
    return selected;
}

fn model_eligible(scheduler: Scheduler, available: []const u8, index: u32) bool {
    if (scheduler.wanted) |wanted| if (!has_piece(wanted, index)) return false;
    if (!has_piece(available, index) or has_piece(scheduler.verified, index)) return false;
    for (scheduler.leases) |lease| if (lease == index) return false;
    return true;
}

fn fuzz_rarest_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(129));
    var bits: [16]u8 = @splat(0);
    var available: [16]u8 = @splat(0);
    var rarity: [128]u8 = @splat(0);
    var scheduler = try Scheduler.init(count, &bits);
    for (0..256) |_| {
        for (0..count) |index| {
            rarity[index] = @intCast(smith.index(workers_max + 1));
            const mask = piece_mask(@intCast(index));
            if (rarity[index] != 0 and smith.value(bool)) {
                available[index / 8] |= mask;
            } else available[index / 8] &= ~mask;
        }
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (smith.value(bool)) {
                _ = try scheduler.commit(worker, index);
            } else try scheduler.release(worker);
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const window = (@as(u64, first) << 32) | end;
            const expected = model_rarest(scheduler, worker, &available, &rarity, window);
            const selected = try scheduler.claim_rarest(worker, &available, window, &rarity);
            try std.testing.expectEqual(expected, selected);
            if (selected) |index| {
                try std.testing.expect(!has_piece(&bits, index));
                try std.testing.expect(scheduler.leases[1 - worker] != index);
            }
        }
    }
}

test "observed scheduler: uniform proofs retain exact sequential cursor and window order" {
    for ([_]u8{ 1, 2 }) |count| {
        var strict_bits: [1]u8 = .{0};
        var observed_bits: [1]u8 = .{0};
        var strict = try Scheduler.init(8, &strict_bits);
        var trusted = try Scheduler.init(8, &observed_bits);
        const counts: [8]u8 = @splat(count);
        for (0..8) |step| {
            const window = if (step < 3) (@as(u64, 4) << 32) | 7 else 0;
            const expected = (try strict.claim(0, &.{0xff}, window)).?;
            const selected = (try trusted.claim_observed(0, &.{0xff}, window, .{
                .counts = &counts,
                .generation = 1,
                .uniform = true,
            })).?;
            try std.testing.expectEqual(expected, selected);
            _ = try strict.commit(0, expected);
            _ = try trusted.commit(0, selected);
        }
        try std.testing.expect(trusted.complete());
    }
}

test "observed scheduler: released undone rare lease invalidates both cached floors" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const counts = [_]u8{ 1, 2, 2 };
    const observed = Observed{ .counts = &counts, .generation = 1, .uniform = false };
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(0, &.{0xe0}, 0, &counts));
    try std.testing.expectEqual(
        @as(?u32, 1),
        try scheduler.claim_observed(1, &.{0xe0}, 0, observed),
    );
    try std.testing.expectEqual(@as(u8, 2), scheduler.observed_floor[1]);
    try std.testing.expect(!try scheduler.commit(1, 1));
    try scheduler.release(0);
    try std.testing.expectEqual([workers_max]u8{ 1, 1 }, scheduler.observed_floor);
    try std.testing.expectEqual(
        @as(?u32, 0),
        try scheduler.claim_observed(1, &.{0xe0}, 0, observed),
    );
}

test "observed scheduler: changed generation invalidates a proven global minimum of two" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    var counts = [_]u8{ 2, 2, 2 };
    var observed = Observed{ .counts = &counts, .generation = 1, .uniform = false };
    try std.testing.expectEqual(
        @as(?u32, 0),
        try scheduler.claim_observed(0, &.{0xe0}, 0, observed),
    );
    try std.testing.expectEqual(@as(u8, 2), scheduler.observed_floor[0]);
    try std.testing.expect(!try scheduler.commit(0, 0));
    counts[2] = 1;
    observed.generation += 1;
    try std.testing.expectEqual(
        @as(?u32, 2),
        try scheduler.claim_observed(0, &.{0xe0}, 0, observed),
    );
}

test "observed scheduler: priority precedes mixed rarity and cannot revoke another lease" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    const observed = Observed{ .counts = &.{ 1, 2, 2, 2 }, .generation = 1, .uniform = false };
    const window = (@as(u64, 3) << 32) | 4;
    try std.testing.expectEqual(
        @as(?u32, 3),
        try scheduler.claim_observed(0, &.{0xf0}, window, observed),
    );
    try std.testing.expectEqual(@as(u8, 1), scheduler.observed_floor[0]);
    try std.testing.expectEqual(
        @as(?u32, 0),
        try scheduler.claim_observed(1, &.{0xf0}, 0, observed),
    );
    try std.testing.expectEqual(@as(?u32, 3), scheduler.leases[0]);
    try std.testing.expectError(
        error.WorkerBusy,
        scheduler.claim_observed(0, &.{0xf0}, 0, observed),
    );
}

test "observed scheduler: bad consumed counters and malformed shapes fail atomically" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(2, &bits);
    const before = scheduler;
    for ([_]bool{ false, true }) |uniform| {
        for ([_]u8{ 0, 3, 255 }) |count| {
            try std.testing.expectError(
                error.InvalidAvailabilityCount,
                scheduler.claim_observed(0, &.{0xc0}, 0, .{
                    .counts = &.{ count, 2 },
                    .generation = 1,
                    .uniform = uniform,
                }),
            );
            try std.testing.expectEqualDeep(before, scheduler);
        }
    }
    try std.testing.expectError(error.BufferTooSmall, scheduler.claim_observed(0, &.{0xc0}, 0, .{
        .counts = &.{1},
        .generation = 0,
        .uniform = true,
    }));
    try std.testing.expectError(error.InvalidBitfield, scheduler.claim_observed(0, &.{0xc1}, 0, .{
        .counts = &.{ 1, 1 },
        .generation = 0,
        .uniform = true,
    }));
    try std.testing.expectEqualDeep(before, scheduler);
}

test "observed scheduler: seeded generations commits and releases match strict rarest order" {
    try std.testing.fuzz({}, fuzz_observed_scheduler, .{});
}

fn uniform_rarity(available: []const u8, rarity: []const u8, count: u32) bool {
    var previous: ?u8 = null;
    for (0..count) |index| {
        if (!has_piece(available, @intCast(index))) continue;
        if (previous) |value| {
            if (value != rarity[index]) return false;
        } else previous = rarity[index];
    }
    return true;
}

fn change_observed_model(
    available: *[workers_max][16]u8,
    rarity: *[128]u8,
    count: u32,
    smith: *std.testing.Smith,
) void {
    for (0..count) |index| {
        rarity[index] = 0;
        for (available) |*peer| {
            const mask = piece_mask(@intCast(index));
            if (smith.value(bool)) {
                peer[index / 8] |= mask;
                rarity[index] += 1;
            } else peer[index / 8] &= ~mask;
        }
    }
}

fn fuzz_observed_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(129));
    var strict_bits: [16]u8 = @splat(0);
    var observed_bits: [16]u8 = @splat(0);
    var available: [workers_max][16]u8 = @splat(@splat(0));
    var rarity: [128]u8 = @splat(0);
    var strict = try Scheduler.init(count, &strict_bits);
    var trusted = try Scheduler.init(count, &observed_bits);
    var generation: u64 = 0;
    for (0..256) |_| {
        if (smith.value(bool)) {
            change_observed_model(&available, &rarity, count, smith);
            generation += 1;
        }
        const worker: u8 = @intCast(smith.index(workers_max));
        if (strict.leases[worker]) |index| {
            if (smith.value(bool)) {
                try std.testing.expectEqual(
                    try strict.commit(worker, index),
                    try trusted.commit(worker, index),
                );
            } else {
                try strict.release(worker);
                try trusted.release(worker);
            }
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const window = (@as(u64, first) << 32) | end;
            const expected = try strict.claim_rarest(worker, &available[worker], window, &rarity);
            const selected = try trusted.claim_observed(worker, &available[worker], window, .{
                .counts = &rarity,
                .generation = generation,
                .uniform = uniform_rarity(&available[worker], &rarity, count),
            });
            try std.testing.expectEqual(expected, selected);
        }
        try std.testing.expectEqualDeep(strict.leases, trusted.leases);
        try std.testing.expectEqualSlices(u8, &strict_bits, &observed_bits);
    }
}

test "selected scheduler: exclusive sequential and rarest claims skip excluded pieces" {
    var bits: [1]u8 = .{0x80};
    var scheduler = try Scheduler.init(4, &bits);
    try std.testing.expectEqual(@as(u32, 1), scheduler.completed_count);
    try scheduler.select(&.{0x60});
    try std.testing.expectEqual(@as(u32, 2), scheduler.target_count);
    try std.testing.expectEqual(@as(u32, 0), scheduler.completed_count);
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_rarest(
        0,
        &.{0xf0},
        1,
        &.{ 1, 2, 1, 2 },
    ));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(1, &.{0xf0}, 0));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expect(try scheduler.commit(1, 1));
    try std.testing.expectEqual(@as(u8, 0xe0), bits[0]);
    try std.testing.expect(!has_piece(&bits, 3));
    try std.testing.expect((try scheduler.claim(0, &.{0xf0}, 0)) == null);
}

test "selected scheduler: selected resumed pieces complete without fake verification" {
    var bits: [1]u8 = .{0x20};
    var scheduler = try Scheduler.init(4, &bits);
    try scheduler.select(&.{0x20});
    try std.testing.expect(scheduler.complete());
    try std.testing.expectEqual(@as(u32, 1), scheduler.completed_count);
    try std.testing.expectEqual(@as(u32, 1), scheduler.target_count);
    try scheduler.select(&.{0});
    try std.testing.expect(scheduler.complete());
    try std.testing.expectEqual(@as(u32, 0), scheduler.completed_count);
    try std.testing.expectEqual(@as(u8, 0x20), bits[0]);
    var empty: [0]u8 = .{};
    var none = try Scheduler.init(0, &empty);
    try none.select(&.{});
    try std.testing.expect(none.complete());
}

test "selected scheduler: invalid masks and active leases reject atomically" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const initial = scheduler;
    try std.testing.expectError(error.BufferTooSmall, scheduler.select(&.{}));
    try std.testing.expectError(error.InvalidBitfield, scheduler.select(&.{0xe1}));
    try std.testing.expectEqualDeep(initial, scheduler);
    try scheduler.select(&.{0xc0});
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xe0}, 0));
    const leased = scheduler;
    try std.testing.expectError(error.WorkerBusy, scheduler.select(&.{0x20}));
    try std.testing.expectEqualDeep(leased, scheduler);
    try scheduler.release(0);
    try scheduler.select(&.{0x20});
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xe0}, 0));
}

test "selected scheduler: changed selection invalidates observed proof with same generation" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const observed: Observed = .{ .counts = &.{ 1, 2, 2 }, .generation = 1, .uniform = false };
    try scheduler.select(&.{0x60});
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_observed(
        0,
        &.{0xe0},
        0,
        observed,
    ));
    try std.testing.expectEqual(@as(u8, 2), scheduler.observed_floor[0]);
    try std.testing.expect(!try scheduler.commit(0, 1));
    try scheduler.select(&.{0xa0});
    try std.testing.expectEqual([workers_max]u8{ 1, 1 }, scheduler.observed_floor);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_observed(
        0,
        &.{0xe0},
        0,
        observed,
    ));
    try scheduler.release(0);
    const window = (@as(u64, 1) << 32) | 3;
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_observed(
        1,
        &.{0xe0},
        window,
        observed,
    ));
}

test "selected scheduler: forged excluded lease cannot publish verified data" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(2, &bits);
    try scheduler.select(&.{0x80});
    scheduler.leases[0] = 1;
    const previous = scheduler;
    try std.testing.expectError(error.InvalidPieceLease, scheduler.commit(0, 1));
    try std.testing.expectEqualDeep(previous, scheduler);
    try std.testing.expectEqual(@as(u8, 0), bits[0]);
}

test "selected scheduler: bounded selections agree with independent eligibility model" {
    try std.testing.fuzz({}, fuzz_selected_scheduler, .{});
}

fn fuzz_selected_scheduler(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(65));
    var strict_bits: [8]u8 = @splat(0);
    var observed_bits: [8]u8 = @splat(0);
    var wanted: [8]u8 = @splat(0);
    var available: [8]u8 = @splat(0);
    var counts: [64]u8 = @splat(0);
    for (0..count) |index| {
        if (smith.value(bool)) mark(&strict_bits, @intCast(index));
        if (smith.value(bool)) mark(&wanted, @intCast(index));
    }
    observed_bits = strict_bits;
    var strict = try Scheduler.init(count, &strict_bits);
    var trusted = try Scheduler.init(count, &observed_bits);
    try strict.select(&wanted);
    try trusted.select(&wanted);
    for (0..128) |step| {
        for (0..count) |index| {
            counts[index] = 1 + @as(u8, @intFromBool(smith.value(bool)));
            if (smith.value(bool)) {
                mark(&available, @intCast(index));
            } else available[index / 8] &= ~piece_mask(@intCast(index));
        }
        const worker: u8 = @intCast(smith.index(workers_max));
        if (strict.leases[worker]) |index| {
            if (smith.value(bool)) {
                try std.testing.expectEqual(
                    try strict.commit(worker, index),
                    try trusted.commit(worker, index),
                );
            } else {
                try strict.release(worker);
                try trusted.release(worker);
            }
        } else {
            const first: u32 = @intCast(smith.index(count + 1));
            const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
            const window = (@as(u64, first) << 32) | end;
            const expected = model_rarest(strict, worker, &available, &counts, window);
            try std.testing.expectEqual(expected, try strict.claim_rarest(
                worker,
                &available,
                window,
                &counts,
            ));
            try std.testing.expectEqual(expected, try trusted.claim_observed(
                worker,
                &available,
                window,
                .{ .counts = &counts, .generation = step + 1, .uniform = false },
            ));
        }
        try std.testing.expectEqualDeep(strict.leases, trusted.leases);
        try std.testing.expectEqualSlices(u8, &strict_bits, &observed_bits);
        var selected_verified: u32 = 0;
        for (0..count) |index| {
            if (has_piece(&wanted, @intCast(index)) and has_piece(&strict_bits, @intCast(index))) {
                selected_verified += 1;
            }
        }
        try std.testing.expectEqual(selected_verified, strict.completed_count);
        try std.testing.expectEqual(selected_verified == strict.target_count, strict.complete());
    }
}

test "endgame scheduler: duplication begins only after all normal eligible work is leased" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect((try scheduler.claim_endgame(1, &.{0xe0}, 0)) == null);
    try std.testing.expect((try scheduler.claim_endgame(1, &.{0x80}, 0)) == null);
    _ = try scheduler.commit(0, 0);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect((try scheduler.claim_endgame(1, &.{0xe0}, 0)) == null);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_endgame(1, &.{0x40}, 0));
    try std.testing.expectEqual([workers_max]?u32{ 1, 1 }, scheduler.leases);
    try std.testing.expect(!try scheduler.commit(1, 1));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(u32, 2), scheduler.completed_count);
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xe0}, 0));
}

test "endgame scheduler: selected target and releases retain verified and excluded state" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    try scheduler.select(&.{0x20});
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &.{0xf0}, 0));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_endgame(1, &.{0xf0}, 0));
    try scheduler.release(1);
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim_endgame(1, &.{0xf0}, 0));
    try std.testing.expect(try scheduler.commit(0, 2));
    try std.testing.expectError(error.PieceAlreadyVerified, scheduler.commit(1, 2));
    try scheduler.release(1);
    try std.testing.expectEqual(@as(u8, 0x20), bits[0]);
    try std.testing.expect((try scheduler.claim_endgame(1, &.{0xf0}, 0)) == null);
}

test "endgame scheduler: hostile request shapes are atomic" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(2, &bits);
    _ = try scheduler.claim(0, &.{0xc0}, 0);
    const before = scheduler;
    try std.testing.expectError(error.InvalidWorkerIndex, scheduler.claim_endgame(2, &.{0xc0}, 0));
    try std.testing.expectError(error.InvalidBitfield, scheduler.claim_endgame(1, &.{0xc1}, 0));
    try std.testing.expectError(error.BufferTooSmall, scheduler.claim_endgame(1, &.{}, 0));
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim_endgame(1, &.{0xc0}, 3),
    );
    try std.testing.expectError(error.WorkerBusy, scheduler.claim_endgame(0, &.{0xc0}, 0));
    try std.testing.expectEqualDeep(before, scheduler);
}

test "endgame scheduler: seeded duplicate races agree with independent bitmap accounting" {
    try std.testing.fuzz({}, fuzz_endgame, .{});
    var prng = std.Random.Xoshiro256.init(0xe0d6_a6e0_2bad_5eed);
    var input: [128]u8 = undefined;
    for (0..1000) |_| {
        prng.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_endgame({}, &smith);
    }
}

fn expected_duplicate(scheduler: Scheduler, available: []const u8) ?u32 {
    var remaining: u32 = 0;
    for (0..scheduler.piece_count) |offset| {
        const index: u32 = @intCast(offset);
        if (scheduler.wanted) |wanted| if (!has_piece(wanted, index)) continue;
        if (has_piece(scheduler.verified, index)) continue;
        remaining += 1;
        if (model_eligible(scheduler, available, index)) return null;
    }
    if (remaining == 0 or remaining > workers_max) return null;
    for (scheduler.leases) |lease| {
        const index = lease orelse continue;
        if (has_piece(scheduler.verified, index) or !has_piece(available, index)) continue;
        if (scheduler.wanted) |wanted| if (!has_piece(wanted, index)) continue;
        return index;
    }
    return null;
}

fn fuzz_endgame(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(9));
    var bits: [1]u8 = .{0};
    var wanted: [1]u8 = .{0};
    var available: [1]u8 = .{0};
    for (0..count) |index| {
        if (smith.value(bool)) mark(&wanted, @intCast(index));
    }
    var scheduler = try Scheduler.init(count, &bits);
    try scheduler.select(&wanted);
    for (0..128) |_| {
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (!has_piece(&bits, index) and smith.value(bool)) {
                _ = try scheduler.commit(worker, index);
            } else try scheduler.release(worker);
        } else {
            available[0] = 0;
            for (0..count) |index| {
                if (smith.value(bool)) mark(&available, @intCast(index));
            }
            if ((try scheduler.claim(worker, &available, 0)) != null) continue;
            const expected = expected_duplicate(scheduler, &available);
            try std.testing.expectEqual(
                expected,
                try scheduler.claim_endgame(worker, &available, 0),
            );
        }
        try std.testing.expectEqual(
            @as(u32, @popCount(bits[0] & wanted[0])),
            scheduler.completed_count,
        );
    }
}

test "file priority scheduler: streaming precedes file priority then rarity then cursor" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    const priorities = [_]u8{ 1, 7, 2, 7 };
    try scheduler.select_priorities(&.{0xf0}, &priorities);
    const counts = [_]u8{ 1, 2, 1, 1 };
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_rarest(
        0,
        &.{0xf0},
        1,
        &counts,
    ));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim_rarest(
        0,
        &.{0xf0},
        0,
        &counts,
    ));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(1, &.{0xf0}, 0));
    const leased = scheduler;
    try std.testing.expectError(
        error.WorkerBusy,
        scheduler.select_priorities(&.{0xf0}, &priorities),
    );
    try std.testing.expectEqualDeep(leased, scheduler);
    _ = try scheduler.commit(0, 3);
    try scheduler.release(1);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_observed(0, &.{0xf0}, 0, .{
        .counts = &counts,
        .generation = 1,
        .uniform = false,
    }));
    try scheduler.release(0);
    try scheduler.select(&.{0xf0});
    try std.testing.expect(scheduler.priorities == null);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xf0}, 0));
}

test "file priority scheduler: uniform observed rarity cannot hide higher file priorities" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &bits);
    try scheduler.select_priorities(&.{0xf0}, &.{ 1, 2, 3, 7 });
    const observed: Observed = .{ .counts = &.{ 2, 2, 2, 2 }, .generation = 1, .uniform = true };
    try std.testing.expectEqual(
        @as(?u32, 3),
        try scheduler.claim_observed(0, &.{0xf0}, 0, observed),
    );
    try scheduler.release(0);
    try scheduler.select_priorities(&.{0xf0}, &.{ 7, 3, 2, 1 });
    try std.testing.expectEqual(
        @as(?u32, 0),
        try scheduler.claim_observed(0, &.{0xf0}, 0, observed),
    );
}

test "file priority scheduler: ordered claims follow priority then index" {
    var verified: [2]u8 = @splat(0);
    const available: [2]u8 = @splat(0xff);
    var scheduler = try Scheduler.init(16, &verified);
    for ([_]u32{ 0, 1 }) |expected| {
        try std.testing.expectEqual(expected, (try scheduler.claim_ordered(0, &available, 0)).?);
        try std.testing.expect(!try scheduler.commit(0, expected));
    }
    var priorities: [16]u8 = @splat(4);
    @memset(priorities[8..10], 7);
    priorities[2] = 0;
    try scheduler.retarget_priorities(&.{ 0xdf, 0xff }, &priorities);
    for ([_]u32{ 8, 9, 3, 4 }) |expected| {
        try std.testing.expectEqual(expected, (try scheduler.claim_ordered(0, &available, 0)).?);
        try std.testing.expect(!try scheduler.commit(0, expected));
    }
    try std.testing.expectEqual(@as(?u32, 5), try scheduler.claim_ordered(0, &available, 0));
    try std.testing.expectError(error.WorkerBusy, scheduler.claim_ordered(0, &available, 0));
    try std.testing.expectEqual(@as(?u32, null), try scheduler.claim_ordered(1, &.{ 0, 0 }, 0));
}

test "file priority scheduler: ordered claims continue in order after the playback window" {
    var verified: [2]u8 = @splat(0);
    const available: [2]u8 = @splat(0xff);
    const window = (@as(u64, 12) << 32) | 13;
    var scheduler = try Scheduler.init(16, &verified);
    for ([_]u32{ 12, 0, 1 }) |expected| {
        const claimed = try scheduler.claim_ordered(0, &available, window);
        try std.testing.expectEqual(expected, claimed.?);
        try std.testing.expect(!try scheduler.commit(0, expected));
    }
    var priorities: [16]u8 = @splat(4);
    priorities[9] = 7;
    try scheduler.retarget_priorities(&available, &priorities);
    for ([_]u32{ 9, 2 }) |expected| {
        const claimed = try scheduler.claim_ordered(0, &available, window);
        try std.testing.expectEqual(expected, claimed.?);
        try std.testing.expect(!try scheduler.commit(0, expected));
    }
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        scheduler.claim_ordered(0, &available, 17),
    );
}

test "file priority scheduler: the best priority left follows verified pieces" {
    var verified: [1]u8 = .{0};
    const available = [1]u8{0xff};
    var scheduler = try Scheduler.init(8, &verified);
    try std.testing.expectEqual(@as(u8, 0), scheduler.best_priority(&available));
    try scheduler.select_priorities(&available, &.{ 4, 1, 4, 7, 7, 4, 4, 1 });
    for ([_]u8{ 7, 7, 4, 4, 4, 4, 1, 1 }) |priority| {
        try std.testing.expectEqual(priority, scheduler.priority_top);
        try std.testing.expectEqual(priority, scheduler.best_priority(&available));
        const index = (try scheduler.claim_ordered(0, &available, 0)).?;
        _ = try scheduler.commit(0, index);
    }
    try std.testing.expectEqual(@as(u8, 0), scheduler.priority_top);
    try std.testing.expectEqual(@as(u8, 0), scheduler.best_priority(&available));
}

test "file priority scheduler: ordered claims follow the best priority a peer offers" {
    var verified: [2]u8 = @splat(0);
    var scheduler = try Scheduler.init(16, &verified);
    var priorities: [16]u8 = @splat(1);
    priorities[5] = 3;
    priorities[14] = 6;
    try scheduler.select_priorities(&@as([2]u8, @splat(0xff)), &priorities);
    try std.testing.expectEqual(@as(?u32, 5), try scheduler.claim_ordered(0, &.{ 0xff, 0 }, 0));
    const next = try scheduler.claim_ordered(1, &.{ 0xff, 0xff }, 0);
    try std.testing.expectEqual(@as(?u32, 14), next);
    try scheduler.release(1);
    try scheduler.retarget_priorities(&@as([2]u8, @splat(0xff)), &@as([16]u8, @splat(2)));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_ordered(1, &.{ 0xff, 0xff }, 0));
}

test "file priority scheduler: validation is atomic and endgame retains wanted lease ownership" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    const initial = scheduler;
    try std.testing.expectError(error.BufferTooSmall, scheduler.select_priorities(&.{0xe0}, &.{1}));
    try std.testing.expectError(
        error.InvalidFilePriority,
        scheduler.select_priorities(&.{0xe0}, &.{ 1, 8, 1 }),
    );
    try std.testing.expectError(
        error.InvalidFilePriority,
        scheduler.select_priorities(&.{0xc0}, &.{ 1, 7, 1 }),
    );
    try std.testing.expectEqualDeep(initial, scheduler);
    try scheduler.select_priorities(&.{0xc0}, &.{ 1, 7, 0 });
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_endgame(1, &.{0x40}, 0));
    try std.testing.expect(!try scheduler.commit(1, 1));
    try std.testing.expectError(error.PieceAlreadyVerified, scheduler.commit(0, 1));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(try scheduler.commit(0, 0));
    try std.testing.expectEqual(@as(u8, 0xc0), bits[0]);
}

test "file priority scheduler: retargeting keeps leases and commits now unwanted pieces" {
    var bits: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &bits);
    try scheduler.select_priorities(&.{0xe0}, &.{ 4, 4, 4 });
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expectError(
        error.WorkerBusy,
        scheduler.select_priorities(&.{0x60}, &.{ 0, 4, 4 }),
    );
    try scheduler.retarget_priorities(&.{0x60}, &.{ 0, 4, 4 });
    try std.testing.expectEqual(@as(u32, 2), scheduler.target_count);
    try std.testing.expectEqual(@as(?u32, 0), scheduler.leases[0]);
    try std.testing.expect(!try scheduler.commit_retargeted(0, 0));
    try std.testing.expectEqual(@as(u8, 0x80), bits[0]);
    try std.testing.expectEqual(@as(u32, 0), scheduler.completed_count);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &.{0xe0}, 0));
    try std.testing.expect(!try scheduler.commit_retargeted(0, 1));
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(1, &.{0xe0}, 0));
    try std.testing.expect(try scheduler.commit_retargeted(1, 2));
    try std.testing.expectError(error.InvalidPieceLease, scheduler.commit_retargeted(1, 2));
}

test "file priority scheduler: seeded mixed priorities match independent ordered eligibility" {
    try std.testing.fuzz({}, fuzz_file_priorities, .{});
    var random = std.Random.Xoshiro256.init(0xf11e_5011_cafe_4102);
    var input: [4096]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_file_priorities({}, &smith);
    }
}

fn model_file_priority(
    scheduler: Scheduler,
    available: []const u8,
    window: u64,
    rarity: ?[]const u8,
) ?u32 {
    if (scheduler.complete()) return null;
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    for (first..end) |offset| {
        const index: u32 = @intCast(offset);
        if (model_eligible(scheduler, available, index)) return index;
    }
    var selected: ?u32 = null;
    const priorities = scheduler.priorities.?;
    const cursor = scheduler.normal_cursor[0];
    for (0..scheduler.piece_count) |step| {
        const index: u32 = @intCast((cursor + step) % scheduler.piece_count);
        if (!model_eligible(scheduler, available, index)) continue;
        if (selected) |before| {
            const rarer = if (rarity) |counts| counts[index] < counts[before] else false;
            if (priorities[index] > priorities[before] or
                (priorities[index] == priorities[before] and rarer)) selected = index;
        } else selected = index;
    }
    return selected;
}

fn fuzz_file_priorities(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = 1 + @as(u32, @intCast(smith.index(64)));
    var bits: [8]u8 = @splat(0);
    var wanted: [8]u8 = @splat(0);
    var available: [8]u8 = @splat(0);
    var priorities: [64]u8 = @splat(0);
    var counts: [64]u8 = @splat(0);
    for (0..count) |index| {
        priorities[index] = @intCast(smith.index(8));
        if (priorities[index] != 0) mark(&wanted, @intCast(index));
        if (smith.value(bool)) mark(&bits, @intCast(index));
    }
    var scheduler = try Scheduler.init(count, &bits);
    try scheduler.select_priorities(&wanted, priorities[0..count]);
    for (0..128) |step| {
        const worker: u8 = @intCast(smith.index(workers_max));
        if (scheduler.leases[worker]) |index| {
            if (smith.value(bool)) {
                _ = try scheduler.commit(worker, index);
            } else try scheduler.release(worker);
            continue;
        }
        for (0..count) |index| {
            counts[index] = 1 + @as(u8, @intFromBool(smith.value(bool)));
            if (smith.value(bool)) {
                mark(&available, @intCast(index));
            } else available[index / 8] &= ~piece_mask(@intCast(index));
        }
        const first: u32 = @intCast(smith.index(count + 1));
        const end = first + @as(u32, @intCast(smith.index(count - first + 1)));
        const window = (@as(u64, first) << 32) | end;
        const action = smith.index(3);
        var model = scheduler;
        model.normal_cursor[0] = scheduler.normal_cursor[worker];
        const rarity: ?[]const u8 = if (action == 0) null else &counts;
        const expected = model_file_priority(model, &available, window, rarity);
        const actual = switch (action) {
            0 => try scheduler.claim(worker, &available, window),
            1 => try scheduler.claim_rarest(worker, &available, window, &counts),
            else => try scheduler.claim_observed(worker, &available, window, .{
                .counts = &counts,
                .generation = step + 1,
                .uniform = uniform_rarity(&available, &counts, count),
            }),
        };
        try std.testing.expectEqual(expected, actual);
    }
}

test "file priority scheduler: table cannot alias verified writes or wanted routing" {
    var bytes: [64]u8 = @splat(0);
    bytes[0] = 1;
    bytes[8] = 4;
    var scheduler = try Scheduler.init(64, &bytes);
    const wanted = [_]u8{ 0x80, 0x80, 0, 0, 0, 0, 0, 0 };
    const initial = scheduler;
    try std.testing.expectError(error.BufferOverlap, scheduler.select_priorities(&wanted, &bytes));
    try std.testing.expectEqualDeep(initial, scheduler);
    const table = bytes;
    try std.testing.expectError(
        error.BufferOverlap,
        scheduler.select_priorities(table[0..8], &table),
    );
    try std.testing.expectEqualDeep(initial, scheduler);
    try std.testing.expectEqual(@as(u8, 1), bytes[0]);
}

test "scheduler streams: required then anticipation precede legacy window and file priorities" {
    var verified: [1]u8 = .{0};
    var scheduler = try Scheduler.init(4, &verified);
    var wanted = [_]u8{0xf0};
    var required = [_]u8{0x20};
    var urgent = [_]u8{0x30};
    var priorities = [_]u8{ 7, 4, 0, 0 };
    try scheduler.select_streams(.{
        .wanted = &wanted,
        .required = &required,
        .urgent = &urgent,
        .priorities = &priorities,
    });
    try std.testing.expectEqual(@as(?u32, 2), try scheduler.claim(0, &wanted, 1));
    try std.testing.expect(!try scheduler.commit(0, 2));
    try std.testing.expectEqual(@as(?u32, 3), try scheduler.claim(0, &wanted, 1));
    try std.testing.expect(!try scheduler.commit(0, 3));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &wanted, 1));
    try std.testing.expect(!try scheduler.commit(0, 0));
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(0, &wanted, 0));
    try std.testing.expect(try scheduler.commit(0, 1));
}

test "scheduler streams: observed rarity and endgame retain reservation classes" {
    var verified: [1]u8 = .{0};
    var scheduler = try Scheduler.init(3, &verified);
    var wanted = [_]u8{0xe0};
    var required = [_]u8{0x60};
    var urgent = [_]u8{0xe0};
    var priorities = [_]u8{ 7, 0, 0 };
    try scheduler.select_streams(.{
        .wanted = &wanted,
        .required = &required,
        .urgent = &urgent,
        .priorities = &priorities,
    });
    const observed: Observed = .{ .counts = &.{ 1, 2, 1 }, .generation = 1, .uniform = false };
    const first = try scheduler.claim_observed(0, &wanted, 1, observed);
    try std.testing.expectEqual(@as(?u32, 2), first);
    const second = try scheduler.claim_observed(1, &wanted, 1, observed);
    try std.testing.expectEqual(@as(?u32, 1), second);
    try std.testing.expect(!try scheduler.commit(0, 2));
    const third = try scheduler.claim_observed(0, &wanted, 1, observed);
    try std.testing.expectEqual(@as(?u32, 0), third);
    try scheduler.release(1);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim(1, &wanted, 1));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &wanted, 1));
    try scheduler.release(0);
    try std.testing.expectEqual(@as(?u32, 1), try scheduler.claim_endgame(0, &.{0x40}, 1));
    try scheduler.release(0);
    try std.testing.expect(!try scheduler.commit(1, 1));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim(0, &wanted, 1));
    try std.testing.expectEqual(@as(?u32, 0), try scheduler.claim_endgame(1, &wanted, 1));
}

test "scheduler streams: invalid overlays and live leases preserve the old selection" {
    var verified: [1]u8 = .{0};
    var scheduler = try Scheduler.init(2, &verified);
    var wanted = [_]u8{0xc0};
    var required = [_]u8{0x40};
    var urgent = [_]u8{0x40};
    var priorities = [_]u8{ 4, 0 };
    const options: StreamSelection = .{
        .wanted = &wanted,
        .required = &required,
        .urgent = &urgent,
        .priorities = &priorities,
    };
    try scheduler.select_streams(options);
    _ = try scheduler.claim(0, &wanted, 0);
    try std.testing.expectError(error.WorkerBusy, scheduler.select_streams(options));
    try scheduler.release(0);
    var invalid = options;
    invalid.urgent = &.{0};
    try std.testing.expectError(error.InvalidFilePriority, scheduler.select_streams(invalid));
    invalid = options;
    invalid.required = &wanted;
    try std.testing.expectError(error.BufferOverlap, scheduler.select_streams(invalid));
    try std.testing.expectEqualSlices(u8, &required, scheduler.required.?);
    try scheduler.select(&wanted);
    try std.testing.expect(scheduler.required == null and scheduler.urgent == null);
}

test {
    _ = @import("block_picker.zig");
}
