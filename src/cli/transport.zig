const std = @import("std");
const Transport = @import("zigtorrent").tcp.Transport;

pub const Parsed = struct { args: []const []const u8, transport: Transport };
const Mode = enum { selectable, utp, unsupported };
const Grammar = struct { names: []const []const u8, required_len: usize, mode: Mode };
const groups = [_]Grammar{
    .{
        .names = &.{
            "fetch-v2", "resume-v2", "seed-v2", "seed-v2-trackers", "metadata", "metadata-v2",
        },
        .required_len = 5,
        .mode = .selectable,
    },
    .{
        .names = &.{
            "magnet", "magnet-resume", "magnet-v2", "magnet-v2-resume",
        },
        .required_len = 4,
        .mode = .selectable,
    },
    .{
        .names = &.{
            "magnet-tls", "magnet-tls-resume", "magnet-dht", "magnet-dht-resume",
        },
        .required_len = 5,
        .mode = .selectable,
    },
    .{ .names = &.{ "fetch-utp", "resume-utp", "seed-utp" }, .required_len = 5, .mode = .utp },
    .{
        .names = &.{
            "fetch", "resume", "seed", "seed-trackers", "get", "discover",
        },
        .required_len = 5,
        .mode = .unsupported,
    },
    .{
        .names = &.{
            "seed-tls", "seed-dht", "verify-chain",
        },
        .required_len = 6,
        .mode = .unsupported,
    },
    .{
        .names = &.{
            "tls-get", "tls-get-pem", "dht-peers", "dht-serve-cache",
        },
        .required_len = 4,
        .mode = .unsupported,
    },
    .{ .names = &.{"dht-serve"}, .required_len = 3, .mode = .unsupported },
};

fn grammar(command: []const u8) Grammar {
    for (groups) |group| {
        for (group.names) |name| if (std.mem.eql(u8, name, command)) return group;
    }
    return .{ .names = &.{}, .required_len = 2, .mode = .unsupported };
}

pub fn parse(args: []const []const u8) !Parsed {
    if (args.len < 2) return .{ .args = args, .transport = .tcp };
    const format = grammar(args[1]);
    const selected: Transport = if (format.mode == .utp) .utp else .tcp;
    if (args.len <= format.required_len) return .{ .args = args, .transport = selected };
    for (args[format.required_len..], format.required_len..) |argument, index| {
        if (!std.mem.eql(u8, argument, "--transport") and
            !std.mem.startsWith(u8, argument, "--transport=")) continue;
        if (index + 1 != args.len) return error.InvalidTransportOption;
        const transport: Transport = if (std.mem.eql(u8, argument, "--transport=utp"))
            .utp
        else if (std.mem.eql(u8, argument, "--transport=tcp"))
            .tcp
        else
            return error.InvalidTransportOption;
        if (format.mode == .unsupported or (format.mode == .utp and transport == .tcp))
            return error.UnsupportedTransport;
        return .{ .args = args[0 .. args.len - 1], .transport = transport };
    }
    return .{ .args = args, .transport = selected };
}

test "CLI transport: supported commands preserve positionals and borrow argv" {
    for (groups) |group| {
        if (group.mode != .selectable) continue;
        for (group.names) |command| {
            var args: [9][]const u8 = @splat("value");
            args[0] = "zt";
            args[1] = command;
            args[group.required_len] = "--transport=utp";
            const parsed = try parse(args[0 .. group.required_len + 1]);
            try std.testing.expectEqual(Transport.utp, parsed.transport);
            try std.testing.expectEqual(group.required_len, parsed.args.len);
            try std.testing.expectEqual(@intFromPtr(&args), @intFromPtr(parsed.args.ptr));
            args[group.required_len] = "--transport=tcp";
            try std.testing.expectEqual(Transport.tcp, (try parse(
                args[0 .. group.required_len + 1],
            )).transport);
        }
    }
}

