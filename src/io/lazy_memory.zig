const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const in_place = @import("in_place.zig");

pub fn alloc(allocator: Allocator, comptime T: type, count: usize) Allocator.Error![]T {
    return alloc_aligned(allocator, T, .of(T), count);
}

pub fn alloc_aligned(
    allocator: Allocator,
    comptime T: type,
    comptime alignment: std.mem.Alignment,
    count: usize,
) Allocator.Error![]align(alignment.toByteUnits()) T {
    comptime std.debug.assert(@sizeOf(T) != 0);
    comptime std.debug.assert(alignment.compare(.gte, .of(T)));
    if (count == 0) return &.{};
    const bytes = std.math.mul(usize, @sizeOf(T), count) catch return error.OutOfMemory;
    const pointer = if (zeroed(allocator))
        map_uncharged(bytes, alignment) orelse return error.OutOfMemory
    else
        allocator.rawAlloc(bytes, alignment, @returnAddress()) orelse return error.OutOfMemory;
    const typed: [*]align(alignment.toByteUnits()) T = @ptrCast(@alignCast(pointer));
    return typed[0..count];
}

pub fn reserve(allocator: Allocator, comptime T: type, count: usize) Allocator.Error![]T {
    return reserve_aligned(allocator, T, .of(T), count);
}

pub fn reserve_aligned(
    allocator: Allocator,
    comptime T: type,
    comptime alignment: std.mem.Alignment,
    count: usize,
) Allocator.Error![]align(alignment.toByteUnits()) T {
    if (comptime builtin.os.tag != .windows) return alloc_aligned(allocator, T, alignment, count);
    comptime std.debug.assert(alignment.toByteUnits() <= windows_reserve_alignment);
    if (!zeroed(allocator) or count == 0) return alloc_aligned(allocator, T, alignment, count);
    const bytes = std.math.mul(usize, @sizeOf(T), count) catch return error.OutOfMemory;
    var base: ?*anyopaque = null;
    var size: std.os.windows.SIZE_T = bytes;
    const status = std.os.windows.ntdll.NtAllocateVirtualMemory(
        std.os.windows.GetCurrentProcess(),
        @ptrCast(&base),
        0,
        &size,
        .{ .RESERVE = true },
        .{ .READWRITE = true },
    );
    if (status != .SUCCESS) return error.OutOfMemory;
    const typed: [*]align(alignment.toByteUnits()) T = @ptrCast(@alignCast(base.?));
    return typed[0..count];
}

pub fn commit(slice: anytype) Allocator.Error!void {
    if (comptime builtin.os.tag != .windows) return;
    const bytes = std.mem.sliceAsBytes(slice);
    if (bytes.len == 0) return;
    const page = std.heap.pageSize();
    const start = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr), page);
    const end = std.mem.alignForward(usize, @intFromPtr(bytes.ptr) + bytes.len, page);
    var base: ?*anyopaque = @ptrFromInt(start);
    var size: std.os.windows.SIZE_T = end - start;
    const status = std.os.windows.ntdll.NtAllocateVirtualMemory(
        std.os.windows.GetCurrentProcess(),
        @ptrCast(&base),
        0,
        &size,
        .{ .COMMIT = true },
        .{ .READWRITE = true },
    );
    if (status != .SUCCESS) return error.OutOfMemory;
}

const windows_reserve_alignment = 64 * 1024;

fn map_uncharged(bytes: usize, alignment: std.mem.Alignment) ?[*]u8 {
    if (comptime builtin.os.tag != .linux) {
        return std.heap.page_allocator.rawAlloc(bytes, alignment, @returnAddress());
    }
    const page = std.heap.pageSize();
    const slack = alignment.toByteUnits() -| page;
    if (bytes > std.math.maxInt(usize) - page - slack) return null;
    const length = std.mem.alignForward(usize, bytes, page);
    const mapped = std.posix.mmap(
        null,
        length + slack,
        .{ .READ = true, .WRITE = true },
        .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true },
        -1,
        0,
    ) catch return null;
    const head = alignment.forward(@intFromPtr(mapped.ptr)) - @intFromPtr(mapped.ptr);
    if (head != 0) std.posix.munmap(mapped[0..head]);
    if (slack != head) std.posix.munmap(@alignCast(mapped[head + length ..]));
    return mapped.ptr + head;
}

