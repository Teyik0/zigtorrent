const std = @import("std");
const ice = @import("../ice/types.zig");
const credentials = @import("../ice/credentials.zig");
const identity = @import("../dtls/identity.zig");
const address_policy = @import("../utp/address.zig");
const IpAddress = std.Io.net.IpAddress;

pub const bytes_max = 32768;
pub const line_bytes_max = 1024;
pub const lines_max = 256;
pub const candidates_max = ice.remote_candidates_max;
pub const Kind = enum { offer, answer };
pub const Setup = enum { actpass, active, passive };
pub const Transport = enum { udp, tcp, unsupported };
pub const Span = struct {
    offset: u32,
    length: u32,

    pub fn bytes(self: Span, source: []const u8) []const u8 {
        return source[self.offset..][0..self.length];
    }
};
pub const Candidate = struct {
    foundation: Span,
    host: Span,
    address: ?IpAddress,
    related: ?IpAddress,
    ufrag: ?Span,
    priority: u32,
    component: u16,
    port: u16,
    transport: Transport,
    kind: ?ice.Kind,
};
pub const Description = struct {
    source: []const u8,
    credentials: credentials.Credentials = undefined,
    fingerprint: identity.Fingerprint = undefined,
    mid: Span = undefined,
    setup: Setup = undefined,
    sctp_port: u16 = 0,
    max_message_size: u64 = 65536,
    candidates: [candidates_max]Candidate = undefined,
    candidate_count: u8 = 0,
    trickle: bool = false,
    ice_lite: bool = false,
    end_of_candidates: bool = false,

    pub fn ice_candidate(self: *const Description, index: u8) !ice.Candidate {
        if (index >= self.candidate_count) return error.SdpCandidateIndex;
        const candidate = self.candidates[index];
        if (candidate.transport != .udp) return error.SdpCandidateTransportUnsupported;
        if (candidate.component != 1) return error.SdpCandidateComponentUnsupported;
        const kind = candidate.kind orelse return error.SdpCandidateKindUnsupported;
        const address = candidate.address orelse return error.SdpAddressResolutionRequired;
        try address_policy.validate_peer(address);
        var foundation: u32 = index + 1;
        for (self.candidates[0..index], 0..) |previous, previous_index| {
            if (std.mem.eql(
                u8,
                candidate.foundation.bytes(self.source),
                previous.foundation.bytes(self.source),
            )) {
                foundation = @intCast(previous_index + 1);
                break;
            }
        }
        return .{
            .address = address,
            .foundation = foundation,
            .priority = candidate.priority,
            .kind = kind,
        };
    }

    pub fn send_limit(self: *const Description, local_limit: u32) u32 {
        if (self.max_message_size == 0) return local_limit;
        return @intCast(@min(self.max_message_size, local_limit));
    }
};

