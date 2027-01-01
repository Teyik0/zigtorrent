const std = @import("std");
const download = @import("v2_download.zig");

pub const Field = std.meta.FieldEnum(download.Options);

const branches_max = 20_000;

pub fn gather(target: *download.Options, source: anytype, comptime own: []const Field) void {
    @setEvalBranchQuota(branches_max);
    inline for (comptime std.enums.values(Field)) |field| {
        if (comptime listed(own, field)) continue;
        const name = @tagName(field);
        @field(target, name) = if (comptime direct(@TypeOf(source), name))
            @field(source, name)
        else
            @field(source.swarm, name);
    }
}

pub fn spread(target: anytype, source: download.Options, comptime own: []const Field) void {
    @setEvalBranchQuota(branches_max);
    inline for (comptime std.enums.values(Field)) |field| {
        if (comptime listed(own, field)) continue;
        const name = @tagName(field);
        if (comptime direct(@TypeOf(target.*), name)) {
            @field(target, name) = @field(source, name);
        } else {
            @field(target.swarm, name) = @field(source, name);
        }
    }
}

fn listed(comptime own: []const Field, comptime field: Field) bool {
    return std.mem.findScalar(Field, own, field) != null;
}

fn direct(comptime Carrier: type, comptime name: []const u8) bool {
    if (@hasField(Carrier, name)) return true;
    if (@hasField(@FieldType(Carrier, "swarm"), name)) return false;
    @compileError("the v2 download option " ++ name ++ " is lost by " ++ @typeName(Carrier));
}
