const std = @import("std");

pub const line_bytes_max = 4096;
pub const command_bytes_max = 2048;
pub const fields_max = 16;
pub const token_bytes_max = 1400;
pub const version = "3.1";

pub const Error = error{
    SamLineTooLong,
    SamEmptyLine,
    SamInvalidLine,
    SamTooManyFields,
    SamUnexpectedReply,
    SamMissingResult,
    SamMissingField,
    SamUnknownResult,
    SamInvalidToken,
    SamInvalidOption,
    SamVersionMismatch,
    BufferTooSmall,
};

pub const ResultError = error{
    SamNoVersion,
    SamCantReachPeer,
    SamDuplicatedDestination,
    SamDuplicatedId,
    SamI2pError,
    SamInvalidId,
    SamInvalidKey,
    SamKeyNotFound,
    SamPeerNotFound,
    SamTimeout,
    SamAlreadyAccepting,
};

pub const Result = enum {
    ok,
    noversion,
    cant_reach_peer,
    duplicated_dest,
    duplicated_id,
    i2p_error,
    invalid_id,
    invalid_key,
    key_not_found,
    peer_not_found,
    timeout,
    already_accepting,

    pub fn parse(text: []const u8) Error!Result {
        const names = [_]struct { []const u8, Result }{
            .{ "OK", .ok },
            .{ "NOVERSION", .noversion },
            .{ "CANT_REACH_PEER", .cant_reach_peer },
            .{ "DUPLICATED_DEST", .duplicated_dest },
            .{ "DUPLICATED_ID", .duplicated_id },
            .{ "I2P_ERROR", .i2p_error },
            .{ "INVALID_ID", .invalid_id },
            .{ "INVALID_KEY", .invalid_key },
            .{ "KEY_NOT_FOUND", .key_not_found },
            .{ "PEER_NOT_FOUND", .peer_not_found },
            .{ "TIMEOUT", .timeout },
            .{ "ALREADY_ACCEPTING", .already_accepting },
        };
        for (names) |entry| {
            if (std.mem.eql(u8, entry[0], text)) return entry[1];
        }
        return error.SamUnknownResult;
    }

    pub fn check(self: Result) ResultError!void {
        return switch (self) {
            .ok => {},
            .noversion => error.SamNoVersion,
            .cant_reach_peer => error.SamCantReachPeer,
            .duplicated_dest => error.SamDuplicatedDestination,
            .duplicated_id => error.SamDuplicatedId,
            .i2p_error => error.SamI2pError,
            .invalid_id => error.SamInvalidId,
            .invalid_key => error.SamInvalidKey,
            .key_not_found => error.SamKeyNotFound,
            .peer_not_found => error.SamPeerNotFound,
            .timeout => error.SamTimeout,
            .already_accepting => error.SamAlreadyAccepting,
        };
    }
};

pub const Field = struct { key: []const u8, value: []const u8 };

pub const Reply = struct {
    topic: []const u8,
    kind: []const u8,
    fields: [fields_max]Field = undefined,
    fields_len: usize = 0,

    pub fn parse(line: []const u8) Error!Reply {
        if (line.len > line_bytes_max) return error.SamLineTooLong;
        const trimmed = std.mem.trimEnd(u8, line, "\r\n");
        var scanner: Scanner = .{ .source = trimmed };
        const topic = scanner.word() orelse return error.SamEmptyLine;
        const kind = scanner.word() orelse return error.SamInvalidLine;
        var reply: Reply = .{ .topic = topic, .kind = kind };
        while (try scanner.field()) |value| {
            if (reply.fields_len == fields_max) return error.SamTooManyFields;
            reply.fields[reply.fields_len] = value;
            reply.fields_len += 1;
        }
        return reply;
    }

    pub fn get(self: *const Reply, key: []const u8) ?[]const u8 {
        for (self.fields[0..self.fields_len]) |value| {
            if (std.mem.eql(u8, value.key, key)) return value.value;
        }
        return null;
    }

    pub fn require(self: *const Reply, key: []const u8) Error![]const u8 {
        return self.get(key) orelse error.SamMissingField;
    }

    pub fn expect(self: *const Reply, topic: []const u8, kind: []const u8) Error!void {
        if (!std.mem.eql(u8, self.topic, topic)) return error.SamUnexpectedReply;
        if (!std.mem.eql(u8, self.kind, kind)) return error.SamUnexpectedReply;
    }

    pub fn result(self: *const Reply) Error!Result {
        return Result.parse(self.get("RESULT") orelse return error.SamMissingResult);
    }

    pub fn check(
        self: *const Reply,
        topic: []const u8,
        kind: []const u8,
    ) (Error || ResultError)!void {
        try self.expect(topic, kind);
        try (try self.result()).check();
    }
};

