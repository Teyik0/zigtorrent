const std = @import("std");
const abi = @import("native_metadata.zig");

comptime {
    _ = @import("engine.zig");
}

const token_reserved = std.math.maxInt(u32);
const generation_max = token_reserved - 1;

fn generation_next(generation: u32) u32 {
    return if (generation >= generation_max) 1 else generation + 1;
}

const State = struct {
    owner: std.atomic.Value(u32) = .init(0),
    generation: u32 = 0,
    status: u32 = 1,
    local_error: []const u8 = "",

    fn begin(self: *State, source: ?[*]const u8, length: usize) u32 {
        if (self.owner.cmpxchgStrong(0, token_reserved, .acquire, .monotonic) != null) return 0;
        self.generation = generation_next(self.generation);
        const lease = self.generation;
        self.local_error = "";
        self.status = 1;
        if (length > abi.source_bytes_max) {
            _ = abi.inspect(abi.source_bytes_max + 1);
        } else if (length != 0 and source == null) {
            _ = abi.inspect(abi.source_bytes_max + 1);
            self.local_error = "InvalidInput";
        } else {
            if (length != 0) @memcpy(abi.input[0..length], source.?[0..length]);
            self.status = abi.inspect(@intCast(length));
        }
        self.owner.store(lease, .release);
        return lease;
    }

    fn valid(self: *const State, lease: u32) bool {
        return lease != 0 and lease != token_reserved and self.owner.load(.acquire) == lease;
    }

    fn release(self: *State, lease: u32) u32 {
        if (lease == 0 or lease == token_reserved) return 2;
        return if (self.owner.cmpxchgStrong(lease, 0, .release, .monotonic) == null) 0 else 2;
    }

    fn error_bytes(self: *const State) []const u8 {
        return if (self.local_error.len != 0) self.local_error else abi.error_name();
    }
};

var state: State = .{};

pub export fn zt_inspect_begin(source: ?[*]const u8, length: usize) callconv(.c) u32 {
    return state.begin(source, length);
}

pub export fn zt_inspect_empty() callconv(.c) u32 {
    return state.begin(null, 0);
}

pub export fn zt_inspect_status(lease: u32) callconv(.c) u32 {
    return if (state.valid(lease)) state.status else 2;
}

pub export fn zt_result_ptr(lease: u32) callconv(.c) usize {
    if (!state.valid(lease) or state.status != 0) return 0;
    const bytes = abi.result();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

pub export fn zt_result_len(lease: u32) callconv(.c) u32 {
    if (!state.valid(lease) or state.status != 0) return 0;
    return @intCast(abi.result().len);
}

pub export fn zt_error_ptr(lease: u32) callconv(.c) usize {
    if (!state.valid(lease)) return 0;
    const bytes = state.error_bytes();
    return if (bytes.len == 0) 0 else @intFromPtr(bytes.ptr);
}

pub export fn zt_error_len(lease: u32) callconv(.c) u32 {
    if (!state.valid(lease)) return 0;
    return @intCast(state.error_bytes().len);
}

pub export fn zt_release(lease: u32) callconv(.c) u32 {
    return state.release(lease);
}

test "native ABI: leases hold failures and stale releases cannot unlock newer calls" {
    var isolated: State = .{};
    const first = isolated.begin(null, 0);
    try std.testing.expect(first != 0);
    try std.testing.expect(isolated.valid(first));
    try std.testing.expectEqual(@as(u32, 1), isolated.status);
    try std.testing.expectEqual(@as(u32, 0), isolated.begin(null, 0));
    try std.testing.expectEqual(@as(u32, 0), isolated.release(first));
    const second = isolated.begin(null, 0);
    try std.testing.expect(second != first);
    try std.testing.expectEqual(@as(u32, 2), isolated.release(first));
    try std.testing.expect(isolated.valid(second));
    try std.testing.expectEqual(@as(u32, 0), isolated.release(second));
    try std.testing.expectEqual(@as(u32, 2), isolated.release(second));
}

test "native ABI: invalid pointers and lengths fail without exposing previous output" {
    const source = "d8:announce1:x4:infod6:lengthi1e4:name1:x12:piece lengthi4e" ++
        "6:pieces20:01234567890123456789ee";
    const first = zt_inspect_begin(source.ptr, source.len);
    try std.testing.expect(first != 0);
    try std.testing.expectEqual(@as(u32, 0), zt_inspect_status(first));
    try std.testing.expect(zt_result_ptr(first) != 0 and zt_result_len(first) >= 68);
    try std.testing.expectEqual(@as(u32, 0), zt_release(first));
    const invalid = zt_inspect_begin(null, 1);
    try std.testing.expect(invalid != 0);
    try std.testing.expectEqual(@as(u32, 1), zt_inspect_status(invalid));
    try std.testing.expectEqualStrings("InvalidInput", state.error_bytes());
    try std.testing.expectEqual(@as(usize, 0), zt_result_ptr(invalid));
    try std.testing.expectEqual(@as(u32, 0), zt_result_len(invalid));
    try std.testing.expectEqual(@as(u32, 0), zt_release(invalid));
    const oversized = zt_inspect_begin(null, abi.source_bytes_max + 1);
    try std.testing.expect(oversized != 0);
    try std.testing.expectEqualStrings("InputTooLarge", state.error_bytes());
    try std.testing.expectEqual(@as(u32, 0), zt_release(oversized));
    try std.testing.expectEqual(@as(u32, 2), zt_inspect_status(oversized));
    try std.testing.expectEqual(@as(usize, 0), zt_error_ptr(oversized));
    try std.testing.expectEqual(@as(u32, 0), zt_error_len(oversized));
}

test "native ABI: generation exhaustion wraps without reusing a held token" {
    var isolated = State{ .generation = generation_max - 1 };
    const last = isolated.begin(null, 0);
    try std.testing.expectEqual(@as(u32, generation_max), last);
    try std.testing.expectEqual(@as(u32, 0), isolated.begin(null, 0));
    try std.testing.expect(isolated.valid(last));
    try std.testing.expectEqual(@as(u32, 0), isolated.release(last));
    const wrapped = isolated.begin(null, 0);
    try std.testing.expectEqual(@as(u32, 1), wrapped);
    try std.testing.expect(wrapped != last and wrapped != token_reserved);
    try std.testing.expect(!isolated.valid(last));
    try std.testing.expectEqual(@as(u32, 2), isolated.release(last));
    try std.testing.expect(isolated.valid(wrapped));
    try std.testing.expectEqual(@as(u32, 0), isolated.release(wrapped));
}
