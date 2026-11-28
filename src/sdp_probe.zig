const std = @import("std");
const sdp = @import("net/webrtc/sdp.zig");
const ice = @import("net/ice/types.zig");
const credentials = @import("net/ice/credentials.zig");
const identity = @import("net/dtls/identity.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var output: [sdp.bytes_max]u8 = undefined;
    const result = if (args.len == 4 and std.mem.eql(u8, args[1], "parse"))
        try inspect(args, &output)
    else if (args.len == 4 and std.mem.eql(u8, args[1], "check"))
        try check_answer(args, &output)
    else if (args.len == 10 and (std.mem.eql(u8, args[1], "answer") or
        std.mem.eql(u8, args[1], "offer")))
        try describe(args, &output)
    else
        return error.InvalidArguments;
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &buffer);
    try writer.interface.writeAll(result);
    try writer.interface.flush();
}

fn check_answer(args: []const [:0]const u8, output: []u8) ![]const u8 {
    var offer = try sdp.parse(args[2], .offer);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&offer.credentials));
    var answer = try sdp.parse(args[3], .answer);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&answer.credentials));
    try sdp.validate_answer(&offer, &answer);
    return std.fmt.bufPrint(output, "{{\"validated\":true,\"mid\":\"{s}\"}}\n", .{
        answer.mid.bytes(answer.source),
    });
}

fn inspect(args: []const [:0]const u8, output: []u8) ![]const u8 {
    const kind = std.meta.stringToEnum(sdp.Kind, args[2]) orelse return error.InvalidArguments;
    var parsed = try sdp.parse(args[3], kind);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&parsed.credentials));
    var text: [identity.fingerprint_text_bytes]u8 = undefined;
    const fingerprint = try parsed.fingerprint.encode(&text);
    const format = "{{\"ufrag\":\"{s}\",\"password\":\"{s}\",\"fingerprint\":\"{s}\"," ++
        "\"mid\":\"{s}\",\"setup\":\"{s}\",\"sctp_port\":{d}," ++
        "\"max_message_size\":{d},\"candidates\":{d},\"trickle\":{},\"ice_lite\":{}," ++
        "\"description_bytes\":{d}}}\n";
    return std.fmt.bufPrint(output, format, .{
        parsed.credentials.ufrag(),      parsed.credentials.password(), fingerprint,
        parsed.mid.bytes(parsed.source), @tagName(parsed.setup),        parsed.sctp_port,
        parsed.max_message_size,         parsed.candidate_count,        parsed.trickle,
        parsed.ice_lite,                 @sizeOf(sdp.Description),
    });
}

fn describe(args: []const [:0]const u8, output: []u8) ![]const u8 {
    const description_kind = std.meta.stringToEnum(sdp.Kind, args[1]) orelse
        return error.InvalidArguments;
    var remote: ?sdp.Description = if (description_kind == .answer)
        try sdp.parse(args[2], .offer)
    else
        null;
    defer if (remote) |*parsed|
        std.crypto.secureZero(u8, std.mem.asBytes(&parsed.credentials));
    const mid = if (remote) |parsed| parsed.mid.bytes(parsed.source) else args[2];
    const setup = std.meta.stringToEnum(sdp.Setup, args[6]) orelse return error.InvalidArguments;
    const kind = std.meta.stringToEnum(ice.Kind, args[8]) orelse return error.InvalidArguments;
    const candidate: [1]sdp.LocalCandidate = .{.{
        .candidate = .{
            .address = try std.Io.net.IpAddress.parseLiteral(args[7]),
            .kind = kind,
            .priority = switch (kind) {
                .host => 2130706431,
                .server_reflexive => 1694498815,
                .peer_reflexive => 1862270975,
                .relay => 16777215,
            },
        },
        .related = if (std.mem.eql(u8, args[9], "-"))
            null
        else
            try std.Io.net.IpAddress.parseLiteral(args[9]),
    }};
    var local = try credentials.Credentials.init(.{ .ufrag = args[3], .password = args[4] });
    defer std.crypto.secureZero(u8, std.mem.asBytes(&local));
    return sdp.encode(.{
        .kind = description_kind,
        .setup = setup,
        .credentials = local,
        .fingerprint = try identity.Fingerprint.parse(args[5]),
        .mid = mid,
        .candidates = &candidate,
        .session_id = 1,
    }, output);
}
