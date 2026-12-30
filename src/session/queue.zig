const std = @import("std");

pub const entries_max = 16;
pub const entries_capacity_max = 4096;
pub const Index = u16;
pub const unlimited: i32 = -1;

pub const Settings = struct {
    active_downloads: i32 = 3,
    active_seeds: i32 = 5,
    active_limit: i32 = 500,
    dont_count_slow_torrents: bool = true,
    inactive_down_rate: i32 = 2048,
    inactive_up_rate: i32 = 2048,
    auto_manage_startup: i32 = 60,
    share_ratio_limit: i32 = 200,
    seed_time_ratio_limit: i32 = 700,
    seed_time_limit: i32 = 24 * 60 * 60,
    auto_manage_prefer_seeds: bool = false,

    pub fn validate(self: *const Settings) !void {
        for ([_]i32{ self.active_downloads, self.active_seeds, self.active_limit }) |limit|
            if (limit < unlimited) return error.InvalidQueueSettings;
        for ([_]i32{
            self.inactive_down_rate,
            self.inactive_up_rate,
            self.auto_manage_startup,
        }) |value| if (value < 0) return error.InvalidQueueSettings;
        for ([_]i32{
            self.share_ratio_limit,
            self.seed_time_ratio_limit,
            self.seed_time_limit,
        }) |limit| if (limit < unlimited) return error.InvalidQueueSettings;
    }
};

pub const auto_manage_interval_s_default: u32 = 30;
pub const auto_manage_interval_s_max: u32 = 86400;
const Range = @import("tuning_settings.zig").Range;

pub const Admission = struct {
    auto_manage_interval_s: u32 = auto_manage_interval_s_default,
    active_dht_limit: i32 = 88,
    active_tracker_limit: i32 = 1600,
    active_lsd_limit: i32 = 60,

    pub const ranges = .{
        .auto_manage_interval_s = Range{ .min = 1, .max = auto_manage_interval_s_max },
        .active_dht_limit = Range{ .min = unlimited, .max = std.math.maxInt(i32) },
        .active_tracker_limit = Range{ .min = unlimited, .max = std.math.maxInt(i32) },
        .active_lsd_limit = Range{ .min = unlimited, .max = std.math.maxInt(i32) },
    };

    pub fn interval_ms(self: *const Admission) i64 {
        return @as(i64, self.auto_manage_interval_s) * std.time.ms_per_s;
    }
};

pub const Announces = struct { dht: bool = true, tracker: bool = true, lsd: bool = true };

pub const AnnounceInput = struct {
    candidates: []const Candidate,
    decisions: []const Decision,
    order: []const Index,
    output: []Announces,
};

pub fn assign_announces(limits: *const Admission, input: AnnounceInput) void {
    std.debug.assert(input.output.len >= input.candidates.len);
    var dht_used: u32 = 0;
    var tracker_used: u32 = 0;
    var lsd_used: u32 = 0;
    for (input.order[0..input.candidates.len]) |index| {
        const candidate = input.candidates[index];
        const decision = input.decisions[index];
        const active = decision == .start or (candidate.running and decision != .stop);
        if (!candidate.auto_managed or !active) {
            input.output[index] = .{};
            continue;
        }
        input.output[index] = .{
            .dht = below(dht_used, limits.active_dht_limit),
            .tracker = below(tracker_used, limits.active_tracker_limit),
            .lsd = below(lsd_used, limits.active_lsd_limit),
        };
        dht_used += 1;
        tracker_used += 1;
        lsd_used += 1;
    }
}

pub const Candidate = struct {
    handle: u32,
    auto_managed: bool,
    running: bool,
    finished: bool,
    failed: bool = false,
    queue_position: i32 = -1,
    started_s: i64 = 0,
    download_rate_bytes_s: u32 = 0,
    upload_rate_bytes_s: u32 = 0,
    seed_limit_reached: bool = false,
    unchecked: bool = false,
};

pub const Decision = enum { keep, start, stop };