pub fn free(allocator: Allocator, slice: anytype) void {
    if (slice.len == 0) return;
    const alignment: std.mem.Alignment = .fromByteUnits(std.meta.alignment(@TypeOf(slice)));
    allocator.rawFree(@constCast(std.mem.sliceAsBytes(slice)), alignment, @returnAddress());
}

pub fn zeroed(allocator: Allocator) bool {
    return allocator.vtable == std.heap.page_allocator.vtable;
}

pub fn alloc_zeroed(allocator: Allocator, comptime T: type, count: usize) Allocator.Error![]T {
    const slice = try alloc(allocator, T, count);
    if (!zeroed(allocator)) @memset(std.mem.sliceAsBytes(slice), 0);
    return slice;
}

pub fn assign_defaults(allocator: Allocator, comptime T: type, target: *T) void {
    if (zeroed(allocator)) return in_place.assign_defaults_zeroed(T, target);
    in_place.assign_defaults(T, target);
}

pub fn reset_defaults(comptime T: type, target: *T) void {
    discard(std.mem.asBytes(target));
    in_place.assign_defaults_zeroed(T, target);
}

pub fn discard(slice: anytype) void {
    const bytes = @constCast(std.mem.sliceAsBytes(slice));
    if (bytes.len == 0) return;
    const page = std.heap.pageSize();
    const start = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), page);
    const end = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr) + bytes.len, page);
    if (end <= start or !unmap_pages(start, end - start)) return clear_pages(bytes);
    clear_pages(bytes[0 .. start - @intFromPtr(bytes.ptr)]);
    clear_pages(bytes[end - @intFromPtr(bytes.ptr) ..]);
}

pub fn decommit(slice: anytype) void {
    if (comptime builtin.os.tag != .windows) return discard(slice);
    const bytes = @constCast(std.mem.sliceAsBytes(slice));
    if (bytes.len == 0) return;
    const page = std.heap.pageSize();
    const start = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), page);
    const end = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr) + bytes.len, page);
    if (end <= start or !decommit_pages(start, end - start)) return clear_pages(bytes);
    clear_pages(bytes[0 .. start - @intFromPtr(bytes.ptr)]);
    clear_pages(bytes[end - @intFromPtr(bytes.ptr) ..]);
}

pub const Region = struct {
    bytes: []u8,
    base_len: usize = whole,

    pub const whole = std.math.maxInt(usize);

    pub fn commit_base(self: Region) Allocator.Error!void {
        if (self.base_len != whole) try commit(self.bytes[0..self.base_len]);
    }

    pub fn claim(self: Region, part: []u8) Allocator.Error!void {
        if (self.offset_of(part) + part.len > self.base_len) try commit(part);
    }

    pub fn claim_sparing(self: Region, part: []u8, spare_len: usize) Allocator.Error!void {
        if (comptime builtin.os.tag != .windows) return;
        if (part.len == 0) return;
        if (self.offset_of(part) < self.base_len) return self.claim(part);
        const pages = std.heap.page_allocator;
        const spare = pages.rawAlloc(spare_len, .@"1", @returnAddress()) orelse
            return error.OutOfMemory;
        defer pages.rawFree(spare[0..spare_len], .@"1", @returnAddress());
        try commit(part);
    }

    pub fn empty(self: Region, part: []u8) void {
        const base_len = @min(self.base_len -| self.offset_of(part), part.len);
        discard(part[0..base_len]);
        decommit(part[base_len..]);
    }

    fn offset_of(self: Region, part: []const u8) usize {
        std.debug.assert(@intFromPtr(part.ptr) >= @intFromPtr(self.bytes.ptr));
        return @intFromPtr(part.ptr) - @intFromPtr(self.bytes.ptr);
    }
};

fn clear_pages(bytes: []u8) void {
    const page = std.heap.pageSize();
    var cursor: usize = 0;
    while (cursor < bytes.len) {
        const address = @intFromPtr(bytes.ptr) + cursor;
        const page_end = std.mem.alignBackward(usize, address, page) + page;
        const length = @min(bytes.len - cursor, page_end - address);
        if (page_touched(address)) @memset(bytes[cursor..][0..length], 0);
        cursor += length;
    }
}

