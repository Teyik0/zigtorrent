const std = @import("std");
const wire = @import("message.zig");

pub const uploads_max = 8;
pub const allowed_count_max = 32;
pub const generated_count_max = 10;
const digest_count_max = 4096;

pub const Error = error{
    AllowedFastFull,
    InvalidFastSet,
    FastSetExhausted,
};

pub const Set = struct {
    pieces: [allowed_count_max]u32 = undefined,
    count: u8 = 0,

    pub fn contains(self: *const Set, piece_index: u32) bool {
        return std.mem.indexOfScalar(u32, self.pieces[0..self.count], piece_index) != null;
    }

    pub fn add(self: *Set, piece_index: u32) Error!void {
        if (self.contains(piece_index)) return;
        if (self.count == self.pieces.len) return error.AllowedFastFull;
        self.pieces[self.count] = piece_index;
        self.count += 1;
    }
};

pub const GenerateOptions = struct {
    ipv4: [4]u8,
    info_hash: [20]u8,
    piece_count: u32,
    count: u8 = generated_count_max,
};

pub fn generate(options: GenerateOptions, output: []u32) Error![]const u32 {
    if (options.count > generated_count_max or options.count > options.piece_count or
        output.len < options.count) return error.InvalidFastSet;
    if (options.count == 0) return output[0..0];
    var seed: [24]u8 = undefined;
    @memcpy(seed[0..4], &options.ipv4);
    seed[3] = 0;
    @memcpy(seed[4..], &options.info_hash);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(&seed, &digest, .{});
    var count: usize = 0;
    for (0..digest_count_max) |_| {
        for (0..5) |index| {
            const value = std.mem.readInt(u32, digest[index * 4 ..][0..4], .big);
            const piece_index = value % options.piece_count;
            if (std.mem.indexOfScalar(u32, output[0..count], piece_index) != null) continue;
            output[count] = piece_index;
            count += 1;
            if (count == options.count) return output[0..count];
        }
        var next_digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(&digest, &next_digest, .{});
        digest = next_digest;
    }
    return error.FastSetExhausted;
}

pub fn is_fast(message: wire.Message) bool {
    return switch (message) {
        .suggest_piece, .have_all, .have_none, .reject_request, .allowed_fast => true,
        else => false,
    };
}

test "fast extension: official allowed set vectors and shared IPv4 prefix" {
    var output: [10]u32 = undefined;
    const expected = [_]u32{ 1059, 431, 808, 1217, 287, 376, 1188, 353, 508 };
    for ([_]u8{ 0, 1, 200, 255 }) |last_octet| {
        const actual = try generate(.{
            .ipv4 = .{ 80, 4, 4, last_octet },
            .info_hash = @splat(0xaa),
            .piece_count = 1313,
            .count = 9,
        }, &output);
        try std.testing.expectEqualSlices(u32, &expected, actual);
        const shorter = try generate(.{
            .ipv4 = .{ 80, 4, 4, last_octet },
            .info_hash = @splat(0xaa),
            .piece_count = 1313,
            .count = 7,
        }, &output);
        try std.testing.expectEqualSlices(u32, expected[0..7], shorter);
    }
}

test "fast extension: generated sets reject impossible and oversized work" {
    var output: [10]u32 = undefined;
    var options = GenerateOptions{
        .ipv4 = .{ 127, 0, 0, 1 },
        .info_hash = @splat(0),
        .piece_count = 0,
    };
    try std.testing.expectError(error.InvalidFastSet, generate(options, &output));
    options.count = 0;
    try std.testing.expectEqual(@as(usize, 0), (try generate(options, &output)).len);
    options.piece_count = 100;
    options.count = 11;
    try std.testing.expectError(error.InvalidFastSet, generate(options, &output));
    options.count = 10;
    try std.testing.expectError(error.InvalidFastSet, generate(options, output[0..9]));
    for (1..11) |count| {
        options.piece_count = @intCast(count);
        options.count = @intCast(count);
        const actual = try generate(options, &output);
        for (0..count) |index| {
            try std.testing.expect(std.mem.indexOfScalar(u32, actual, @intCast(index)) != null);
        }
    }
}

test "fast extension: remote allowed set is bounded and duplicate idempotent" {
    var set: Set = .{};
    for (0..allowed_count_max) |index| try set.add(@intCast(index));
    try set.add(0);
    try std.testing.expectEqual(@as(u8, allowed_count_max), set.count);
    try std.testing.expectError(error.AllowedFastFull, set.add(allowed_count_max));
    try std.testing.expect(!set.contains(allowed_count_max));
}