pub const Counts = struct {
    downloading: u32 = 0,
    seeding: u32 = 0,
    queued_downloads: u32 = 0,
    queued_seeds: u32 = 0,
};

pub const SeedProgress = struct {
    uploaded_bytes: u64,
    downloaded_bytes: u64,
    total_bytes: u64,
    active_time_s: i64,
    seeding_time_s: i64,
};

pub fn seed_limit_reached(settings: *const Settings, progress: SeedProgress) bool {
    if (settings.share_ratio_limit > 0) {
        const downloaded = @max(progress.downloaded_bytes, progress.total_bytes);
        const limit: u64 = @intCast(settings.share_ratio_limit);
        if (downloaded != 0 and
            @as(u128, progress.uploaded_bytes) * 100 >= @as(u128, downloaded) * limit)
            return true;
    }
    if (settings.seed_time_limit > 0 and progress.seeding_time_s >= settings.seed_time_limit)
        return true;
    if (settings.seed_time_ratio_limit > 0) {
        const seeding_time_s: i128 = progress.seeding_time_s;
        const download_time_s = @as(i128, progress.active_time_s) - seeding_time_s;
        if (download_time_s > 0 and seeding_time_s * 100 >=
            download_time_s * settings.seed_time_ratio_limit) return true;
    }
    return false;
}

pub fn is_slow(settings: *const Settings, candidate: Candidate, now_s: i64) bool {
    if (!settings.dont_count_slow_torrents or !candidate.running) return false;
    if (candidate.unchecked) return false;
    if (now_s - candidate.started_s < settings.auto_manage_startup) return false;
    if (candidate.finished)
        return candidate.upload_rate_bytes_s < @as(u32, @intCast(settings.inactive_up_rate));
    return candidate.download_rate_bytes_s < @as(u32, @intCast(settings.inactive_down_rate));
}

pub fn is_idle_seed(settings: *const Settings, candidate: Candidate) bool {
    if (!candidate.running or !candidate.finished or candidate.unchecked) return false;
    return candidate.upload_rate_bytes_s < @as(u32, @intCast(settings.inactive_up_rate));
}

pub fn plan(
    settings: *const Settings,
    candidates: []const Candidate,
    now_s: i64,
    decisions: []Decision,
) Counts {
    std.debug.assert(candidates.len <= entries_max);
    var order: [entries_max]Index = undefined;
    return plan_with_order(settings, .{
        .candidates = candidates,
        .decisions = decisions,
        .order = order[0..candidates.len],
    }, now_s);
}

pub const Plan = struct {
    candidates: []const Candidate,
    decisions: []Decision,
    order: []Index,
};

pub fn plan_with_order(settings: *const Settings, input: Plan, now_s: i64) Counts {
    const candidates = input.candidates;
    std.debug.assert(candidates.len <= entries_capacity_max);
    std.debug.assert(input.decisions.len >= candidates.len);
    std.debug.assert(input.order.len >= candidates.len);
    const decisions = input.decisions;
    const sorted = sort_order(.{
        .candidates = candidates,
        .settings = settings,
    }, input.order[0..candidates.len]);
    var counts: Counts = .{};
    var active_total: u32 = 0;
    for (sorted) |index| {
        const candidate = candidates[index];
        decisions[index] = .keep;
        if (!candidate.auto_managed) continue;
        if (candidate.failed) {
            decisions[index] = if (candidate.running) .stop else .keep;
            continue;
        }
        const limit = if (candidate.finished) settings.active_seeds else settings.active_downloads;
        const used = if (candidate.finished) counts.seeding else counts.downloading;
        const slow = is_slow(settings, candidate, now_s);
        const fits = slow or (below(used, limit) and below(active_total, settings.active_limit));
        if (fits) {
            decisions[index] = if (candidate.running) .keep else .start;
            if (slow) continue;
            active_total += 1;
            if (candidate.finished) counts.seeding += 1 else counts.downloading += 1;
        } else {
            decisions[index] = if (candidate.running) .stop else .keep;
            if (candidate.finished) counts.queued_seeds += 1 else counts.queued_downloads += 1;
        }
    }
    return counts;
}

