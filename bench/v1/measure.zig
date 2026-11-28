const std = @import("std");

pub const samples_max = 16384;
pub const Sample = struct { wall_s: f64, cpu_s: f64, phase: []const u8, bytes: u64 };
pub const Measure = struct {
    samples: [samples_max]Sample = undefined,
    length: usize = 0,
    origin_s: f64,

    pub fn init() !Measure {
        return .{ .origin_s = try wall_seconds() };
    }

    pub fn record(self: *Measure, phase: []const u8, bytes: u64) !void {
        if (self.length == samples_max) return error.SamplesFull;
        var usage: std.c.rusage = undefined;
        if (std.c.getrusage(std.c.rusage.SELF, &usage) != 0) return error.ResourceUsageFailed;
        const seconds: f64 = @floatFromInt(usage.utime.sec + usage.stime.sec);
        const microseconds: f64 = @floatFromInt(usage.utime.usec + usage.stime.usec);
        self.samples[self.length] = .{
            .wall_s = try wall_seconds() - self.origin_s,
            .cpu_s = seconds + microseconds / 1e6,
            .phase = phase,
            .bytes = bytes,
        };
        self.length += 1;
    }

    pub fn write(self: *const Measure, writer: *std.Io.Writer) !void {
        try writer.writeAll("{\"version\":\"zig-instrumented\",\"samples\":[");
        for (self.samples[0..self.length], 0..) |sample, index| {
            if (index != 0) try writer.writeByte(',');
            try writer.print(
                "{{\"wall_s\":{d:.9},\"cpu_s\":{d:.6},\"phase\":\"{s}\",\"bytes\":{d}}}",
                .{ sample.wall_s, sample.cpu_s, sample.phase, sample.bytes },
            );
        }
        try writer.writeAll("]}\n");
        try writer.flush();
    }
};

fn wall_seconds() !f64 {
    var timestamp: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &timestamp) != 0) return error.ClockFailed;
    const seconds: f64 = @floatFromInt(timestamp.sec);
    const nanoseconds: f64 = @floatFromInt(timestamp.nsec);
    return seconds + nanoseconds / 1e9;
}

test "measure: samples are monotonic and exhaustion is explicit" {
    var measure = try Measure.init();
    try measure.record("startup", 0);
    try measure.record("completed", 16);
    try std.testing.expect(measure.samples[1].wall_s >= measure.samples[0].wall_s);
    try std.testing.expect(measure.samples[1].cpu_s >= measure.samples[0].cpu_s);
    measure.length = samples_max;
    try std.testing.expectError(error.SamplesFull, measure.record("completed", 16));
}
