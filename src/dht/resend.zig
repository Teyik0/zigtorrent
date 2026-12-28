const std = @import("std");

const delay_ms_first: i64 = 250;

pub const Resend = struct {
    delay_ms: i64 = delay_ms_first,
    next_ms: i64,

    pub fn start(now_ms: i64) Resend {
        return .{ .next_ms = now_ms +| delay_ms_first };
    }

    pub fn due(self: *Resend, now_ms: i64) bool {
        if (now_ms < self.next_ms) return false;
        self.delay_ms *|= 2;
        self.next_ms = now_ms +| self.delay_ms;
        return true;
    }
};

test "DHT resend: each unanswered attempt doubles the wait before the next one" {
    var resend: Resend = .start(1000);
    try std.testing.expect(!resend.due(1249));
    try std.testing.expect(resend.due(1250));
    try std.testing.expect(!resend.due(1749));
    try std.testing.expect(resend.due(1750));
    try std.testing.expectEqual(@as(i64, 2750), resend.next_ms);
}