fn below(used: u32, limit: i32) bool {
    if (limit == unlimited) return true;
    return used < @as(u32, @intCast(limit));
}

const Ranking = struct { candidates: []const Candidate, settings: *const Settings };
const SeedRank = enum(u8) { uploading, unchecked, idle, waiting };

fn seed_rank(settings: *const Settings, candidate: Candidate) SeedRank {
    if (candidate.unchecked) return .unchecked;
    if (!candidate.running) return .waiting;
    return if (is_idle_seed(settings, candidate)) .idle else .uploading;
}

fn sort_order(ranking: Ranking, order: []Index) []const Index {
    for (order, 0..) |*slot, index| slot.* = @intCast(index);
    std.mem.sort(Index, order, ranking, ranks_before);
    return order;
}

fn ranks_before(ranking: Ranking, left_index: Index, right_index: Index) bool {
    const left = ranking.candidates[left_index];
    const right = ranking.candidates[right_index];
    if (left.finished != right.finished)
        return left.finished == ranking.settings.auto_manage_prefer_seeds;
    if (!left.finished) {
        if (left.queue_position != right.queue_position)
            return position_key(left.queue_position) < position_key(right.queue_position);
        return left.handle < right.handle;
    }
    const left_spent = left.seed_limit_reached and !left.unchecked;
    const right_spent = right.seed_limit_reached and !right.unchecked;
    if (left_spent != right_spent) return right_spent;
    const left_rank = @backingInt(seed_rank(ranking.settings, left));
    const right_rank = @backingInt(seed_rank(ranking.settings, right));
    if (left_rank != right_rank) return left_rank < right_rank;
    if (left.running != right.running) return left.running;
    return left.handle < right.handle;
}

fn position_key(position: i32) i64 {
    return if (position < 0) std.math.maxInt(i64) else position;
}

pub const Move = enum { up, down, top, bottom };

pub const Order = struct {
    handles_inline: [entries_max]u32 = undefined,
    handles_attached: []u32 = &.{},
    len: u32 = 0,

    pub fn attach(self: *Order, buffer: []u32) void {
        std.debug.assert(self.len == 0 and buffer.len <= entries_capacity_max);
        self.handles_attached = buffer;
    }

    fn storage(self: *Order) []u32 {
        if (self.handles_attached.len != 0) return self.handles_attached;
        return &self.handles_inline;
    }

    pub fn handles(self: *const Order) []const u32 {
        const all: []const u32 = if (self.handles_attached.len != 0)
            self.handles_attached
        else
            &self.handles_inline;
        return all[0..self.len];
    }

    pub fn position(self: *const Order, handle: u32) ?u32 {
        const index = std.mem.indexOfScalar(u32, self.handles(), handle) orelse return null;
        return @intCast(index);
    }

    pub fn append(self: *Order, handle: u32) !void {
        std.debug.assert(handle != 0);
        if (self.position(handle) != null) return;
        const all = self.storage();
        if (self.len == all.len) return error.QueueFull;
        all[self.len] = handle;
        self.len += 1;
    }

    pub fn remove(self: *Order, handle: u32) bool {
        const index = self.position(handle) orelse return false;
        const all = self.storage();
        std.mem.copyForwards(u32, all[index .. self.len - 1], all[index + 1 .. self.len]);
        self.len -= 1;
        return true;
    }

    pub fn move(self: *Order, handle: u32, direction: Move) !bool {
        const index = self.position(handle) orelse return error.TorrentNotQueued;
        const all = self.storage();
        const target: u32 = switch (direction) {
            .up => if (index == 0) 0 else index - 1,
            .down => @min(index + 1, self.len - 1),
            .top => 0,
            .bottom => self.len - 1,
        };
        if (target == index) return false;
        if (target < index) {
            const shifted = all[target..index];
            std.mem.copyBackwards(u32, all[target + 1 .. index + 1], shifted);
        } else {
            const shifted = all[index + 1 .. target + 1];
            std.mem.copyForwards(u32, all[index..target], shifted);
        }
        all[target] = handle;
        return true;
    }
};