fn page_touched(address: usize) bool {
    if (comptime !builtin.os.tag.isDarwin()) return true;
    const page = std.heap.pageSize();
    const base: *align(std.heap.page_size_min) anyopaque =
        @ptrFromInt(std.mem.alignBackward(usize, address, page));
    var state: [1]u8 = undefined;
    if (std.c.mincore(base, page, &state) != 0) return true;
    return state[0] & (mincore_incore | mincore_paged_out) != 0;
}

const mincore_incore = 0x1;
const mincore_paged_out = 0x20;

const windows_reset_bytes_min = 256 * 1024;
const windows_reset_step_bytes = 1024 * 1024;

fn reset_pages(start: usize, length: usize) bool {
    if (length < windows_reset_bytes_min) return false;
    const pages: [*]u8 = @ptrFromInt(start);
    var cursor: usize = 0;
    while (cursor < length) {
        const step_bytes = @min(length - cursor, windows_reset_step_bytes);
        const zeroes = pages[cursor..][0..step_bytes];
        @memset(zeroes, 0);
        evict_zeroes(zeroes);
        cursor += step_bytes;
    }
    return true;
}

fn evict_zeroes(zeroes: []u8) void {
    var base: ?*anyopaque = zeroes.ptr;
    var size: std.os.windows.SIZE_T = zeroes.len;
    const status = std.os.windows.ntdll.NtAllocateVirtualMemory(
        std.os.windows.GetCurrentProcess(),
        @ptrCast(&base),
        0,
        &size,
        .{ .RESET = true },
        .{ .READWRITE = true },
    );
    if (status == .SUCCESS) _ = VirtualUnlock(zeroes.ptr, zeroes.len);
}

extern "kernel32" fn VirtualUnlock(address: *anyopaque, size: usize) callconv(.winapi) c_int;

fn decommit_pages(start: usize, length: usize) bool {
    var base: std.os.windows.PVOID = @ptrFromInt(start);
    var size: std.os.windows.SIZE_T = length;
    const status = std.os.windows.ntdll.NtFreeVirtualMemory(
        std.os.windows.GetCurrentProcess(),
        &base,
        &size,
        .{ .DECOMMIT = true },
    );
    return status == .SUCCESS;
}

fn unmap_pages(start: usize, length: usize) bool {
    if (comptime builtin.os.tag == .windows) return reset_pages(start, length);
    if (builtin.os.tag == .wasi or builtin.os.tag == .freestanding) return false;
    const base: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(start);
    _ = std.posix.mmap(
        base,
        length,
        .{ .READ = true, .WRITE = true },
        .{
            .TYPE = .PRIVATE,
            .ANONYMOUS = true,
            .FIXED = true,
            .NORESERVE = builtin.os.tag == .linux,
        },
        -1,
        0,
    ) catch return false;
    return true;
}

test "lazy memory: a large committed region reads as zero after each discard" {
    const allocator = std.heap.page_allocator;
    const region = try reserve(allocator, u8, 64 * 1024 * 1024);
    defer free(allocator, region);
    try commit(region);
    const page = std.heap.pageSize();
    region[page + 5] = 7;
    region[region.len - 1] = 7;
    for (0..3) |_| {
        discard(region[1..]);
        try std.testing.expectEqual(@as(u8, 0), region[page + 5]);
        try std.testing.expectEqual(@as(u8, 0), region[region.len - 1]);
        region[region.len / 2] = 9;
    }
    try std.testing.expectEqual(@as(u8, 9), region[region.len / 2]);
}

test "lazy memory: a decommitted region reads as zero once it is committed again" {
    const allocator = std.heap.page_allocator;
    const region = try reserve(allocator, u8, 8 * 1024 * 1024);
    defer free(allocator, region);
    try commit(region);
    for (0..2) |_| {
        @memset(region, 7);
        decommit(region);
        try commit(region);
        for (region) |byte| if (byte != 0) return error.TestUnexpectedResult;
    }
}