const Security = struct {
    ufrag: ?Span = null,
    password: ?Span = null,
    fingerprint: ?identity.Fingerprint = null,
    setup: ?Setup = null,
    options: bool = false,
    connection: bool = false,
};
const Parser = struct {
    result: Description,
    session: Security = .{},
    media: Security = .{},
    bundle: ?Span = null,
    mid: ?Span = null,
    sctp_port: ?u16 = null,
    max_message_size: ?u64 = null,
    header: u4 = 0,
    in_media: bool = false,

    fn span(self: *const Parser, value: []const u8) Span {
        return .{ .offset = @intCast(@intFromPtr(value.ptr) -
            @intFromPtr(self.result.source.ptr)), .length = @intCast(value.len) };
    }

    fn line(self: *Parser, value: []const u8) !void {
        if (value.len < 2 or value[1] != '=' or value[0] < 'a' or value[0] > 'z')
            return error.SdpInvalidLine;
        const body = value[2..];
        if (self.header == 0 and !std.mem.eql(u8, value, "v=0"))
            return error.SdpInvalidHeader;
        switch (value[0]) {
            'v', 'o', 's', 't' => try self.session_line(value[0], body),
            'm' => {
                if (self.in_media) return error.SdpMultipleMediaUnsupported;
                if (self.header != 15) return error.SdpMissingSession;
                try media_line(body);
                self.in_media = true;
            },
            'a' => try self.attribute(body),
            'c' => {
                const security = if (self.in_media) &self.media else &self.session;
                if (security.connection) return error.SdpDuplicateAttribute;
                try connection_line(body);
                security.connection = true;
            },
            else => {},
        }
    }

    fn session_line(self: *Parser, name: u8, body: []const u8) !void {
        if (self.in_media) return error.SdpInvalidHeader;
        const bit: u4 = switch (name) {
            'v' => 1,
            'o' => 2,
            's' => 4,
            't' => 8,
            else => 0,
        };
        if (self.header & bit != 0) return error.SdpDuplicateAttribute;
        switch (name) {
            'v' => if (!std.mem.eql(u8, body, "0")) return error.SdpInvalidHeader,
            'o' => {
                if (self.header != 1) return error.SdpInvalidHeader;
                try origin_line(body);
            },
            's' => if (self.header != 3 or body.len == 0) return error.SdpInvalidHeader,
            't' => {
                if (self.header != 7) return error.SdpInvalidHeader;
                var tokens: [2][]const u8 = undefined;
                if (try split(body, &tokens) != 2) return error.SdpInvalidHeader;
                _ = try decimal(u64, tokens[0], false);
                _ = try decimal(u64, tokens[1], false);
            },
            else => return error.SdpInvalidHeader,
        }
        self.header |= bit;
    }

    fn security_attribute(self: *Parser, name: []const u8, value: []const u8) !bool {
        const fields = if (self.in_media) &self.media else &self.session;
        if (std.mem.eql(u8, name, "ice-ufrag")) {
            try ice_string(value, 4, credentials.ufrag_bytes_max);
            try assign(Span, &fields.ufrag, self.span(value));
        } else if (std.mem.eql(u8, name, "ice-pwd")) {
            try ice_string(value, 22, credentials.password_bytes_max);
            try assign(Span, &fields.password, self.span(value));
        } else if (std.mem.eql(u8, name, "fingerprint")) {
            const fingerprint = try identity.Fingerprint.parse(value);
            try assign(identity.Fingerprint, &fields.fingerprint, fingerprint);
        } else if (std.mem.eql(u8, name, "setup")) {
            const setup = std.meta.stringToEnum(Setup, value) orelse
                return error.SdpSetupUnsupported;
            try assign(Setup, &fields.setup, setup);
        } else if (std.mem.eql(u8, name, "ice-options")) {
            if (fields.options) return error.SdpDuplicateAttribute;
            fields.options = true;
            var tokens: [16][]const u8 = undefined;
            const count = try split(value, &tokens);
            if (count == 0) return error.SdpInvalidAttribute;
            for (tokens[0..count]) |group| {
                var options = std.mem.splitScalar(u8, group, ',');
                for (0..tokens.len) |_| {
                    const option = options.next() orelse break;
                    try token(option, 64);
                    if (std.mem.eql(u8, option, "trickle")) self.result.trickle = true;
                } else return error.SdpTokenLimit;
            }
        } else return false;
        return true;
    }

    fn attribute(self: *Parser, body: []const u8) !void {
        const colon = std.mem.indexOfScalar(u8, body, ':') orelse body.len;
        const name = body[0..colon];
        const value = if (colon == body.len) body[body.len..] else body[colon + 1 ..];
        try token(name, 64);
        if (try self.security_attribute(name, value)) return;
        if (std.mem.eql(u8, name, "ice-lite")) {
            if (self.in_media or colon != body.len) return error.SdpInvalidAttribute;
            if (self.result.ice_lite) return error.SdpDuplicateAttribute;
            self.result.ice_lite = true;
        } else if (std.mem.eql(u8, name, "group")) {
            if (self.in_media) return error.SdpInvalidAttribute;
            if (!std.mem.startsWith(u8, value, "BUNDLE ")) return error.SdpBundleUnsupported;
            const mid = value[7..];
            try token(mid, 64);
            try assign(Span, &self.bundle, self.span(mid));
        } else if (std.mem.eql(u8, name, "inactive") or
            std.mem.eql(u8, name, "ice-mismatch") or std.mem.eql(u8, name, "sctpmap"))
        {
            return error.SdpMediaUnsupported;
        } else if (std.mem.eql(u8, name, "mid") or
            std.mem.eql(u8, name, "sctp-port") or std.mem.eql(u8, name, "max-message-size") or
            std.mem.eql(u8, name, "candidate") or std.mem.eql(u8, name, "end-of-candidates"))
        {
            if (!self.in_media) return error.SdpInvalidAttribute;
            try self.media_attribute(name, value, colon == body.len);
        }
    }

    fn media_attribute(self: *Parser, name: []const u8, value: []const u8, flag: bool) !void {
        if (std.mem.eql(u8, name, "mid")) {
            try token(value, 64);
            try assign(Span, &self.mid, self.span(value));
        } else if (std.mem.eql(u8, name, "sctp-port")) {
            try assign(u16, &self.sctp_port, try decimal(u16, value, true));
        } else if (std.mem.eql(u8, name, "max-message-size")) {
            try assign(u64, &self.max_message_size, try decimal(u64, value, true));
        } else if (std.mem.eql(u8, name, "end-of-candidates")) {
            if (!flag) return error.SdpInvalidAttribute;
            if (self.result.end_of_candidates) return error.SdpDuplicateAttribute;
            self.result.end_of_candidates = true;
        } else {
            if (self.result.end_of_candidates) return error.SdpCandidateAfterEnd;
            if (self.result.candidate_count == candidates_max) return error.SdpCandidatesFull;
            self.result.candidates[self.result.candidate_count] = try self.parse_candidate(value);
            self.result.candidate_count += 1;
        }
    }

    fn parse_candidate(self: *Parser, value: []const u8) !Candidate {
        var tokens: [40][]const u8 = undefined;
        const count = try split(value, &tokens);
        if (count < 8 or count % 2 != 0) return error.SdpInvalidCandidate;
        try ice_string(tokens[0], 1, 32);
        const component = try decimal(u16, tokens[1], false);
        const priority = try decimal(u32, tokens[3], false);
        const port = try decimal(u16, tokens[5], false);
        if (component == 0 or component > 256 or priority == 0 or
            priority > std.math.maxInt(i32) or port == 0 or
            !std.mem.eql(u8, tokens[6], "typ")) return error.SdpInvalidCandidate;
        try token(tokens[2], 32);
        try token(tokens[7], 32);
        const transport: Transport = if (std.ascii.eqlIgnoreCase(tokens[2], "UDP"))
            .udp
        else if (std.ascii.eqlIgnoreCase(tokens[2], "TCP"))
            .tcp
        else
            .unsupported;
        const kind = candidate_kind(tokens[7]);
        const address = try parse_address(tokens[4], port);
        var related_host: ?[]const u8 = null;
        var related_port: ?u16 = null;
        var tcp_type: ?[]const u8 = null;
        var ufrag: ?[]const u8 = null;
        var index: usize = 8;
        while (index < count) : (index += 2) {
            const name = tokens[index];
            const extra = tokens[index + 1];
            try token(name, 64);
            try visible(extra, 256);
            if (std.mem.eql(u8, name, "raddr")) {
                try assign([]const u8, &related_host, extra);
            } else if (std.mem.eql(u8, name, "rport")) {
                try assign(u16, &related_port, try decimal(u16, extra, false));
            } else if (std.mem.eql(u8, name, "tcptype")) {
                try assign([]const u8, &tcp_type, extra);
            } else if (std.mem.eql(u8, name, "ufrag")) {
                try ice_string(extra, 4, credentials.ufrag_bytes_max);
                try assign([]const u8, &ufrag, extra);
            }
        }
        try validate_candidate_extras(.{
            .kind = kind,
            .transport = transport,
            .tcp_type = tcp_type,
            .related_host = related_host,
            .related_port = related_port,
        });
        const related = if (related_host) |host| try parse_address(host, related_port.?) else null;
        if (related_host != null and related == null) return error.SdpRelatedAddressUnsupported;
        return .{
            .foundation = self.span(tokens[0]),
            .host = self.span(tokens[4]),
            .address = address,
            .related = related,
            .ufrag = if (ufrag) |text| self.span(text) else null,
            .priority = priority,
            .component = component,
            .port = port,
            .transport = transport,
            .kind = kind,
        };
    }

    fn finish(self: *Parser, kind: Kind) !Description {
        if (!self.in_media or self.header != 15) return error.SdpMissingMedia;
        if (!self.media.connection and !self.session.connection) return error.SdpMissingConnection;
        const ufrag = self.media.ufrag orelse self.session.ufrag orelse
            return error.SdpMissingCredentials;
        const password = self.media.password orelse self.session.password orelse
            return error.SdpMissingCredentials;
        self.result.credentials = try credentials.Credentials.init(.{
            .ufrag = ufrag.bytes(self.result.source),
            .password = password.bytes(self.result.source),
        });
        self.result.fingerprint = self.media.fingerprint orelse self.session.fingerprint orelse
            return error.SdpMissingFingerprint;
        self.result.setup = self.media.setup orelse self.session.setup orelse
            return error.SdpMissingSetup;
        try validate_setup(kind, self.result.setup);
        self.result.mid = self.mid orelse return error.SdpMissingMid;
        self.result.sctp_port = self.sctp_port orelse return error.SdpMissingSctpPort;
        self.result.max_message_size = self.max_message_size orelse 65536;
        if (self.bundle) |bundle| {
            if (!std.mem.eql(
                u8,
                bundle.bytes(self.result.source),
                self.result.mid.bytes(self.result.source),
            )) return error.SdpBundleMismatch;
        }
        for (self.result.candidates[0..self.result.candidate_count]) |candidate| {
            if (candidate.ufrag) |fragment| {
                if (!std.mem.eql(
                    u8,
                    fragment.bytes(self.result.source),
                    self.result.credentials.ufrag(),
                )) return error.SdpCandidateCredentialsMismatch;
            }
        }
        return self.result;
    }
};

