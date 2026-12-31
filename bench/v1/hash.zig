const std = @import("std");
const Measure = @import("measure.zig").Measure;
const accelerated = @import("sha1");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2 and args.len != 3) return error.InvalidArguments;
    const repeats = try std.fmt.parseInt(u32, args[1], 10);
    if (repeats == 0 or repeats > 65536) return error.InvalidRepeats;
    const backend = if (args.len == 3) args[2] else "standard";
    const use_accelerated = std.mem.eql(u8, backend, "accelerated");
    if (!use_accelerated and !std.mem.eql(u8, backend, "standard")) return error.InvalidBackend;
    var input: [65536]u8 = undefined;
    for (&input, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    var measure = try Measure.init();
    try measure.record("hashing", 0);
    const digest = if (use_accelerated)
        hash_bytes(accelerated.Sha1, &input, repeats)
    else
        hash_bytes(std.crypto.hash.Sha1, &input, repeats);
    try measure.record("completed", @as(u64, repeats) * input.len);
    var output: [1024]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &output);
    try writer.interface.print(
        "{{\"sha1\":\"{x}\",\"bytes\":{d},\"backend\":\"{s}\",\"hardware\":{}}}\n",
        .{
            digest,
            @as(u64, repeats) * input.len,
            backend,
            use_accelerated and accelerated.hardware_enabled(),
        },
    );
    try writer.interface.flush();
    try measure.write(&writer.interface);
}

fn hash_bytes(comptime Hasher: type, input: []const u8, repeats: u32) [20]u8 {
    var hash = Hasher.init(.{});
    for (0..repeats) |_| hash.update(input);
    var digest: [20]u8 = undefined;
    hash.final(&digest);
    return digest;
}
