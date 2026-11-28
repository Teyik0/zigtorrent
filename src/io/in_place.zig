const std = @import("std");

pub const template_bytes_max = 4 * 1024;

pub fn assign_defaults(comptime T: type, target: *T) void {
    assign_defaults_except(T, target, &.{});
}

pub fn assign_defaults_zeroed(comptime T: type, target: *T) void {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names) |name| assign_field_from(T, target, name, .zeroed);
}

pub fn assign_defaults_except(
    comptime T: type,
    target: *T,
    comptime skipped: []const []const u8,
) void {
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names) |name| {
        if (comptime contains(skipped, name)) continue;
        assign_field(T, target, name);
    }
}

pub fn assign_field(comptime T: type, target: *T, comptime name: []const u8) void {
    assign_field_from(T, target, name, .unknown);
}

const Memory = enum { unknown, zeroed };

fn assign_field_from(
    comptime T: type,
    target: *T,
    comptime name: []const u8,
    comptime memory: Memory,
) void {
    const index = comptime field_index(T, name);
    const info = @typeInfo(T).@"struct";
    const Field = info.field_types[index];
    if (comptime info.field_attrs[index].@"comptime") return;
    const shape = comptime default_shape(T, index);
    const field = &@field(target, name);
    switch (shape) {
        .undefined => {},
        .template => assign_template(Field, field, comptime default_value(T, index), memory),
        .defaults => switch (memory) {
            .unknown => assign_defaults(Field, field),
            .zeroed => assign_defaults_zeroed(Field, field),
        },
        .null => if (memory == .unknown) assign_null(Field, field),
        .splat => assign_splat(Field, field, comptime first_element(T, index), memory),
    }
}

fn assign_template(
    comptime Value: type,
    target: *Value,
    comptime value: Value,
    comptime memory: Memory,
) void {
    const template = struct {
        const bytes: Value = value;
    };
    if (memory == .zeroed and all_zero(Value, &template.bytes)) return;
    target.* = value;
}

fn all_zero(comptime Value: type, value: *const Value) bool {
    const bytes: [*]const volatile u8 = @ptrCast(value);
    for (0..@sizeOf(Value)) |index| if (bytes[index] != 0) return false;
    return true;
}

const Shape = enum { undefined, template, defaults, null, splat };

fn default_shape(comptime T: type, comptime index: usize) Shape {
    const info = @typeInfo(T).@"struct";
    const Field = info.field_types[index];
    const pointer = default_pointer(T, index);
    if (pointer == erase(Field, &@as(Field, undefined))) return .undefined;
    if (@sizeOf(Field) <= template_bytes_max) return .template;
    switch (@typeInfo(Field)) {
        .@"struct" => if (pointer == erase(Field, &type_defaults(Field)))
            return .defaults,
        .array => if (pointer == erase(Field, &splat_of(T, index)))
            return .splat,
        .optional => if (pointer == erase(Field, &@as(Field, null)))
            return .null,
        else => {},
    }
    @compileError(@typeName(T) ++ "." ++ info.field_names[index] ++
        " is larger than template_bytes_max and its default is not undefined, " ++
        ".{}, or a splat");
}

pub fn assign_null(comptime Value: type, target: *Value) void {
    const bytes = std.mem.asBytes(target);
    const payload_bytes = @sizeOf(@typeInfo(Value).optional.child);
    const tag_start = if (payload_bytes < bytes.len) payload_bytes else 0;
    @memset(bytes[tag_start..], 0);
    std.debug.assert(!present(Value, target));
}

pub fn assign_some_payload_untouched(comptime Value: type, target: *Value) void {
    const bytes = std.mem.asBytes(target);
    const payload_bytes = @sizeOf(@typeInfo(Value).optional.child);
    if (comptime payload_bytes >= @sizeOf(Value))
        @compileError(@typeName(Value) ++ " has no separate optional tag");
    @memset(bytes[payload_bytes..], 0);
    bytes[payload_bytes] = 1;
    std.debug.assert(present(Value, target));
}