pub const Upload = struct {
    request: wire.Request,
    reject: bool,
};

pub const UploadError = wire.Error || error{
    DuplicateUpload,
    UploadsFull,
    UnexpectedUploadResponse,
    UploadRequiresReject,
};

pub const UploadLedger = struct {
    slots: []?Upload,
    allowed: Set = .{},

    pub fn init(slots: []?Upload) UploadLedger {
        @memset(slots, null);
        return .{ .slots = slots };
    }

    pub fn request(
        self: *UploadLedger,
        layout: wire.Layout,
        value: wire.Request,
        can_serve: bool,
    ) UploadError!void {
        _ = try wire.validated_length(.{ .request = value }, layout);
        var free: ?usize = null;
        for (self.slots, 0..) |slot, index| {
            if (slot) |entry| {
                if (equal(entry.request, value)) return error.DuplicateUpload;
            } else if (free == null) free = index;
        }
        const index = free orelse return error.UploadsFull;
        self.slots[index] = .{ .request = value, .reject = !can_serve };
    }

    pub fn cancel(self: *UploadLedger, value: wire.Request) void {
        for (self.slots) |*slot| {
            if (slot.*) |*entry| {
                if (equal(entry.request, value)) entry.reject = true;
            }
        }
    }

    pub fn choke(self: *UploadLedger) void {
        for (self.slots) |*slot| {
            if (slot.*) |*entry| {
                if (!self.allowed.contains(entry.request.piece_index)) entry.reject = true;
            }
        }
    }

    pub fn next_reject(self: *const UploadLedger) ?wire.Request {
        for (self.slots) |slot| {
            if (slot) |entry| if (entry.reject) return entry.request;
        }
        return null;
    }

    pub fn validate_response(
        self: *const UploadLedger,
        value: wire.Request,
        is_piece: bool,
    ) UploadError!void {
        for (self.slots) |slot| {
            if (slot) |entry| {
                if (!equal(entry.request, value)) continue;
                if (is_piece and entry.reject) return error.UploadRequiresReject;
                return;
            }
        }
        return error.UnexpectedUploadResponse;
    }

    pub fn complete(self: *UploadLedger, value: wire.Request, is_piece: bool) UploadError!void {
        try self.validate_response(value, is_piece);
        for (self.slots) |*slot| {
            if (slot.*) |entry| {
                if (equal(entry.request, value)) {
                    slot.* = null;
                    return;
                }
            }
        }
    }

    fn equal(a: wire.Request, b: wire.Request) bool {
        return a.piece_index == b.piece_index and a.begin_bytes == b.begin_bytes and
            a.length_bytes == b.length_bytes;
    }
};

test "fast upload ledger preserves obligations through choke cancel and send failure" {
    const layout: wire.Layout = .{
        .piece_count = 3,
        .piece_length_bytes = 8,
        .last_piece_length_bytes = 3,
    };
    const a: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 8 };
    const b: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 8 };
    const c: wire.Request = .{ .piece_index = 2, .begin_bytes = 0, .length_bytes = 3 };
    var slots: [2]?Upload = undefined;
    var ledger = UploadLedger.init(&slots);
    try ledger.allowed.add(1);
    try ledger.request(layout, a, true);
    try ledger.request(layout, b, true);
    try std.testing.expectError(error.DuplicateUpload, ledger.request(layout, a, true));
    try std.testing.expectError(error.UploadsFull, ledger.request(layout, c, true));
    ledger.choke();
    try std.testing.expectEqual(a, ledger.next_reject().?);
    try std.testing.expectError(error.UploadRequiresReject, ledger.validate_response(a, true));
    try ledger.validate_response(a, false);
    try std.testing.expectEqual(a, ledger.next_reject().?);
    try ledger.complete(a, false);
    try std.testing.expectError(error.UnexpectedUploadResponse, ledger.complete(a, false));
    try ledger.validate_response(b, true);
    ledger.cancel(b);
    ledger.cancel(b);
    ledger.cancel(a);
    try std.testing.expectError(error.UploadRequiresReject, ledger.complete(b, true));
    try ledger.complete(b, false);
    try std.testing.expectEqual(null, ledger.next_reject());
    try ledger.request(layout, c, false);
    try std.testing.expectEqual(c, ledger.next_reject().?);
    try ledger.complete(c, false);
    var invalid = c;
    invalid.length_bytes = 4;
    try std.testing.expectError(error.InvalidBlockRange, ledger.request(layout, invalid, true));
}