const Scanner = struct {
    source: []const u8,
    offset: usize = 0,

    fn skip_space(self: *Scanner) void {
        while (self.offset < self.source.len and self.source[self.offset] == ' ') self.offset += 1;
    }

    fn word(self: *Scanner) ?[]const u8 {
        self.skip_space();
        if (self.offset == self.source.len) return null;
        const start = self.offset;
        while (self.offset < self.source.len and self.source[self.offset] != ' ') self.offset += 1;
        return self.source[start..self.offset];
    }

    fn field(self: *Scanner) Error!?Field {
        self.skip_space();
        if (self.offset == self.source.len) return null;
        const start = self.offset;
        while (self.offset < self.source.len) : (self.offset += 1) {
            const byte = self.source[self.offset];
            if (byte == '=' or byte == ' ') break;
            if (byte < 0x21 or byte == '"') return error.SamInvalidLine;
        }
        const key = self.source[start..self.offset];
        if (key.len == 0) return error.SamInvalidLine;
        if (self.offset == self.source.len or self.source[self.offset] == ' ') {
            return .{ .key = key, .value = "" };
        }
        self.offset += 1;
        return .{ .key = key, .value = try self.value() };
    }

    fn value(self: *Scanner) Error![]const u8 {
        if (self.offset < self.source.len and self.source[self.offset] == '"') {
            self.offset += 1;
            const start = self.offset;
            while (self.offset < self.source.len) : (self.offset += 1) {
                const byte = self.source[self.offset];
                if (byte == '\\') {
                    self.offset += 1;
                    continue;
                }
                if (byte == '"') break;
            }
            if (self.offset >= self.source.len) return error.SamInvalidLine;
            const text = self.source[start..self.offset];
            self.offset += 1;
            if (self.offset != self.source.len and self.source[self.offset] != ' ') {
                return error.SamInvalidLine;
            }
            return text;
        }
        const start = self.offset;
        while (self.offset < self.source.len and self.source[self.offset] != ' ') {
            if (self.source[self.offset] < 0x20) return error.SamInvalidLine;
            self.offset += 1;
        }
        return self.source[start..self.offset];
    }
};

pub fn validate_token(token: []const u8) Error!void {
    try validate_value(token);
    if (std.mem.indexOfScalar(u8, token, '=') != null) return error.SamInvalidToken;
}

pub fn validate_value(value: []const u8) Error!void {
    if (value.len == 0 or value.len > token_bytes_max) return error.SamInvalidToken;
    for (value) |byte| {
        if (byte <= 0x20 or byte >= 0x7f or byte == '"') return error.SamInvalidToken;
    }
}

pub const TunnelOptions = struct {
    inbound_quantity: u8 = 3,
    outbound_quantity: u8 = 3,
    inbound_length: u8 = 3,
    outbound_length: u8 = 3,
    inbound_length_variance: i8 = 0,
    outbound_length_variance: i8 = 0,

    fn validate(self: TunnelOptions) Error!void {
        const quantities = [_]u8{ self.inbound_quantity, self.outbound_quantity };
        for (quantities) |quantity| {
            if (quantity == 0 or quantity > 16) return error.SamInvalidOption;
        }
        if (self.inbound_length > 7 or self.outbound_length > 7) return error.SamInvalidOption;
        const variances = [_]i8{ self.inbound_length_variance, self.outbound_length_variance };
        for (variances) |variance| {
            if (variance < -7 or variance > 7) return error.SamInvalidOption;
        }
    }
};

pub const SessionCreate = struct {
    id: []const u8,
    destination: []const u8 = "TRANSIENT",
    signature_type: u16 = 7,
    tunnels: TunnelOptions = .{},
};

fn format(output: []u8, comptime template: []const u8, args: anytype) Error![]const u8 {
    return std.fmt.bufPrint(output, template, args) catch error.BufferTooSmall;
}

pub fn hello(output: []u8) Error![]const u8 {
    return format(output, "HELLO VERSION MIN={s} MAX={s}\n", .{ version, version });
}

pub fn session_create(options: SessionCreate, output: []u8) Error![]const u8 {
    try validate_token(options.id);
    try validate_value(options.destination);
    try options.tunnels.validate();
    const tunnels = options.tunnels;
    return format(output, "SESSION CREATE STYLE=STREAM ID={s} DESTINATION={s} " ++
        "SIGNATURE_TYPE={d} i2cp.leaseSetEncType=4,0 " ++
        "inbound.quantity={d} outbound.quantity={d} inbound.length={d} outbound.length={d} " ++
        "inbound.lengthVariance={d} outbound.lengthVariance={d}\n", .{
        options.id,                       options.destination,
        options.signature_type,           tunnels.inbound_quantity,
        tunnels.outbound_quantity,        tunnels.inbound_length,
        tunnels.outbound_length,          tunnels.inbound_length_variance,
        tunnels.outbound_length_variance,
    });
}