pub fn parse(source: []const u8, kind: Kind) !Description {
    if (source.len == 0 or source.len > bytes_max) return error.SdpSizeLimit;
    if (!std.unicode.utf8ValidateSlice(source)) return error.SdpInvalidText;
    var parser: Parser = .{ .result = .{ .source = source } };
    var offset: usize = 0;
    var count: usize = 0;
    while (offset < source.len) {
        if (count == lines_max) return error.SdpLineLimit;
        const end = std.mem.indexOf(u8, source[offset..], "\r\n") orelse
            return error.SdpTruncatedLine;
        if (end > line_bytes_max) return error.SdpLineSizeLimit;
        const line = source[offset..][0..end];
        for (line) |byte| if (byte < 32 or byte == 127) return error.SdpInvalidText;
        try parser.line(line);
        offset += end + 2;
        count += 1;
    }
    return parser.finish(kind);
}

pub fn validate_answer(offer: *const Description, answer: *const Description) !void {
    try validate_setup(.offer, offer.setup);
    try validate_setup(.answer, answer.setup);
    if (!std.mem.eql(u8, offer.mid.bytes(offer.source), answer.mid.bytes(answer.source)))
        return error.SdpAnswerMidMismatch;
    if (offer.ice_lite and answer.ice_lite) return error.SdpIceLitePairUnsupported;
}