pub fn present(comptime Value: type, target: *const Value) bool {
    if (target.*) |*payload| {
        _ = payload;
        return true;
    }
    return false;
}

fn assign_splat(
    comptime Value: type,
    target: *Value,
    comptime element: @typeInfo(Value).array.child,
    comptime memory: Memory,
) void {
    const Element = @typeInfo(Value).array.child;
    if (comptime is_undefined(Element, element)) return;
    if (comptime @sizeOf(Element) <= template_bytes_max) {
        const template = struct {
            const bytes: Element = element;
        };
        if (memory == .zeroed and all_zero(Element, &template.bytes)) return;
        if (comptime is_scalar(Element)) {
            @memset(target, element);
        } else {
            for (target) |*slot| slot.* = element;
        }
    } else if (comptime is_type_defaults(Element, element)) {
        for (target) |*slot| switch (memory) {
            .unknown => assign_defaults(Element, slot),
            .zeroed => assign_defaults_zeroed(Element, slot),
        };
    } else {
        @compileError(@typeName(Value) ++ " elements must be undefined or .{}");
    }
}

fn is_undefined(comptime T: type, comptime value: T) bool {
    return erase(T, &value) == erase(T, &@as(T, undefined));
}

fn is_type_defaults(comptime T: type, comptime value: T) bool {
    if (@typeInfo(T) != .@"struct") return false;
    return erase(T, &value) == erase(T, &type_defaults(T));
}

fn erase(comptime T: type, comptime pointer: *const T) *const anyopaque {
    return @ptrCast(pointer);
}

fn type_defaults(comptime T: type) T {
    return .{};
}

fn splat_of(comptime T: type, comptime index: usize) FieldType(T, index) {
    return @splat(first_element(T, index));
}

fn first_element(
    comptime T: type,
    comptime index: usize,
) @typeInfo(FieldType(T, index)).array.child {
    return default_value(T, index)[0];
}

fn default_value(comptime T: type, comptime index: usize) FieldType(T, index) {
    const typed: *const FieldType(T, index) = @ptrCast(@alignCast(default_pointer(T, index)));
    return typed.*;
}

fn FieldType(comptime T: type, comptime index: usize) type {
    return @typeInfo(T).@"struct".field_types[index];
}

fn default_pointer(comptime T: type, comptime index: usize) *const anyopaque {
    const info = @typeInfo(T).@"struct";
    return info.field_attrs[index].default_value_ptr orelse
        @compileError(@typeName(T) ++ "." ++ info.field_names[index] ++ " has no default value");
}

fn is_scalar(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum" => true,
        else => false,
    };
}

fn field_index(comptime T: type, comptime name: []const u8) usize {
    for (@typeInfo(T).@"struct".field_names, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) return index;
    }
    @compileError(@typeName(T) ++ " has no field " ++ name);
}