pub fn naming_lookup(name: []const u8, output: []u8) Error![]const u8 {
    try validate_token(name);
    return format(output, "NAMING LOOKUP NAME={s}\n", .{name});
}

pub fn stream_connect(id: []const u8, destination: []const u8, output: []u8) Error![]const u8 {
    try validate_token(id);
    try validate_value(destination);
    return format(output, "STREAM CONNECT ID={s} DESTINATION={s} SILENT=false\n", .{
        id,
        destination,
    });
}

pub fn stream_accept(id: []const u8, output: []u8) Error![]const u8 {
    try validate_token(id);
    return format(output, "STREAM ACCEPT ID={s} SILENT=false\n", .{id});
}

pub fn dest_generate(signature_type: u16, output: []u8) Error![]const u8 {
    return format(output, "DEST GENERATE SIGNATURE_TYPE={d}\n", .{signature_type});
}

pub fn check_hello(reply: *const Reply) (Error || ResultError)!void {
    try reply.check("HELLO", "REPLY");
    const negotiated = try reply.require("VERSION");
    if (!std.mem.eql(u8, negotiated, version)) return error.SamVersionMismatch;
}

pub const Accepted = struct { destination: []const u8 };

pub fn parse_accepted(line: []const u8) Error!Accepted {
    if (line.len > line_bytes_max) return error.SamLineTooLong;
    var scanner: Scanner = .{ .source = std.mem.trimEnd(u8, line, "\r\n") };
    const destination = scanner.word() orelse return error.SamEmptyLine;
    try validate_value(destination);
    while (try scanner.field()) |_| {}
    return .{ .destination = destination };
}

pub const LineBuffer = struct {
    bytes: [line_bytes_max]u8 = undefined,
    len: usize = 0,

    pub fn push(self: *LineBuffer, byte: u8) Error!?[]const u8 {
        if (byte == '\n') {
            const line = self.bytes[0..self.len];
            self.len = 0;
            return line;
        }
        if (byte == 0) return error.SamInvalidLine;
        if (self.len == self.bytes.len) return error.SamLineTooLong;
        self.bytes[self.len] = byte;
        self.len += 1;
        return null;
    }
};

test "SAM reply: fields quoted values and results parse without copies" {
    const line = "SESSION STATUS RESULT=I2P_ERROR MESSAGE=\"tunnel build \\\"failed\\\"\"\n";
    const reply = try Reply.parse(line);
    try reply.expect("SESSION", "STATUS");
    try std.testing.expectEqual(Result.i2p_error, try reply.result());
    try std.testing.expectEqualStrings("tunnel build \\\"failed\\\"", reply.get("MESSAGE").?);
    try std.testing.expectError(error.SamI2pError, reply.check("SESSION", "STATUS"));
    try std.testing.expectError(error.SamUnexpectedReply, reply.check("STREAM", "STATUS"));
    const naming = try Reply.parse("NAMING REPLY RESULT=OK NAME=ME VALUE=abc~-=");
    try std.testing.expectEqualStrings("abc~-=", naming.get("VALUE").?);
    try naming.check("NAMING", "REPLY");
    const value_address = @intFromPtr(reply.fields[0].value.ptr);
    try std.testing.expectEqual(@intFromPtr(line.ptr) + 22, value_address);
}

test "SAM reply: every libtorrent result code maps to an explicit error" {
    const cases = [_]struct { []const u8, anyerror }{
        .{ "CANT_REACH_PEER", error.SamCantReachPeer },
        .{ "I2P_ERROR", error.SamI2pError },
        .{ "INVALID_KEY", error.SamInvalidKey },
        .{ "INVALID_ID", error.SamInvalidId },
        .{ "TIMEOUT", error.SamTimeout },
        .{ "KEY_NOT_FOUND", error.SamKeyNotFound },
        .{ "DUPLICATED_ID", error.SamDuplicatedId },
        .{ "DUPLICATED_DEST", error.SamDuplicatedDestination },
        .{ "NOVERSION", error.SamNoVersion },
        .{ "PEER_NOT_FOUND", error.SamPeerNotFound },
        .{ "ALREADY_ACCEPTING", error.SamAlreadyAccepting },
    };
    for (cases) |case| {
        try std.testing.expectError(case[1], (try Result.parse(case[0])).check());
    }
    try std.testing.expectError(error.SamUnknownResult, Result.parse("MAYBE"));
    const missing = try Reply.parse("STREAM STATUS");
    try std.testing.expectError(error.SamMissingResult, missing.result());
}