fn assign(comptime T: type, destination: *?T, value: T) !void {
    if (destination.* != null) return error.SdpDuplicateAttribute;
    destination.* = value;
}

fn token(value: []const u8, length_max: usize) !void {
    if (value.len == 0 or value.len > length_max) return error.SdpInvalidToken;
    for (value) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and
            std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`{|}~/", byte) == null)
            return error.SdpInvalidToken;
    }
}

fn visible(value: []const u8, length_max: usize) !void {
    if (value.len == 0 or value.len > length_max) return error.SdpInvalidToken;
    for (value) |byte| if (byte < 33 or byte > 126) return error.SdpInvalidToken;
}

fn ice_string(value: []const u8, length_min: usize, length_max: usize) !void {
    if (value.len < length_min or value.len > length_max) return error.IceInvalidCredentials;
    for (value) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '+' and byte != '/')
            return error.IceInvalidCredentials;
    }
}

fn split(source: []const u8, output: [][]const u8) !usize {
    var iterator = std.mem.splitScalar(u8, source, ' ');
    var count: usize = 0;
    while (iterator.next()) |value| {
        if (value.len == 0) return error.SdpInvalidToken;
        if (count == output.len) return error.SdpTokenLimit;
        output[count] = value;
        count += 1;
    }
    return count;
}

fn decimal(comptime T: type, value: []const u8, canonical: bool) !T {
    if (value.len == 0 or (canonical and value.len > 1 and value[0] == '0'))
        return error.SdpInvalidNumber;
    for (value) |byte| if (!std.ascii.isDigit(byte)) return error.SdpInvalidNumber;
    return std.fmt.parseInt(T, value, 10) catch return error.SdpInvalidNumber;
}

fn origin_line(value: []const u8) !void {
    var tokens: [6][]const u8 = undefined;
    if (try split(value, &tokens) != 6) return error.SdpInvalidHeader;
    try token(tokens[0], 64);
    _ = try decimal(u64, tokens[1], false);
    _ = try decimal(u64, tokens[2], false);
    if (!std.mem.eql(u8, tokens[3], "IN") or
        (!std.mem.eql(u8, tokens[4], "IP4") and !std.mem.eql(u8, tokens[4], "IP6")))
        return error.SdpInvalidHeader;
    _ = try parse_address(tokens[5], 0);
}

fn media_line(value: []const u8) !void {
    var tokens: [4][]const u8 = undefined;
    if (try split(value, &tokens) != 4 or !std.mem.eql(u8, tokens[0], "application") or
        !std.mem.eql(u8, tokens[2], "UDP/DTLS/SCTP") or
        !std.mem.eql(u8, tokens[3], "webrtc-datachannel")) return error.SdpMediaUnsupported;
    if (try decimal(u16, tokens[1], false) == 0) return error.SdpMediaRejected;
}

fn connection_line(value: []const u8) !void {
    var tokens: [3][]const u8 = undefined;
    if (try split(value, &tokens) != 3 or !std.mem.eql(u8, tokens[0], "IN"))
        return error.SdpInvalidConnection;
    const address = (try parse_address(tokens[2], 0)) orelse return error.SdpInvalidConnection;
    if ((address == .ip6 and !std.mem.eql(u8, tokens[1], "IP6")) or
        (address == .ip4 and !std.mem.eql(u8, tokens[1], "IP4"))) return error.SdpInvalidConnection;
    try address_policy.validate_listen(address);
}

fn parse_address(host: []const u8, port: u16) !?IpAddress {
    if (IpAddress.parse(host, port)) |address| return address else |_| {}
    if (std.mem.indexOfAny(u8, host, ":%[]") != null) return error.SdpInvalidAddress;
    if (host.len == 0 or host.len > 253) return error.SdpInvalidAddress;
    var numeric = true;
    for (host) |byte| if (!std.ascii.isDigit(byte) and byte != '.') {
        numeric = false;
    };
    if (numeric) return error.SdpInvalidAddress;
    const name = if (host[host.len - 1] == '.') host[0 .. host.len - 1] else host;
    var labels = std.mem.splitScalar(u8, name, '.');
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > 63 or label[0] == '-' or label[label.len - 1] == '-')
            return error.SdpInvalidAddress;
        for (label) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-')
            return error.SdpInvalidAddress;
    }
    return null;
}

fn candidate_kind(text: []const u8) ?ice.Kind {
    if (std.mem.eql(u8, text, "host")) return .host;
    if (std.mem.eql(u8, text, "srflx")) return .server_reflexive;
    if (std.mem.eql(u8, text, "prflx")) return .peer_reflexive;
    if (std.mem.eql(u8, text, "relay")) return .relay;
    return null;
}

const Extras = struct {
    kind: ?ice.Kind,
    transport: Transport,
    tcp_type: ?[]const u8,
    related_host: ?[]const u8,
    related_port: ?u16,
};

fn validate_candidate_extras(options: Extras) !void {
    if (options.transport == .tcp) {
        const value = options.tcp_type orelse return error.SdpMissingTcpType;
        if (!std.mem.eql(u8, value, "active") and !std.mem.eql(u8, value, "passive") and
            !std.mem.eql(u8, value, "so")) return error.SdpInvalidTcpType;
    } else if (options.tcp_type != null) return error.SdpInvalidTcpType;
    if ((options.related_host == null) != (options.related_port == null))
        return error.SdpRelatedAddressMissing;
    if (options.kind == .host and options.related_host != null) return error.SdpHostRelatedAddress;
    if (options.kind != null and options.kind != .host and options.related_host == null)
        return error.SdpRelatedAddressMissing;
}

fn validate_setup(kind: Kind, setup: Setup) !void {
    if (kind == .offer and setup != .actpass) return error.SdpOfferSetupUnsupported;
    if (kind == .answer and setup == .actpass) return error.SdpAnswerSetupInvalid;
}

pub const LocalCandidate = struct {
    candidate: ice.Candidate,
    related: ?IpAddress = null,
};
pub const EncodeOptions = struct {
    kind: Kind,
    setup: Setup,
    credentials: credentials.Credentials,
    fingerprint: identity.Fingerprint,
    mid: []const u8,
    candidates: []const LocalCandidate,
    session_id: u64,
    session_version: u64 = 1,
    sctp_port: u16 = 5000,
    max_message_size: u32 = 65536,
    trickle: bool = false,
    end_of_candidates: bool = true,
};

pub fn encode(options: EncodeOptions, output: []u8) ![]const u8 {
    try options.credentials.validate_stored();
    try validate_setup(options.kind, options.setup);
    try token(options.mid, 64);
    if (options.candidates.len > ice.local_candidates_max) return error.SdpCandidatesFull;
    if (options.candidates.len == 0 and !options.trickle) return error.SdpNoCandidates;
    if (overlap(output, options.mid) or overlap(output, std.mem.sliceAsBytes(options.candidates)))
        return error.SdpAliasedBuffer;
    for (options.candidates) |candidate| try validate_local(candidate);
    var writer = std.Io.Writer.fixed(output);
    write_description(&writer, options) catch return error.BufferTooSmall;
    return writer.buffered();
}

fn write_description(writer: *std.Io.Writer, options: EncodeOptions) std.Io.Writer.Error!void {
    try writer.print("v=0\r\no=- {d} {d} IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n", .{
        options.session_id, options.session_version,
    });
    try writer.print("a=group:BUNDLE {s}\r\n", .{options.mid});
    if (options.trickle) try writer.writeAll("a=ice-options:trickle\r\n");
    const address: IpAddress = if (options.candidates.len > 0)
        options.candidates[0].candidate.address
    else
        .{ .ip4 = .unspecified(9) };
    try writer.print("m=application {d} UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN {s} ", .{
        address.getPort(), if (address == .ip6) "IP6" else "IP4",
    });
    try write_host(writer, address);
    try writer.print("\r\na=mid:{s}\r\na=ice-ufrag:{s}\r\na=ice-pwd:{s}\r\n", .{
        options.mid, options.credentials.ufrag(), options.credentials.password(),
    });
    var fingerprint: [identity.fingerprint_text_bytes]u8 = undefined;
    const text = options.fingerprint.encode(&fingerprint) catch return error.WriteFailed;
    try writer.print("a=fingerprint:{s}\r\na=setup:{s}\r\n", .{ text, @tagName(options.setup) });
    try writer.print("a=sctp-port:{d}\r\na=max-message-size:{d}\r\n", .{
        options.sctp_port, options.max_message_size,
    });
    for (options.candidates) |candidate| try write_candidate(writer, candidate);
    if (options.end_of_candidates) try writer.writeAll("a=end-of-candidates\r\n");
}

fn write_host(writer: *std.Io.Writer, address: IpAddress) std.Io.Writer.Error!void {
    switch (address) {
        .ip4 => |value| try writer.print("{d}.{d}.{d}.{d}", .{
            value.bytes[0], value.bytes[1], value.bytes[2], value.bytes[3],
        }),
        .ip6 => |value| {
            const unresolved: std.Io.net.Ip6Address.Unresolved = .{
                .bytes = value.bytes,
                .interface_name = null,
            };
            try writer.print("{f}", .{unresolved});
        },
    }
}

fn write_candidate(writer: *std.Io.Writer, local: LocalCandidate) std.Io.Writer.Error!void {
    const candidate = local.candidate;
    try writer.print("a=candidate:{d} 1 UDP {d} ", .{
        candidate.foundation, candidate.priority,
    });
    try write_host(writer, candidate.address);
    const kind = switch (candidate.kind) {
        .host => "host",
        .server_reflexive => "srflx",
        .peer_reflexive => "prflx",
        .relay => "relay",
    };
    try writer.print(" {d} typ {s}", .{ candidate.address.getPort(), kind });
    if (local.related) |related| {
        try writer.writeAll(" raddr ");
        try write_host(writer, related);
        try writer.print(" rport {d}", .{related.getPort()});
    }
    try writer.writeAll("\r\n");
}

fn validate_local(local: LocalCandidate) !void {
    const candidate = local.candidate;
    try address_policy.validate_peer(candidate.address);
    if (candidate.priority == 0 or candidate.priority > std.math.maxInt(i32))
        return error.IceInvalidPriority;
    if ((candidate.kind == .host) != (local.related == null))
        return error.SdpRelatedAddressMissing;
    if (local.related) |address| {
        try address_policy.validate_listen(address);
    }
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

const fixture_fingerprint = "sha-256 " ++ "01:01:01:01:01:01:01:01:" ++
    "01:01:01:01:01:01:01:01:" ++ "01:01:01:01:01:01:01:01:" ++
    "01:01:01:01:01:01:01:01";
const fixture_header = "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n";
const fixture_media = "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" ++
    "c=IN IP4 0.0.0.0\r\na=mid:0\r\na=ice-ufrag:abcd\r\n" ++
    "a=ice-pwd:abcdefghijklmnopqrstuv\r\na=fingerprint:" ++ fixture_fingerprint ++
    "\r\na=setup:actpass\r\na=sctp-port:5000\r\n";
const fixture = fixture_header ++ "a=group:BUNDLE 0\r\n" ++ fixture_media;

fn fixture_options() !EncodeOptions {
    return .{
        .kind = .offer,
        .setup = .actpass,
        .credentials = try credentials.Credentials.init(.{
            .ufrag = "abcd",
            .password = "abcdefghijklmnopqrstuv",
        }),
        .fingerprint = .{ .hash = @splat(1) },
        .mid = "0",
        .candidates = &.{},
        .session_id = 1,
        .trickle = true,
    };
}

test "SDP: browser profile inherits security and media values override session values" {
    const inherited = fixture_header ++ "a=ice-ufrag:EFGH\r\n" ++
        "a=ice-pwd:ABCDEFGHIJKLMNOPQRSTUV\r\na=fingerprint:" ++ fixture_fingerprint ++
        "\r\na=setup:actpass\r\na=ice-lite\r\na=ice-options:trickle ice2\r\n" ++ fixture_media;
    const parsed = try parse(inherited, .offer);
    try std.testing.expectEqualStrings("abcd", parsed.credentials.ufrag());
    try std.testing.expectEqualStrings("abcdefghijklmnopqrstuv", parsed.credentials.password());
    try std.testing.expectEqual(Setup.actpass, parsed.setup);
    try std.testing.expectEqual(@as(u16, 5000), parsed.sctp_port);
    try std.testing.expectEqual(@as(u64, 65536), parsed.max_message_size);
    try std.testing.expect(parsed.trickle and parsed.ice_lite);
    try std.testing.expectEqualStrings("0", parsed.mid.bytes(parsed.source));
    try std.testing.expectEqualSlices(u8, &(@as([32]u8, @splat(1))), &parsed.fingerprint.hash);
}

test "SDP: libdatachannel comma separated ice options parse and empty options reject" {
    const comma = fixture_header ++ "a=group:BUNDLE 0\r\na=ice-options:ice2,trickle\r\n" ++
        fixture_media;
    const parsed = try parse(comma, .offer);
    try std.testing.expect(parsed.trickle);
    const empty = fixture_header ++ "a=ice-options:ice2,,trickle\r\n" ++ fixture_media;
    try std.testing.expectError(error.SdpInvalidToken, parse(empty, .offer));
}

test "SDP: UDP IP foundations related endpoints and extension pairs admit explicitly" {
    const source = fixture ++
        "a=candidate:alpha 1 UDP 2130706431 192.0.2.1 5000 typ host generation 0\r\n" ++
        "a=candidate:alpha 1 udp 2130706430 2001:db8::1 5001 typ host ufrag abcd\r\n" ++
        "a=candidate:beta 1 UDP 16777215 2001:db8::2 5002 typ relay " ++
        "raddr :: rport 9 network-cost 10\r\na=end-of-candidates\r\n";
    const parsed = try parse(source, .offer);
    try std.testing.expectEqual(@as(u8, 3), parsed.candidate_count);
    const first = try parsed.ice_candidate(0);
    const second = try parsed.ice_candidate(1);
    const third = try parsed.ice_candidate(2);
    try std.testing.expectEqual(first.foundation, second.foundation);
    try std.testing.expect(first.foundation != third.foundation);
    try std.testing.expectEqual(ice.Kind.relay, third.kind);
    try std.testing.expectEqual(@as(u16, 5002), third.address.getPort());
    try std.testing.expectEqualStrings("alpha", parsed.candidates[0].foundation.bytes(source));
    try std.testing.expect(parsed.end_of_candidates);
}

test "SDP: TCP DNS component and unknown candidate types retain explicit admission errors" {
    const source = fixture ++
        "a=candidate:1 1 TCP 123 192.0.2.1 9 typ host tcptype active\r\n" ++
        "a=candidate:2 1 UDP 124 peer.local 5000 typ host\r\n" ++
        "a=candidate:3 2 UDP 125 192.0.2.1 5001 typ host\r\n" ++
        "a=candidate:4 1 UDP 126 192.0.2.1 5002 typ future\r\n";
    const parsed = try parse(source, .offer);
    try std.testing.expectError(error.SdpCandidateTransportUnsupported, parsed.ice_candidate(0));
    try std.testing.expectError(error.SdpAddressResolutionRequired, parsed.ice_candidate(1));
    try std.testing.expectError(error.SdpCandidateComponentUnsupported, parsed.ice_candidate(2));
    try std.testing.expectError(error.SdpCandidateKindUnsupported, parsed.ice_candidate(3));
    try std.testing.expectError(error.SdpCandidateIndex, parsed.ice_candidate(4));
}

test "SDP: canonical message limits default infinity and asymmetric send budget" {
    const normal = try parse(fixture, .offer);
    const unlimited = try parse(fixture ++ "a=max-message-size:0\r\n", .offer);
    const small = try parse(fixture ++ "a=max-message-size:100\r\n", .offer);
    try std.testing.expectEqual(@as(u32, 65536), normal.send_limit(100000));
    try std.testing.expectEqual(@as(u32, 65536), unlimited.send_limit(65536));
    try std.testing.expectEqual(@as(u32, 100), small.send_limit(65536));
    try std.testing.expectError(
        error.SdpInvalidNumber,
        parse(fixture ++ "a=max-message-size:01\r\n", .offer),
    );
    try std.testing.expectError(
        error.SdpInvalidNumber,
        parse(fixture ++ "a=max-message-size:18446744073709551616\r\n", .offer),
    );
}

test "SDP: duplicate credentials ports and mandatory security reject" {
    inline for (.{
        "a=ice-ufrag:zzzz\r\n",
        "a=ice-pwd:abcdefghijklmnopqrstuv\r\n",
        "a=sctp-port:5000\r\n",
        "a=mid:0\r\n",
        "a=setup:active\r\n",
        "a=fingerprint:" ++ fixture_fingerprint ++ "\r\n",
    }) |duplicate| {
        try std.testing.expectError(
            error.SdpDuplicateAttribute,
            parse(fixture ++ duplicate, .offer),
        );
    }
    try std.testing.expectError(error.SdpMissingCredentials, parse(fixture_header ++
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\n", .offer));
    try std.testing.expectError(
        error.SdpBundleMismatch,
        parse(fixture_header ++ "a=group:BUNDLE other\r\n" ++ fixture_media, .offer),
    );
    try std.testing.expectError(
        error.SdpMultipleMediaUnsupported,
        parse(fixture ++ fixture_media, .offer),
    );
}

test "SDP: candidate validation rejects malformed fields and semantic conflicts" {
    inline for (.{
        "a=candidate:1 0 UDP 1 192.0.2.1 1 typ host\r\n",
        "a=candidate:1 1 UDP 0 192.0.2.1 1 typ host\r\n",
        "a=candidate:1 1 UDP 2147483648 192.0.2.1 1 typ host\r\n",
        "a=candidate:1 1 UDP 1 192.0.2.1 0 typ host\r\n",
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ host generation\r\n",
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ relay\r\n",
        "a=candidate:1 1 TCP 1 192.0.2.1 1 typ host\r\n",
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ host tcptype active\r\n",
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ host raddr 192.0.2.2 rport 1\r\n",
        "a=candidate:1 1 UDP 1 [::1] 1 typ host\r\n",
    }) |suffix| {
        if (parse(fixture ++ suffix, .offer)) |_| return error.InvalidCandidateAccepted else |_| {}
    }
    const unsafe = try parse(fixture ++ "a=candidate:1 1 UDP 1 224.0.0.1 1 typ host\r\n", .offer);
    try std.testing.expectError(error.UnsupportedPeerAddress, unsafe.ice_candidate(0));
}

test "SDP: output roundtrip exact CRLF IPv6 relay and setup errors" {
    var options = try fixture_options();
    options.kind = .answer;
    options.setup = .passive;
    options.trickle = false;
    const candidates: [1]LocalCandidate = .{.{
        .candidate = .{
            .address = try IpAddress.parse("2001:db8::1", 5000),
            .kind = .relay,
            .priority = 16777215,
        },
        .related = try IpAddress.parse("::", 9),
    }};
    options.candidates = &candidates;
    var output: [2048]u8 = undefined;
    const encoded = try encode(options, &output);
    const parsed = try parse(encoded, .answer);
    try std.testing.expectEqual(Setup.passive, parsed.setup);
    try std.testing.expectEqual(ice.Kind.relay, (try parsed.ice_candidate(0)).kind);
    try std.testing.expect(std.mem.endsWith(
        u8,
        encoded,
        "a=candidate:1 1 UDP 16777215 2001:db8::1 5000 typ relay raddr :: rport 9\r\n" ++
            "a=end-of-candidates\r\n",
    ));
    try std.testing.expectError(error.SdpAnswerSetupInvalid, parse(fixture, .answer));
    options.setup = .actpass;
    try std.testing.expectError(error.SdpAnswerSetupInvalid, encode(options, &output));
}

test "SDP: bounded output alias candidate line input and line count limits" {
    var options = try fixture_options();
    var output: [bytes_max + 1]u8 = undefined;
    const encoded = try encode(options, &output);
    try std.testing.expectError(
        error.BufferTooSmall,
        encode(options, output[0 .. encoded.len - 1]),
    );
    options.mid = output[0..1];
    output[0] = '0';
    try std.testing.expectError(error.SdpAliasedBuffer, encode(options, &output));
    @memset(&output, 'x');
    try std.testing.expectError(error.SdpSizeLimit, parse(&output, .offer));
    var writer = std.Io.Writer.fixed(&output);
    try writer.writeAll(fixture);
    for (0..candidates_max + 1) |_| try writer.writeAll(
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ host\r\n",
    );
    try std.testing.expectError(error.SdpCandidatesFull, parse(writer.buffered(), .offer));
    writer = std.Io.Writer.fixed(&output);
    try writer.writeAll(fixture);
    for (0..lines_max) |_| try writer.writeAll("a=unknown:value\r\n");
    try std.testing.expectError(error.SdpLineLimit, parse(writer.buffered(), .offer));
}

test "SDP: every truncated prefix and hostile input remains bounded" {
    for (0..fixture.len) |length| {
        if (parse(fixture[0..length], .offer)) |_| return error.TruncatedSdpAccepted else |_| {}
    }
    try std.testing.fuzz({}, struct {
        fn run(_: void, input: *std.testing.Smith) anyerror!void {
            var buffer: [bytes_max]u8 = undefined;
            const length = input.slice(&buffer);
            _ = parse(buffer[0..length], .offer) catch {};
        }
    }.run, .{});
}

test "SDP: missing colons empty credentials and candidate generation mismatches reject" {
    try std.testing.expectError(
        error.IceInvalidCredentials,
        parse(fixture ++ "a=ice-ufrag\r\n", .offer),
    );
    try std.testing.expectError(
        error.IceInvalidCredentials,
        parse(fixture ++ "a=ice-pwd:\r\n", .offer),
    );
    try std.testing.expectError(error.SdpCandidateCredentialsMismatch, parse(fixture ++
        "a=candidate:1 1 UDP 1 192.0.2.1 1 typ host ufrag zzzz\r\n", .offer));
    try std.testing.expectError(
        error.SdpInvalidText,
        parse(fixture ++ "a=unknown:\x00\r\n", .offer),
    );
}

test "SDP: structured mutations preserve parser and encoder bounds" {
    try std.testing.fuzz({}, fuzz_structured, .{});
}

fn fuzz_structured(_: void, smith: *std.testing.Smith) !void {
    var source: [bytes_max]u8 = undefined;
    const suffixes = [_][]const u8{
        "a=candidate:alpha 1 UDP 2130706431 192.0.2.1 5000 typ host ufrag abcd\r\n",
        "a=candidate:beta 1 UDP 16777215 2001:db8::1 5001 typ relay raddr :: rport 9\r\n",
        "a=max-message-size:0\r\n",
        "a=ice-ufrag\r\n",
    };
    const suffix = suffixes[smith.index(suffixes.len)];
    @memcpy(source[0..fixture.len], fixture);
    @memcpy(source[fixture.len..][0..suffix.len], suffix);
    var length = fixture.len + suffix.len;
    for (0..smith.index(9)) |_| {
        const offset = smith.index(length);
        source[offset] = smith.value(u8);
    }
    if (smith.value(bool)) length = smith.index(length + 1);
    const description_kind: Kind = if (smith.value(bool)) .offer else .answer;
    const parsed = parse(source[0..length], description_kind) catch return;
    for (0..parsed.candidate_count) |index| {
        const candidate = parsed.ice_candidate(@intCast(index)) catch continue;
        try std.testing.expect(candidate.priority > 0);
        try std.testing.expect(candidate.priority <= std.math.maxInt(i32));
        try address_policy.validate_peer(candidate.address);
    }
    var options = try fixture_options();
    options.mid = parsed.mid.bytes(parsed.source);
    options.max_message_size = smith.value(u32);
    var output: [2048]u8 = undefined;
    const encoded = try encode(options, &output);
    const roundtrip = try parse(encoded, .offer);
    try std.testing.expectEqual(@as(u64, options.max_message_size), roundtrip.max_message_size);
}

test "SDP: answer binds the original media identifier and setup roles" {
    var options = try fixture_options();
    var first_buffer: [2048]u8 = undefined;
    var second_buffer: [2048]u8 = undefined;
    const first = try parse(try encode(options, &first_buffer), .offer);
    options.kind = .answer;
    options.setup = .active;
    var second = try parse(try encode(options, &second_buffer), .answer);
    try validate_answer(&first, &second);
    second.setup = .actpass;
    try std.testing.expectError(error.SdpAnswerSetupInvalid, validate_answer(&first, &second));
    options.mid = "other";
    second = try parse(try encode(options, &second_buffer), .answer);
    try std.testing.expectError(error.SdpAnswerMidMismatch, validate_answer(&first, &second));
}