fn contains(comptime names: []const []const u8, comptime name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

test "in place defaults: every field is assigned and skipped fields are untouched" {
    const Sample = struct {
        count: u32 = 7,
        flag: bool = true,
        bytes: [4]u8 = @splat(3),
        kept: u32 = 1,
    };
    var sample: Sample = .{ .count = 0, .flag = false, .bytes = @splat(0), .kept = 99 };
    assign_defaults_except(Sample, &sample, &.{"kept"});
    try std.testing.expectEqual(@as(u32, 7), sample.count);
    try std.testing.expect(sample.flag);
    try std.testing.expectEqualSlices(u8, &.{ 3, 3, 3, 3 }, &sample.bytes);
    try std.testing.expectEqual(@as(u32, 99), sample.kept);
    assign_defaults(Sample, &sample);
    try std.testing.expectEqual(@as(u32, 1), sample.kept);
}

const scratch_bytes = 64 * 1024;

const Slot = struct {
    payload: [scratch_bytes]u8 = undefined,
    ready: bool = true,
};

const LargeInner = struct {
    scratch: [scratch_bytes]u8 = undefined,
    marks: [scratch_bytes]u8 = @splat(5),
    slots: [2]Slot = @splat(.{}),
    depth: u16 = 3,
};

const LargeOuter = struct {
    inners: [2]LargeInner = @splat(.{}),
    inner: LargeInner = .{},
    spare: LargeInner = undefined,
    counts: [template_bytes_max]u32 = @splat(4),
    optional: ?Slot = null,
    total: u64 = 11,
};

var large_sample: LargeOuter = undefined;

test "in place defaults: large members expand without touching uninitialized scratch" {
    @memset(std.mem.asBytes(&large_sample), 0x5c);
    assign_defaults(LargeOuter, &large_sample);
    try std.testing.expectEqual(@as(u64, 11), large_sample.total);
    try std.testing.expectEqual(@as(u16, 3), large_sample.inner.depth);
    try std.testing.expectEqual(@as(u16, 0x5c5c), large_sample.spare.depth);
    for (&large_sample.inners) |*inner| {
        try std.testing.expectEqual(@as(u16, 3), inner.depth);
        try std.testing.expect(std.mem.allEqual(u8, &inner.marks, 5));
        try std.testing.expect(std.mem.allEqual(u8, &inner.scratch, 0x5c));
        for (&inner.slots) |*slot| {
            try std.testing.expect(slot.ready);
            try std.testing.expect(std.mem.allEqual(u8, &slot.payload, 0x5c));
        }
    }
    try std.testing.expect(std.mem.allEqual(u8, &large_sample.inner.scratch, 0x5c));
    try std.testing.expect(std.mem.allEqual(u32, &large_sample.counts, 4));
    try std.testing.expect(large_sample.optional == null);
}

test "in place defaults: zeroed memory ends identical without touching zero defaults" {
    @memset(std.mem.asBytes(&large_sample), 0);
    assign_defaults_zeroed(LargeOuter, &large_sample);
    try std.testing.expectEqual(@as(u64, 11), large_sample.total);
    try std.testing.expectEqual(@as(u16, 3), large_sample.inner.depth);
    for (&large_sample.inners) |*inner| {
        try std.testing.expect(std.mem.allEqual(u8, &inner.marks, 5));
        try std.testing.expect(std.mem.allEqual(u8, &inner.scratch, 0));
        for (&inner.slots) |*slot| try std.testing.expect(slot.ready);
    }
    try std.testing.expect(std.mem.allEqual(u32, &large_sample.counts, 4));
    try std.testing.expect(large_sample.optional == null);
}

test "in place defaults: single named field uses its declared default" {
    large_sample.total = 0;
    assign_field(LargeOuter, &large_sample, "total");
    try std.testing.expectEqual(@as(u64, 11), large_sample.total);
}

test "in place optional: payload stays untouched while the tag becomes present" {
    const Payload = struct { header: u32, blocks: [64]u8 };
    const expected: ?Payload = .{ .header = 7, .blocks = @splat(3) };
    var target: ?Payload = null;
    const bytes = std.mem.asBytes(&target);
    @memset(bytes[0..@sizeOf(Payload)], 0x5c);
    assign_some_payload_untouched(?Payload, &target);
    try std.testing.expect(target != null);
    for (bytes[0..@sizeOf(Payload)]) |byte| try std.testing.expectEqual(@as(u8, 0x5c), byte);
    const tag_expected = std.mem.asBytes(&expected)[@sizeOf(Payload)];
    try std.testing.expectEqual(tag_expected, bytes[@sizeOf(Payload)]);
    target.?.header = 7;
    try std.testing.expectEqual(@as(u32, 7), target.?.header);
    assign_null(?Payload, &target);
    try std.testing.expect(target == null);
}