fn test_download(handle: u32, running: bool, position: i32) Candidate {
    return .{
        .handle = handle,
        .auto_managed = true,
        .running = running,
        .finished = false,
        .queue_position = position,
    };
}

fn test_seed(handle: u32, running: bool, seed_limit_reached_before: bool) Candidate {
    return .{
        .handle = handle,
        .auto_managed = true,
        .running = running,
        .finished = true,
        .seed_limit_reached = seed_limit_reached_before,
    };
}

test "queue: auto-managed downloads start in queue order and excess are stopped" {
    const settings: Settings = .{ .active_downloads = 2, .active_seeds = 1, .active_limit = 3 };
    const candidates = [_]Candidate{
        test_download(1, true, 2),
        test_download(2, false, 0),
        test_download(3, false, 1),
        .{ .handle = 4, .auto_managed = false, .running = true, .finished = false },
        .{ .handle = 5, .auto_managed = true, .running = true, .finished = true },
        .{ .handle = 6, .auto_managed = true, .running = false, .finished = true },
    };
    var decisions: [candidates.len]Decision = undefined;
    const counts = plan(&settings, &candidates, 0, &decisions);
    const expected = [_]Decision{ .stop, .start, .start, .keep, .keep, .keep };
    try std.testing.expectEqualSlices(Decision, &expected, &decisions);
    try std.testing.expectEqual(@as(u32, 2), counts.downloading);
    try std.testing.expectEqual(@as(u32, 1), counts.seeding);
    try std.testing.expectEqual(@as(u32, 1), counts.queued_downloads);
    try std.testing.expectEqual(@as(u32, 1), counts.queued_seeds);
}

test "queue: a seed that was never checked passes idle seeds but not one that uploads" {
    const settings: Settings = .{
        .active_seeds = 2,
        .dont_count_slow_torrents = false,
    };
    var candidates = [_]Candidate{
        test_seed(1, true, false),
        test_seed(2, true, false),
        test_seed(3, false, false),
        test_seed(4, false, false),
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep, .keep, .keep }, &decisions);
    candidates[2].unchecked = true;
    candidates[3].unchecked = true;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .stop, .stop, .start, .start }, &decisions);
    candidates[1].upload_rate_bytes_s = 4096;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .stop, .keep, .start, .keep }, &decisions);
}

test "queue: a seed that was never checked goes first although it reached its limit" {
    const settings: Settings = .{ .active_seeds = 1, .dont_count_slow_torrents = false };
    var candidates = [_]Candidate{ test_seed(1, true, false), test_seed(2, false, true) };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep }, &decisions);
    candidates[1].unchecked = true;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .stop, .start }, &decisions);
}

test "queue: a running check is neither slow nor idle" {
    const settings: Settings = .{ .active_seeds = 1, .auto_manage_startup = 60 };
    var candidate = test_seed(1, true, false);
    try std.testing.expect(is_slow(&settings, candidate, 61));
    try std.testing.expect(is_idle_seed(&settings, candidate));
    candidate.unchecked = true;
    try std.testing.expect(!is_slow(&settings, candidate, 61));
    try std.testing.expect(!is_idle_seed(&settings, candidate));
}

test "queue: active_limit caps downloads and seeds together and -1 is unlimited" {
    var settings: Settings = .{
        .active_downloads = unlimited,
        .active_seeds = unlimited,
        .active_limit = 2,
    };
    const candidates = [_]Candidate{
        test_download(1, false, 0),
        test_download(2, false, 1),
        .{ .handle = 3, .auto_managed = true, .running = false, .finished = true },
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .start, .start, .keep }, &decisions);
    settings.active_limit = unlimited;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .start, .start, .start }, &decisions);
}