test "CLI transport: mandatory literals remain paths and omitted flag preserves defaults" {
    for (groups) |group| {
        for (group.names) |command| {
            var args: [8][]const u8 = @splat("--transport=utp");
            args[0] = "zt";
            args[1] = command;
            const parsed = try parse(args[0..group.required_len]);
            try std.testing.expectEqual(group.required_len, parsed.args.len);
            const expected: Transport = if (group.mode == .utp) .utp else .tcp;
            try std.testing.expectEqual(expected, parsed.transport);
        }
    }
    try std.testing.expectEqual(Transport.tcp, (try parse(&.{})).transport);
    try std.testing.expectEqual(@as(usize, 1), (try parse(&.{"zt"})).args.len);
}

test "CLI transport: unknown malformed duplicate and nonterminal options fail closed" {
    const invalid = [_][]const u8{
        "--transport", "--transport=", "--transport=udp", "--transport=UTP",
    };
    for (invalid) |bad| {
        try std.testing.expectError(error.InvalidTransportOption, parse(&.{
            "zt", "fetch-v2", "input", "127.0.0.1:1", "output", bad,
        }));
    }
    for ([_][]const u8{ "5000", "--transport=tcp", "--transport=utp" }) |last| {
        try std.testing.expectError(error.InvalidTransportOption, parse(&.{
            "zt", "magnet-v2", "uri", "output", "--transport=utp", last,
        }));
    }
}

test "CLI transport: unsupported commands and contradictory fixed aliases reject options" {
    for (groups) |group| {
        if (group.mode == .selectable) continue;
        for (group.names) |command| {
            var args: [8][]const u8 = @splat("value");
            args[0] = "zt";
            args[1] = command;
            args[group.required_len] = "--transport=tcp";
            try std.testing.expectError(error.UnsupportedTransport, parse(
                args[0 .. group.required_len + 1],
            ));
            args[group.required_len] = "--transport=utp";
            if (group.mode == .utp) {
                try std.testing.expectEqual(Transport.utp, (try parse(
                    args[0 .. group.required_len + 1],
                )).transport);
            } else try std.testing.expectError(error.UnsupportedTransport, parse(
                args[0 .. group.required_len + 1],
            ));
        }
    }
    try std.testing.expectError(error.UnsupportedTransport, parse(&.{
        "zt", "file.torrent", "--transport=utp",
    }));
}

test "CLI transport: timeout DNS bootstrap and connection slots retain exact indexes" {
    const args = [_][]const u8{
        "zt", "seed-v2", "torrent", "127.0.0.1:0", "source", "7000", "3", "--transport=utp",
    };
    const parsed = try parse(&args);
    try std.testing.expectEqualStrings("7000", parsed.args[5]);
    try std.testing.expectEqualStrings("3", parsed.args[6]);
    const magnet = try parse(&.{
        "zt", "magnet-v2", "uri", "output", "7000", "127.0.0.1:6881", "--transport=utp",
    });
    try std.testing.expectEqualStrings("7000", magnet.args[4]);
    try std.testing.expectEqualStrings("127.0.0.1:6881", magnet.args[5]);
}

test "CLI transport: DNS bootstrap and trust wrapper arguments retain their roles" {
    const dns = try parse(&.{
        "zt", "magnet", "uri", "output", "7000", "127.0.0.1:5353", "--transport=utp",
    });
    try std.testing.expectEqualStrings("127.0.0.1:5353", dns.args[5]);
    const dht = try parse(&.{
        "zt", "magnet-dht", "uri", "127.0.0.1:6881", "output", "7000", "--transport=utp",
    });
    try std.testing.expectEqualStrings("127.0.0.1:6881", dht.args[3]);
    try std.testing.expectEqualStrings("output", dht.args[4]);
    try std.testing.expectEqualStrings("7000", dht.args[5]);
    const tls = try parse(&.{
        "zt", "magnet-tls", "uri", "output", "root.der", "7000", "--transport=utp",
    });
    try std.testing.expectEqualStrings("root.der", tls.args[4]);
    try std.testing.expectEqualStrings("7000", tls.args[5]);
}