test "lazy memory: discarded regions read as zero and stay writable" {
    const allocator = std.heap.page_allocator;
    const values = try alloc(allocator, u64, 64 * 1024);
    defer free(allocator, values);
    @memset(values, 9);
    const inner = values[3 .. values.len - 5];
    discard(inner);
    for (inner) |value| try std.testing.expectEqual(@as(u64, 0), value);
    try std.testing.expectEqual(@as(u64, 9), values[2]);
    try std.testing.expectEqual(@as(u64, 9), values[values.len - 5]);
    inner[7] = 1;
    try std.testing.expectEqual(@as(u64, 1), inner[7]);
    const none: []u64 = &.{};
    discard(none);
}

test "lazy memory: regions are returned untouched and released without leaks" {
    const allocator = std.testing.allocator;
    const values = try alloc(allocator, u64, 1000);
    defer free(allocator, values);
    try std.testing.expectEqual(@as(usize, 1000), values.len);
    values[999] = 7;
    try std.testing.expectEqual(@as(u64, 7), values[999]);
    const aligned = try alloc_aligned(allocator, u8, .@"64", 100);
    defer free(allocator, aligned);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(aligned.ptr) % 64);
    const empty = try alloc(allocator, u32, 0);
    free(allocator, empty);
    try std.testing.expectError(error.OutOfMemory, alloc(allocator, u64, std.math.maxInt(usize)));
}

test "lazy memory: reservations beyond physical memory succeed and commit on claim" {
    const allocator = std.heap.page_allocator;
    const physical_bytes = std.process.totalSystemMemory() catch return error.SkipZigTest;
    const bytes: usize = @intCast(4 * physical_bytes);
    const page = std.heap.pageSize();
    const reserved = try reserve(allocator, u8, bytes);
    defer free(allocator, reserved);
    const claimed = reserved[bytes - 3 * page ..][0 .. 2 * page];
    try commit(claimed);
    try std.testing.expectEqual(@as(u8, 0), claimed[2 * page - 1]);
    claimed[0] = 7;
    claimed[2 * page - 1] = 9;
    try std.testing.expectEqual(@as(u8, 7), claimed[0]);
    discard(claimed);
    try std.testing.expectEqual(@as(u8, 0), claimed[0]);
    if (comptime builtin.os.tag == .windows) return;
    const mapped = try alloc_aligned(allocator, u8, .fromByteUnits(16 * 1024), bytes);
    defer free(allocator, mapped);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(mapped.ptr) % (16 * 1024));
    mapped[bytes - 1] = 5;
    try std.testing.expectEqual(@as(u8, 5), mapped[bytes - 1]);
}

test "lazy memory: reset defaults restores values without keeping zero pages" {
    const Value = struct {
        count: u32 = 7,
        bytes: [64 * 1024]u8 = @splat(0),
        flag: bool = false,
    };
    const allocator = std.heap.page_allocator;
    const values = try alloc(allocator, Value, 1);
    defer free(allocator, values);
    @memset(&values[0].bytes, 9);
    values[0].count = 1;
    values[0].flag = true;
    reset_defaults(Value, &values[0]);
    try std.testing.expectEqual(@as(u32, 7), values[0].count);
    try std.testing.expect(!values[0].flag);
    for (values[0].bytes) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}

test "lazy memory: discard leaves untouched edge pages uncommitted and clears touched ones" {
    const allocator = std.heap.page_allocator;
    const page = std.heap.pageSize();
    const values = try alloc(allocator, u8, 4 * page);
    defer free(allocator, values);
    values[page + 1] = 7;
    discard(values[page / 2 .. 3 * page + page / 2]);
    try std.testing.expectEqual(@as(u8, 0), values[page + 1]);
    if (comptime builtin.os.tag.isDarwin()) {
        try std.testing.expect(!page_touched(@intFromPtr(values.ptr)));
        try std.testing.expect(!page_touched(@intFromPtr(values.ptr) + 3 * page));
    }
    values[3 * page] = 5;
    discard(values[page / 2 .. 3 * page + page / 2]);
    try std.testing.expectEqual(@as(u8, 0), values[3 * page]);
}