test "queue: auto_manage_prefer_seeds gives seeds the shared active slots first" {
    var settings: Settings = .{
        .active_downloads = unlimited,
        .active_seeds = unlimited,
        .active_limit = 1,
    };
    const candidates = [_]Candidate{
        test_download(1, false, 0),
        .{ .handle = 2, .auto_managed = true, .running = false, .finished = true },
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .start, .keep }, &decisions);
    settings.auto_manage_prefer_seeds = true;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .start }, &decisions);
}

test "queue: slow torrents do not consume slots once startup grace expires" {
    const settings: Settings = .{ .active_downloads = 1, .auto_manage_startup = 60 };
    var candidates = [_]Candidate{
        test_download(1, true, 0),
        test_download(2, false, 1),
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 30, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep }, &decisions);
    _ = plan(&settings, &candidates, 61, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .start }, &decisions);
    candidates[0].download_rate_bytes_s = 4096;
    _ = plan(&settings, &candidates, 61, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep }, &decisions);
    var strict = settings;
    strict.dont_count_slow_torrents = false;
    candidates[0].download_rate_bytes_s = 0;
    _ = plan(&strict, &candidates, 61, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep }, &decisions);
}

test "queue: seed limits use libtorrent ratio and time semantics" {
    const settings: Settings = .{};
    try std.testing.expect(!seed_limit_reached(&settings, .{
        .uploaded_bytes = 199,
        .downloaded_bytes = 0,
        .total_bytes = 100,
        .active_time_s = 10,
        .seeding_time_s = 0,
    }));
    try std.testing.expect(seed_limit_reached(&settings, .{
        .uploaded_bytes = 200,
        .downloaded_bytes = 50,
        .total_bytes = 100,
        .active_time_s = 10,
        .seeding_time_s = 0,
    }));
    try std.testing.expect(seed_limit_reached(&settings, .{
        .uploaded_bytes = 0,
        .downloaded_bytes = 100,
        .total_bytes = 100,
        .active_time_s = 800,
        .seeding_time_s = 700,
    }));
    try std.testing.expect(seed_limit_reached(&settings, .{
        .uploaded_bytes = 0,
        .downloaded_bytes = 100,
        .total_bytes = 100,
        .active_time_s = 24 * 60 * 60,
        .seeding_time_s = 24 * 60 * 60,
    }));
    const disabled: Settings = .{
        .share_ratio_limit = -1,
        .seed_time_ratio_limit = -1,
        .seed_time_limit = -1,
    };
    try std.testing.expect(!seed_limit_reached(&disabled, .{
        .uploaded_bytes = std.math.maxInt(u64),
        .downloaded_bytes = 1,
        .total_bytes = 1,
        .active_time_s = std.math.maxInt(i32),
        .seeding_time_s = std.math.maxInt(i32) - 1,
    }));
    const candidates = [_]Candidate{
        .{
            .handle = 1,
            .auto_managed = true,
            .running = true,
            .finished = true,
            .seed_limit_reached = true,
        },
        .{ .handle = 2, .auto_managed = true, .running = true, .finished = false, .failed = true },
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .stop }, &decisions);
    const negative_seeds: Settings = .{ .active_seeds = -2 };
    try std.testing.expectError(error.InvalidQueueSettings, negative_seeds.validate());
    const negative_rate: Settings = .{ .inactive_up_rate = -1 };
    try std.testing.expectError(error.InvalidQueueSettings, negative_rate.validate());
}

test "queue: a seed past its limits keeps a free slot and yields it to a seed below them" {
    var settings: Settings = .{ .active_seeds = 2, .dont_count_slow_torrents = false };
    var candidates = [_]Candidate{
        test_seed(1, true, true),
        test_seed(2, true, false),
        test_seed(3, false, false),
    };
    var decisions: [candidates.len]Decision = undefined;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .stop, .keep, .start }, &decisions);
    settings.active_seeds = 3;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep, .start }, &decisions);
    candidates[0].running = false;
    _ = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .start, .keep, .start }, &decisions);
    settings.active_seeds = 1;
    candidates = .{
        test_seed(1, false, true),
        test_seed(2, true, true),
        test_seed(3, false, true),
    };
    const counts = plan(&settings, &candidates, 0, &decisions);
    try std.testing.expectEqualSlices(Decision, &.{ .keep, .keep, .keep }, &decisions);
    try std.testing.expectEqual(@as(u32, 1), counts.seeding);
    try std.testing.expectEqual(@as(u32, 2), counts.queued_seeds);
}