test "SAM reply: hostile lines reject explicitly" {
    try std.testing.expectError(error.SamEmptyLine, Reply.parse(""));
    try std.testing.expectError(error.SamInvalidLine, Reply.parse("HELLO"));
    try std.testing.expectError(error.SamInvalidLine, Reply.parse("A B =x"));
    try std.testing.expectError(error.SamInvalidLine, Reply.parse("A B K=\"open"));
    try std.testing.expectError(error.SamInvalidLine, Reply.parse("A B K=\"v\"tail"));
    try std.testing.expectError(error.SamInvalidLine, Reply.parse("A B K=\x01"));
    var many: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&many);
    try writer.writeAll("A B");
    for (0..fields_max + 1) |_| try writer.writeAll(" K=V");
    try std.testing.expectError(error.SamTooManyFields, Reply.parse(writer.buffered()));
    var long: [line_bytes_max + 1]u8 = @splat('A');
    try std.testing.expectError(error.SamLineTooLong, Reply.parse(&long));
    var buffer: LineBuffer = .{};
    for (0..line_bytes_max) |_| try std.testing.expect((try buffer.push('x')) == null);
    try std.testing.expectError(error.SamLineTooLong, buffer.push('x'));
    try std.testing.expectEqual(line_bytes_max, (try buffer.push('\n')).?.len);
    try std.testing.expectError(error.SamInvalidLine, buffer.push(0));
}

test "SAM command: libtorrent compatible SESSION CREATE and stream commands" {
    var output: [command_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("HELLO VERSION MIN=3.1 MAX=3.1\n", try hello(&output));
    const tunnels: TunnelOptions = .{ .inbound_quantity = 2 };
    const create = try session_create(.{ .id = "zt1", .tunnels = tunnels }, &output);
    try std.testing.expectEqualStrings("SESSION CREATE STYLE=STREAM ID=zt1 " ++
        "DESTINATION=TRANSIENT " ++
        "SIGNATURE_TYPE=7 i2cp.leaseSetEncType=4,0 inbound.quantity=2 outbound.quantity=3 " ++
        "inbound.length=3 outbound.length=3 inbound.lengthVariance=0 " ++
        "outbound.lengthVariance=0\n", create);
    try std.testing.expectEqualStrings(
        "STREAM CONNECT ID=zt1 DESTINATION=AAAA SILENT=false\n",
        try stream_connect("zt1", "AAAA", &output),
    );
    try std.testing.expectEqualStrings(
        "STREAM ACCEPT ID=zt1 SILENT=false\n",
        try stream_accept("zt1", &output),
    );
    try std.testing.expectEqualStrings("NAMING LOOKUP NAME=ME\n", try naming_lookup("ME", &output));
    try std.testing.expectEqualStrings(
        "DEST GENERATE SIGNATURE_TYPE=7\n",
        try dest_generate(7, &output),
    );
    try std.testing.expectError(error.SamInvalidToken, naming_lookup("a b", &output));
    try std.testing.expectError(error.SamInvalidToken, stream_accept("x\nSESSION", &output));
    try std.testing.expectError(error.SamInvalidToken, stream_connect("x", "", &output));
    try std.testing.expectError(error.SamInvalidOption, session_create(.{
        .id = "x",
        .tunnels = .{ .inbound_quantity = 0 },
    }, &output));
    try std.testing.expectError(error.SamInvalidOption, session_create(.{
        .id = "x",
        .tunnels = .{ .outbound_length = 8 },
    }, &output));
    try std.testing.expectError(error.BufferTooSmall, hello(output[0..4]));
}

test "SAM reply: hello version and accepted destination line" {
    try check_hello(&try Reply.parse("HELLO REPLY RESULT=OK VERSION=3.1"));
    try std.testing.expectError(
        error.SamVersionMismatch,
        check_hello(&try Reply.parse("HELLO REPLY RESULT=OK VERSION=3.0")),
    );
    try std.testing.expectError(
        error.SamNoVersion,
        check_hello(&try Reply.parse("HELLO REPLY RESULT=NOVERSION")),
    );
    const accepted = try parse_accepted("AAAA~-== FROM_PORT=0 TO_PORT=0\n");
    try std.testing.expectEqualStrings("AAAA~-==", accepted.destination);
    try std.testing.expectError(error.SamEmptyLine, parse_accepted("\n"));
    try std.testing.expectError(error.SamInvalidToken, parse_accepted("\x7fAAA"));
}