test "queue: seed limits stay defined for extreme resumed time totals" {
    const settings: Settings = .{ .share_ratio_limit = -1, .seed_time_limit = -1 };
    try std.testing.expect(!seed_limit_reached(&settings, .{
        .uploaded_bytes = 0,
        .downloaded_bytes = 1,
        .total_bytes = 1,
        .active_time_s = std.math.maxInt(i64),
        .seeding_time_s = 0,
    }));
    try std.testing.expect(!seed_limit_reached(&settings, .{
        .uploaded_bytes = 0,
        .downloaded_bytes = 1,
        .total_bytes = 1,
        .active_time_s = std.math.maxInt(i64),
        .seeding_time_s = std.math.minInt(i64),
    }));
    try std.testing.expect(seed_limit_reached(&settings, .{
        .uploaded_bytes = 0,
        .downloaded_bytes = 1,
        .total_bytes = 1,
        .active_time_s = std.math.maxInt(i64),
        .seeding_time_s = std.math.maxInt(i64) - 1,
    }));
}

test "queue: order moves up down top and bottom and rejects unknown handles" {
    var order: Order = .{};
    for (1..5) |handle| try order.append(@intCast(handle));
    try order.append(2);
    try std.testing.expectEqual(@as(u8, 4), order.len);
    try std.testing.expect(try order.move(3, .top));
    try std.testing.expectEqualSlices(u32, &.{ 3, 1, 2, 4 }, order.handles());
    try std.testing.expect(try order.move(3, .bottom));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 4, 3 }, order.handles());
    try std.testing.expect(try order.move(4, .down));
    try std.testing.expect(!try order.move(4, .down));
    try std.testing.expect(try order.move(2, .up));
    try std.testing.expect(!try order.move(2, .up));
    try std.testing.expectEqualSlices(u32, &.{ 2, 1, 3, 4 }, order.handles());
    try std.testing.expect(order.remove(1));
    try std.testing.expect(!order.remove(1));
    try std.testing.expectEqual(@as(?u32, 1), order.position(3));
    try std.testing.expectError(error.TorrentNotQueued, order.move(9, .up));
    for (5..5 + entries_max - 3) |handle| try order.append(@intCast(handle));
    try std.testing.expectError(error.QueueFull, order.append(99));
}

test "queue: active dht tracker and lsd limits admit announces in queue order" {
    const candidates = [_]Candidate{
        .{ .handle = 1, .auto_managed = true, .running = true, .finished = false },
        .{ .handle = 2, .auto_managed = true, .running = true, .finished = false },
        .{ .handle = 3, .auto_managed = false, .running = true, .finished = false },
        .{ .handle = 4, .auto_managed = true, .running = false, .finished = false },
    };
    const decisions = [_]Decision{ .keep, .keep, .keep, .start };
    const order = [_]Index{ 3, 0, 1, 2 };
    var output: [4]Announces = undefined;
    assign_announces(&.{
        .active_dht_limit = 1,
        .active_tracker_limit = unlimited,
        .active_lsd_limit = 0,
    }, .{ .candidates = &candidates, .decisions = &decisions, .order = &order, .output = &output });
    try std.testing.expect(output[3].dht and output[3].tracker and !output[3].lsd);
    try std.testing.expect(!output[0].dht and output[0].tracker);
    try std.testing.expect(!output[1].dht and !output[1].lsd);
    try std.testing.expect(output[2].dht and output[2].lsd);
    const admission: Admission = .{ .auto_manage_interval_s = 2 };
    try std.testing.expectEqual(@as(i64, 2000), admission.interval_ms());
}
