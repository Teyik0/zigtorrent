const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const module = @import("port_mapping.zig");
const soap = @import("../upnp/soap.zig");
const external_module = @import("../tracker/external_address.zig");
const engine_module = @import("engine.zig");

const lease_seconds_granted = 2;

fn natpmp_external_port(port: u16) u16 {
    return if (port <= std.math.maxInt(u16) - 10000) port + 10000 else port - 10000;
}

fn epoch_seconds(io: Io) u32 {
    return @intCast(@divTrunc(Io.Clock.boot.now(io).toMilliseconds(), 1000) + 100);
}

const NatPmpGateway = struct {
    socket: Io.net.Socket,
    external_address: [4]u8 = .{ 203, 0, 113, 9 },
    mappings: [2]std.atomic.Value(u32) = @splat(.init(0)),
    deletions: [2]std.atomic.Value(u32) = @splat(.init(0)),
    pcp_refusals: std.atomic.Value(u32) = .init(0),

    fn init(io: Io) !NatPmpGateway {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn run(self: *NatPmpGateway, io: Io) !void {
        var bytes: [32]u8 = undefined;
        while (true) {
            const packet = try self.socket.receive(io, &bytes);
            if (packet.data.len >= 2 and packet.data[0] == 2) {
                _ = self.pcp_refusals.fetchAdd(1, .acq_rel);
                var refusal: [8]u8 = .{ 0, 128 + packet.data[1], 0, 1, 0, 0, 0, 0 };
                std.mem.writeInt(u32, refusal[4..8], epoch_seconds(io), .big);
                try self.socket.send(io, &packet.from, &refusal);
                continue;
            }
            if (packet.data.len < 2 or packet.data[0] != 0) continue;
            var response: [16]u8 = @splat(0);
            response[1] = 128 + packet.data[1];
            std.mem.writeInt(u32, response[4..8], epoch_seconds(io), .big);
            if (packet.data[1] == 0 and packet.data.len == 2) {
                @memcpy(response[8..12], &self.external_address);
                try self.socket.send(io, &packet.from, response[0..12]);
                continue;
            }
            if (packet.data.len != 12 or packet.data[1] == 0 or packet.data[1] > 2) continue;
            const index = packet.data[1] - 1;
            @memcpy(response[8..10], packet.data[4..6]);
            if (std.mem.readInt(u32, packet.data[8..12], .big) == 0) {
                _ = self.deletions[index].fetchAdd(1, .acq_rel);
            } else {
                _ = self.mappings[index].fetchAdd(1, .acq_rel);
                const port = std.mem.readInt(u16, packet.data[4..6], .big);
                std.mem.writeInt(u16, response[10..12], natpmp_external_port(port), .big);
                std.mem.writeInt(u32, response[12..16], lease_seconds_granted, .big);
            }
            try self.socket.send(io, &packet.from, &response);
        }
    }
};

const PcpGateway = struct {
    socket: Io.net.Socket,
    mappings: [2]std.atomic.Value(u32) = @splat(.init(0)),
    deletions: [2]std.atomic.Value(u32) = @splat(.init(0)),

    fn init(io: Io) !PcpGateway {
        return init_at(io, .{ .ip4 = .loopback(0) });
    }

    fn init_at(io: Io, address: Io.net.IpAddress) !PcpGateway {
        return .{ .socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn run(self: *PcpGateway, io: Io) !void {
        var bytes: [128]u8 = undefined;
        while (true) {
            const packet = try self.socket.receive(io, &bytes);
            if (packet.data.len != 60 or packet.data[0] != 2 or packet.data[1] != 1) continue;
            const index: usize = if (packet.data[36] == 17) 0 else 1;
            var response: [60]u8 = @splat(0);
            response[0] = 2;
            response[1] = 129;
            std.mem.writeInt(u32, response[8..12], epoch_seconds(io), .big);
            @memcpy(response[24..60], packet.data[24..60]);
            const lifetime = std.mem.readInt(u32, packet.data[4..8], .big);
            if (lifetime == 0) {
                _ = self.deletions[index].fetchAdd(1, .acq_rel);
            } else {
                _ = self.mappings[index].fetchAdd(1, .acq_rel);
                std.mem.writeInt(u32, response[4..8], lease_seconds_granted, .big);
                const port = std.mem.readInt(u16, packet.data[40..42], .big);
                std.mem.writeInt(u16, response[42..44], port + 20000, .big);
                const mapped_ipv4 = packet.data[18] == 255 and packet.data[19] == 255;
                response[44..60].* = if (mapped_ipv4)
                    .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 203, 0, 113, 7 }
                else
                    .{ 0x20, 1, 0xd, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7 };
            }
            try self.socket.send(io, &packet.from, &response);
        }
    }
};

const IgdEntry = struct {
    internal_port: u16 = 0,
    external_port: u16 = 0,
    lease_seconds: u32 = 0,
};

const Igd = struct {
    server: Io.net.Server,
    entries: [2]?IgdEntry = @splat(null),
    adds: [2]std.atomic.Value(u32) = @splat(.init(0)),
    deletions: [2]std.atomic.Value(u32) = @splat(.init(0)),
    failures: std.atomic.Value(u32) = .init(0),
    conflicts: std.atomic.Value(u32) = .init(0),
    lease_rejections: std.atomic.Value(u32) = .init(0),
    reject_finite_lease: bool = false,
    conflict_port: u16 = 0,
    request: [16384]u8 = undefined,
    response: [4096]u8 = undefined,
    body: [2048]u8 = undefined,

    const service_type = "urn:schemas-upnp-org:service:WANIPConnection:1";
    const description = "<?xml version=\"1.0\"?><root><device><serviceList><service>" ++
        "<serviceType>" ++ service_type ++ "</serviceType>" ++
        "<controlURL>/control</controlURL></service></serviceList></device></root>";

    fn init(io: Io) !Igd {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .server = try address.listen(io, .{ .reuse_address = true }) };
    }

    fn run(self: *Igd, io: Io) !void {
        while (true) {
            const stream = try self.server.accept(io);
            defer stream.close(io);
            self.serve(io, stream) catch |err| {
                if (err == error.Canceled) return err;
                _ = self.failures.fetchAdd(1, .acq_rel);
            };
        }
    }

    fn serve(self: *Igd, io: Io, stream: Io.net.Stream) !void {
        const request = try read_request(io, stream, &self.request);
        const header_end = std.mem.indexOf(u8, request, "\r\n\r\n").? + 4;
        if (std.mem.startsWith(u8, request, "GET /description.xml "))
            return write_response(io, stream, 200, description, &self.response);
        if (!std.mem.startsWith(u8, request, "POST /control ")) return error.UnexpectedRequest;
        const marker = "#";
        const action_start = std.mem.indexOf(u8, request[0..header_end], marker).? + 1;
        const action_end = std.mem.indexOfScalarPos(u8, request, action_start, '"').?;
        const action = request[action_start..action_end];
        const payload = request[header_end..];
        const result = try self.dispatch(action, payload);
        try write_response(io, stream, result.status, result.body, &self.response);
    }

    const Reply = struct { status: u16, body: []const u8 };

    fn dispatch(self: *Igd, action: []const u8, payload: []const u8) !Reply {
        if (std.mem.eql(u8, action, "GetExternalIPAddress")) return self.reply(
            "<NewExternalIPAddress>203.0.113.5</NewExternalIPAddress>",
        );
        const protocol = try soap.field(payload, "NewProtocol");
        const index: usize = if (std.mem.eql(u8, protocol, "UDP")) 0 else 1;
        const external = try std.fmt.parseInt(u16, try soap.field(payload, "NewExternalPort"), 10);
        if (std.mem.eql(u8, action, "AddPortMapping")) return self.add(index, external, payload);
        const entry = self.entries[index] orelse return self.fault(714);
        if (entry.external_port != external) return self.fault(714);
        if (std.mem.eql(u8, action, "DeletePortMapping")) {
            self.entries[index] = null;
            _ = self.deletions[index].fetchAdd(1, .acq_rel);
            return self.reply("");
        }
        const template = "<NewInternalPort>{d}</NewInternalPort>" ++
            "<NewInternalClient>127.0.0.1</NewInternalClient><NewEnabled>1</NewEnabled>" ++
            "<NewPortMappingDescription>owner</NewPortMappingDescription>" ++
            "<NewLeaseDuration>{d}</NewLeaseDuration>";
        const fields = try std.fmt.bufPrint(&self.response, template, .{
            entry.internal_port, entry.lease_seconds,
        });
        return self.reply(fields);
    }

    fn add(self: *Igd, index: usize, external: u16, payload: []const u8) !Reply {
        const lease_text = try soap.field(payload, "NewLeaseDuration");
        const lease = try std.fmt.parseInt(u32, lease_text, 10);
        if (self.reject_finite_lease and lease != 0) {
            _ = self.lease_rejections.fetchAdd(1, .acq_rel);
            return self.fault(725);
        }
        if (external == self.conflict_port) {
            _ = self.conflicts.fetchAdd(1, .acq_rel);
            return self.fault(718);
        }
        const port = try soap.field(payload, "NewInternalPort");
        self.entries[index] = .{
            .internal_port = try std.fmt.parseInt(u16, port, 10),
            .external_port = external,
            .lease_seconds = if (lease == 0) 0 else lease_seconds_granted,
        };
        _ = self.adds[index].fetchAdd(1, .acq_rel);
        return self.reply("");
    }

    fn reply(self: *Igd, fields: []const u8) !Reply {
        const body = try std.fmt.bufPrint(
            &self.body,
            soap.envelope_start ++ "<u:Response>{s}</u:Response>" ++ soap.envelope_end,
            .{fields},
        );
        return .{ .status = 200, .body = body };
    }

    fn fault(self: *Igd, code: u16) !Reply {
        const body = try std.fmt.bufPrint(&self.body, soap.envelope_start ++
            "<s:Fault><detail><UPnPError><errorCode>{d}</errorCode></UPnPError></detail>" ++
            "</s:Fault>" ++ soap.envelope_end, .{code});
        return .{ .status = 500, .body = body };
    }
};

const SsdpResponder = struct {
    socket: Io.net.Socket,
    location: []const u8,
    searches: std.atomic.Value(u32) = .init(0),

    fn run(self: *SsdpResponder, io: Io) !void {
        var bytes: [1024]u8 = undefined;
        var response: [512]u8 = undefined;
        while (true) {
            const packet = try self.socket.receive(io, &bytes);
            if (!std.mem.startsWith(u8, packet.data, "M-SEARCH * HTTP/1.1\r\n")) continue;
            if (self.searches.fetchAdd(1, .acq_rel) != 0) continue;
            const text = try std.fmt.bufPrint(&response, "HTTP/1.1 200 OK\r\n" ++
                "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n" ++
                "USN: uuid:fake-igd::urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n" ++
                "LOCATION: {s}\r\n\r\n", .{self.location});
            try self.socket.send(io, &packet.from, text);
        }
    }
};

fn timeout_after(io: Io, milliseconds: i64) Io.Timeout {
    const finish = Io.Clock.boot.now(io).nanoseconds + milliseconds * std.time.ns_per_ms;
    return .{ .deadline = .{ .clock = .boot, .raw = .{ .nanoseconds = finish } } };
}

fn read_request(io: Io, stream: Io.net.Stream, buffer: []u8) ![]const u8 {
    const timeout = timeout_after(io, 3000);
    var length: usize = 0;
    while (length < buffer.len) {
        var slices = [_][]u8{buffer[length..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout);
        const received = try result.net_read;
        if (received.data_len == 0) return error.EndOfStream;
        length += received.data_len;
        const request = buffer[0..length];
        const header_end = (std.mem.indexOf(u8, request, "\r\n\r\n") orelse continue) + 4;
        const key = "Content-Length: ";
        const start = std.mem.indexOf(u8, request[0..header_end], key) orelse return request;
        const end = std.mem.indexOfScalarPos(u8, request, start, '\r').?;
        const body_len = try std.fmt.parseInt(usize, request[start + key.len .. end], 10);
        if (length >= header_end + body_len) return request;
    }
    return error.RequestTooLarge;
}

fn write_response(
    io: Io,
    stream: Io.net.Stream,
    status: u16,
    body: []const u8,
    buffer: []u8,
) !void {
    const reason = if (status == 200) "OK" else "Internal Server Error";
    const bytes = try std.fmt.bufPrint(buffer, "HTTP/1.1 {d} {s}\r\nContent-Length: {d}\r\n" ++
        "Connection: close\r\n\r\n{s}", .{ status, reason, body.len, body });
    const timeout = timeout_after(io, 3000);
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn wait_for(
    service: *module.Service,
    io: Io,
    predicate: *const fn (module.Snapshot) bool,
) !module.Snapshot {
    const end = Io.Clock.boot.now(io).toMilliseconds() + 15000;
    while (Io.Clock.boot.now(io).toMilliseconds() < end) {
        const value = try service.snapshot(io);
        if (predicate(value)) return value;
        try io.sleep(.fromMilliseconds(10), .boot);
    }
    return error.Timeout;
}

fn all_mapped(value: module.Snapshot) bool {
    for (value.providers) |status| {
        if (status.enabled and status.phase != .mapped) return false;
    }
    return value.phase == .mapped;
}

fn renewed(value: module.Snapshot) bool {
    return all_mapped(value) and value.renewals >= 2;
}

fn voted(value: module.Snapshot) bool {
    return value.votes_published + value.vote_failures != 0;
}

fn loopback_config(tcp_port: u16, udp_port: u16) module.Config {
    return .{
        .gateway = .{ .ip4 = .loopback(1) },
        .local_address = .{ .ip4 = .loopback(0) },
        .tcp_port = tcp_port,
        .udp_port = udp_port,
        .enable_pcp = false,
        .enable_upnp = false,
    };
}

test "port mapping: NAT-PMP and PCP map both protocols vote and delete on stop" {
    const io = std.testing.io;
    var natpmp_gateway = try NatPmpGateway.init(io);
    defer natpmp_gateway.socket.close(io);
    var pcp_gateway = try PcpGateway.init(io);
    defer pcp_gateway.socket.close(io);
    var natpmp_remote = try io.concurrent(NatPmpGateway.run, .{ &natpmp_gateway, io });
    defer natpmp_remote.cancel(io) catch {};
    var pcp_remote = try io.concurrent(PcpGateway.run, .{ &pcp_gateway, io });
    defer pcp_remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var shared: external_module.ExternalAddress = .{};
    var config = loopback_config(6882, 6881);
    config.local_address = .{ .ip4 = .loopback(0) };
    config.enable_pcp = true;
    config.strategy = .parallel;
    config.natpmp_port = natpmp_gateway.socket.address.getPort();
    config.pcp_port = pcp_gateway.socket.address.getPort();
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, &shared);
    try std.testing.expectError(
        error.PortMappingAlreadyRunning,
        service.start(io, config, &shared),
    );
    const mapped = try wait_for(service, io, renewed);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 9 }, &mapped.external_address.?);
    const natpmp_status = mapped.providers[0];
    try std.testing.expectEqual(@as(u16, 16881), natpmp_status.mappings[0].?.external_port);
    try std.testing.expectEqual(@as(u16, 16882), natpmp_status.mappings[1].?.external_port);
    const pcp_status = mapped.providers[1];
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 7 }, &pcp_status.external_address.?);
    try std.testing.expectEqual(@as(u16, 26882), pcp_status.mappings[1].?.external_port);
    try std.testing.expect(!mapped.providers[2].enabled);
    try std.testing.expect(mapped.votes_published >= 2);
    const stopped = try service.stop(io);
    try std.testing.expectEqual(module.Phase.stopped, stopped.phase);
    try std.testing.expect(stopped.external_address == null);
    for (stopped.providers[0..2]) |status| {
        try std.testing.expect(status.cleanup_failure == null);
        try std.testing.expect(status.mappings[0] == null and status.mappings[1] == null);
    }
    for (0..2) |index| {
        try std.testing.expectEqual(@as(u32, 1), natpmp_gateway.deletions[index].load(.acquire));
        try std.testing.expectEqual(@as(u32, 1), pcp_gateway.deletions[index].load(.acquire));
    }
    try std.testing.expectEqual(module.Phase.stopped, (try service.snapshot(io)).phase);
}

test "port mapping: NAT-PMP external address reaches the shared tally only when public" {
    const io = std.testing.io;
    var gateway = try NatPmpGateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(NatPmpGateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var shared: external_module.ExternalAddress = .{};
    var config = loopback_config(0, 6881);
    config.natpmp_port = gateway.socket.address.getPort();
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, &shared);
    _ = try wait_for(service, io, voted);
    const leader = (try shared.leader(io, .ipv4)).?;
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 9 }, &leader.address.ipv4);
    _ = try service.stop(io);
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[0].load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), gateway.mappings[1].load(.acquire));
    gateway.external_address = .{ 192, 168, 1, 1 };
    var private: external_module.ExternalAddress = .{};
    _ = try service.start(io, config, &private);
    const refused = try wait_for(service, io, voted);
    try std.testing.expectEqual(@as(u64, 0), refused.votes_published);
    try std.testing.expectEqual(error.PortMappingPrivateAddress, refused.last_vote_failure.?);
    try std.testing.expect(try private.leader(io, .ipv4) == null);
}

test "port mapping: UPnP IGD adds refreshes and deletes owned mappings" {
    const io = std.testing.io;
    const igd = try std.testing.allocator.create(Igd);
    defer std.testing.allocator.destroy(igd);
    igd.* = try Igd.init(io);
    defer igd.server.deinit(io);
    var remote = try io.concurrent(Igd.run, .{ igd, io });
    defer remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var url_bytes: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_bytes, "http://127.0.0.1:{d}/description.xml", .{
        igd.server.socket.address.getPort(),
    });
    var shared: external_module.ExternalAddress = .{};
    var config = loopback_config(6882, 6881);
    config.local_address = .{ .ip4 = .loopback(0) };
    config.enable_natpmp = false;
    config.enable_upnp = true;
    config.upnp_description_url = url;
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, &shared);
    const mapped = try wait_for(service, io, renewed);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 5 }, &mapped.external_address.?);
    try std.testing.expectEqual(@as(u16, 6881), mapped.providers[2].mappings[0].?.external_port);
    try std.testing.expectEqual(@as(u16, 6882), mapped.providers[2].mappings[1].?.external_port);
    for (0..2) |index| try std.testing.expect(igd.adds[index].load(.acquire) >= 2);
    const leader = (try shared.leader(io, .ipv4)).?;
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 5 }, &leader.address.ipv4);
    const stopped = try service.stop(io);
    try std.testing.expect(stopped.providers[2].cleanup_failure == null);
    for (0..2) |index| {
        try std.testing.expectEqual(@as(u32, 1), igd.deletions[index].load(.acquire));
        try std.testing.expect(igd.entries[index] == null);
    }
    try std.testing.expectEqual(@as(u32, 0), igd.failures.load(.acquire));
}

test "port mapping: unreachable UPnP origin is a provider admission failure" {
    const io = std.testing.io;
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 0);
    config.enable_natpmp = false;
    config.enable_upnp = true;
    config.upnp_description_url = "http://127.0.0.2:1/description.xml";
    try std.testing.expectError(error.GatewayAddressMismatch, service.start(io, config, null));
    try std.testing.expectEqual(module.Phase.stopped, (try service.snapshot(io)).phase);
}

fn natpmp_mapped(value: module.Snapshot) bool {
    return value.providers[0].phase == .mapped;
}

fn upnp_mapped(value: module.Snapshot) bool {
    return value.providers[2].phase == .mapped;
}

fn voted_twice(value: module.Snapshot) bool {
    return value.votes_published >= 2;
}

fn ipv6_mapped(value: module.Snapshot) bool {
    return value.ipv6.phase == .mapped and value.providers[1].phase == .mapped;
}

test "port mapping fallback: PCP version refusal falls back to NAT-PMP" {
    const io = std.testing.io;
    var gateway = try NatPmpGateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(NatPmpGateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.enable_pcp = true;
    config.natpmp_port = gateway.socket.address.getPort();
    config.pcp_port = gateway.socket.address.getPort();
    defer _ = service.stop(io) catch {};
    const started = try service.start(io, config, null);
    try std.testing.expectEqual(@as(?module.Provider, .pcp), started.active);
    const mapped = try wait_for(service, io, natpmp_mapped);
    try std.testing.expectEqual(@as(?module.Provider, .natpmp), mapped.active);
    try std.testing.expectEqual(module.Phase.failed, mapped.providers[1].phase);
    try std.testing.expectEqual(error.PcpVersionUnsupported, mapped.providers[1].failure.?);
    try std.testing.expectEqual(module.Phase.mapped, mapped.phase);
    try std.testing.expect(gateway.pcp_refusals.load(.acquire) >= 1);
    _ = try service.stop(io);
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[0].load(.acquire));
}

test "port mapping fallback: silent PCP and NAT-PMP reach SSDP-discovered UPnP" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const silent_pcp = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent_pcp.close(io);
    const silent_natpmp = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent_natpmp.close(io);
    const igd = try std.testing.allocator.create(Igd);
    defer std.testing.allocator.destroy(igd);
    igd.* = try Igd.init(io);
    defer igd.server.deinit(io);
    igd.reject_finite_lease = true;
    igd.conflict_port = 6881;
    var remote = try io.concurrent(Igd.run, .{ igd, io });
    defer remote.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_bytes, "http://127.0.0.1:{d}/description.xml", .{
        igd.server.socket.address.getPort(),
    });
    var responder: SsdpResponder = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .location = url,
    };
    defer responder.socket.close(io);
    var discovery = try io.concurrent(SsdpResponder.run, .{ &responder, io });
    defer discovery.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var shared: external_module.ExternalAddress = .{};
    var config = loopback_config(6882, 6881);
    config.enable_pcp = true;
    config.enable_upnp = true;
    config.probe_timeout_ms = 1000;
    config.pcp_port = silent_pcp.address.getPort();
    config.natpmp_port = silent_natpmp.address.getPort();
    config.ssdp_destination = responder.socket.address;
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, &shared);
    const mapped = try wait_for(service, io, upnp_mapped);
    try std.testing.expectEqual(error.PortMappingProbeTimeout, mapped.providers[1].failure.?);
    try std.testing.expectEqual(module.Phase.failed, mapped.providers[0].phase);
    const udp = mapped.providers[2].mappings[0].?;
    try std.testing.expect(udp.external_port != 6881 and udp.external_port > 1024);
    try std.testing.expectEqual(@as(u16, 6882), mapped.providers[2].mappings[1].?.external_port);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 5 }, &mapped.external_address.?);
    try std.testing.expect(igd.conflicts.load(.acquire) >= 1);
    try std.testing.expect(igd.lease_rejections.load(.acquire) >= 2);
    for (igd.entries) |entry| try std.testing.expectEqual(@as(u32, 0), entry.?.lease_seconds);
    try std.testing.expect(mapped.upnp_gateway != null);
    const stopped = try service.stop(io);
    try std.testing.expect(stopped.providers[2].cleanup_failure == null);
    for (0..2) |index| try std.testing.expect(igd.entries[index] == null);
    try std.testing.expectEqual(@as(u32, 0), igd.failures.load(.acquire));
}

test "port mapping: listen port changes delete old mappings and map new ports" {
    const io = std.testing.io;
    var gateway = try NatPmpGateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(NatPmpGateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(0, 6881);
    config.natpmp_port = gateway.socket.address.getPort();
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, null);
    _ = try wait_for(service, io, natpmp_mapped);
    _ = try service.update_ports(io, 7002, 7001);
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[0].load(.acquire));
    const remapped = try wait_for(service, io, all_mapped);
    try std.testing.expectEqual(@as(u16, 17001), remapped.providers[0].mappings[0].?.external_port);
    try std.testing.expectEqual(@as(u16, 17002), remapped.providers[0].mappings[1].?.external_port);
    _ = try service.stop(io);
    try std.testing.expectEqual(@as(u32, 2), gateway.deletions[0].load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[1].load(.acquire));
}

test "port mapping: IPv6 PCP lane maps beside the IPv4 chain and votes its address" {
    const io = std.testing.io;
    var gateway4 = try PcpGateway.init(io);
    defer gateway4.socket.close(io);
    var gateway6 = try PcpGateway.init_at(io, .{ .ip6 = .loopback(0) });
    defer gateway6.socket.close(io);
    var remote4 = try io.concurrent(PcpGateway.run, .{ &gateway4, io });
    defer remote4.cancel(io) catch {};
    var remote6 = try io.concurrent(PcpGateway.run, .{ &gateway6, io });
    defer remote6.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var shared: external_module.ExternalAddress = .{};
    var config = loopback_config(6882, 6881);
    config.enable_natpmp = false;
    config.enable_pcp = true;
    config.pcp_port = gateway4.socket.address.getPort();
    config.gateway6 = gateway6.socket.address;
    config.local_address6 = .{ .ip6 = .loopback(0) };
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, &shared);
    const mapped = try wait_for(service, io, ipv6_mapped);
    const expected = [_]u8{ 0x20, 1, 0xd, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7 };
    try std.testing.expectEqualSlices(u8, &expected, &mapped.external_address6.?);
    try std.testing.expectEqual(@as(u16, 26881), mapped.ipv6.mappings[0].?.external_port);
    _ = try wait_for(service, io, voted_twice);
    const leader = (try shared.leader(io, .ipv6)).?;
    try std.testing.expectEqualSlices(u8, &expected, &leader.address.ipv6);
    const stopped = try service.stop(io);
    try std.testing.expect(stopped.ipv6.cleanup_failure == null);
    for (0..2) |index| {
        try std.testing.expectEqual(@as(u32, 1), gateway6.deletions[index].load(.acquire));
        try std.testing.expectEqual(@as(u32, 1), gateway4.deletions[index].load(.acquire));
    }
}

fn natpmp_ports_mapped(status: module.ProviderStatus, tcp_port: u16, udp_port: u16) bool {
    if (status.phase != .mapped) return false;
    const expected = [2]u16{ udp_port, tcp_port };
    for (status.mappings, expected) |mapping, port| {
        if (port == 0) {
            if (mapping != null) return false;
            continue;
        }
        const value = mapping orelse return false;
        if (value.internal_port != port) return false;
        if (value.external_port != natpmp_external_port(port)) return false;
    }
    return true;
}

fn wait_engine_ports(
    engine: *engine_module.Engine,
    io: Io,
    tcp_port: u16,
    udp_port: u16,
) !module.Snapshot {
    const end = Io.Clock.boot.now(io).toMilliseconds() + 15000;
    while (Io.Clock.boot.now(io).toMilliseconds() < end) {
        const value = try engine.port_mapping_snapshot();
        if (natpmp_ports_mapped(value.providers[0], tcp_port, udp_port)) return value;
        try io.sleep(.fromMilliseconds(10), .boot);
    }
    return error.Timeout;
}

test "port mapping engine: listeners auto-map through the explicit gateway and remap" {
    const io = std.testing.io;
    var gateway = try NatPmpGateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(NatPmpGateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var template = loopback_config(0, 0);
    template.natpmp_port = gateway.socket.address.getPort();
    try engine.configure_port_mapping(template);
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    try std.testing.expectEqual(module.Phase.stopped, (try engine.port_mapping_snapshot()).phase);
    try engine.listen_tcp_stop();
    var settings = engine.network;
    settings.enable_natpmp = true;
    try engine.apply_settings(settings);
    try std.testing.expectEqual(module.Phase.stopped, (try engine.port_mapping_snapshot()).phase);
    const dht = try engine.dht_start(.{ .address_ip4 = .{ .ip4 = .loopback(0) }, .routers = &.{} });
    const dht_port = dht.ip4.bound_address.?.getPort();
    _ = try wait_engine_ports(engine, io, 0, dht_port);
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const tcp_port = listener.address.?.getPort();
    const utp = engine.utp_ingress.snapshot(engine.runtime.io()).address;
    const udp_port = if (utp) |address| address.getPort() else dht_port;
    const mapped = try wait_engine_ports(engine, io, tcp_port, udp_port);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 9 }, &mapped.external_address.?);
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[0].load(.acquire));
    try engine.listen_tcp_stop();
    _ = try wait_engine_ports(engine, io, 0, dht_port);
    try std.testing.expectEqual(@as(u32, 2), gateway.deletions[0].load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[1].load(.acquire));
    settings.enable_natpmp = false;
    try engine.apply_settings(settings);
    try std.testing.expectEqual(module.Phase.stopped, (try engine.port_mapping_snapshot()).phase);
    try std.testing.expectEqual(@as(u32, 3), gateway.deletions[0].load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[1].load(.acquire));
}
const close_ms_max = 1000;

const StalledIgd = struct {
    server: Io.net.Server,
    answer_description: bool,
    requests: std.atomic.Value(u32) = .init(0),
    request: [4096]u8 = undefined,
    response: [4096]u8 = undefined,

    fn run(self: *StalledIgd, io: Io) !void {
        var held: [32]Io.net.Stream = undefined;
        var held_len: usize = 0;
        defer for (held[0..held_len]) |stream| stream.close(io);
        while (held_len < held.len) {
            const stream = try self.server.accept(io);
            held[held_len] = stream;
            held_len += 1;
            const request = read_request(io, stream, &self.request) catch |err| {
                if (err == error.Canceled) return err;
                continue;
            };
            _ = self.requests.fetchAdd(1, .acq_rel);
            if (!self.answer_description or !std.mem.startsWith(u8, request, "GET ")) continue;
            try write_response(io, stream, 200, Igd.description, &self.response);
        }
    }

    fn wait(self: *StalledIgd, io: Io, count: u32) !void {
        for (0..1000) |_| {
            if (self.requests.load(.acquire) >= count) return;
            try io.sleep(.fromMilliseconds(5), .boot);
        }
        return error.Timeout;
    }
};

fn expect_prompt_stop(service: *module.Service, io: Io) !void {
    const started = Io.Clock.boot.now(io).toMilliseconds();
    const stopped = try service.stop(io);
    const elapsed = Io.Clock.boot.now(io).toMilliseconds() - started;
    try std.testing.expectEqual(module.Phase.stopped, stopped.phase);
    if (elapsed >= close_ms_max) return error.PortMappingStopTooSlow;
}

fn stall_upnp(answer_description: bool, requests: u32, settle_ms: i64) !void {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const igd = try std.testing.allocator.create(StalledIgd);
    defer std.testing.allocator.destroy(igd);
    igd.* = .{
        .server = try loopback.listen(io, .{ .reuse_address = true }),
        .answer_description = answer_description,
    };
    defer igd.server.deinit(io);
    var remote = try io.concurrent(StalledIgd.run, .{ igd, io });
    defer remote.cancel(io) catch {};
    var url: [128]u8 = undefined;
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.enable_natpmp = false;
    config.enable_upnp = true;
    config.upnp_description_url = try std.fmt.bufPrint(
        &url,
        "http://127.0.0.1:{d}/description.xml",
        .{igd.server.socket.address.getPort()},
    );
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, null);
    try igd.wait(io, requests);
    try io.sleep(.fromMilliseconds(settle_ms), .boot);
    try expect_prompt_stop(service, io);
}

test "port mapping stop: silent UPnP gateway during the description exchange" {
    try stall_upnp(false, 1, 50);
}

test "port mapping stop: UPnP gateway silent after the first mapping attempt" {
    try stall_upnp(true, 2, 50);
}

test "port mapping stop: UPnP gateway stalled between requests" {
    try stall_upnp(true, 1, 0);
    try stall_upnp(false, 1, 3100);
}

test "port mapping stop: blackholed UPnP connect" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const tcp_deadline = @import("../net/tcp_deadline.zig");
    var server = try loopback.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var clients: [16]Io.net.Stream = undefined;
    var clients_len: usize = 0;
    defer for (clients[0..clients_len]) |client| client.close(io);
    while (clients_len < clients.len) : (clients_len += 1) {
        const timeout = timeout_after(io, 20);
        clients[clients_len] = tcp_deadline.connect(io, server.socket.address, timeout) catch break;
    }
    try std.testing.expect(clients_len < clients.len);
    var url: [128]u8 = undefined;
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.enable_natpmp = false;
    config.enable_upnp = true;
    config.upnp_description_url = try std.fmt.bufPrint(
        &url,
        "http://127.0.0.1:{d}/description.xml",
        .{server.socket.address.getPort()},
    );
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, null);
    try io.sleep(.fromMilliseconds(100), .boot);
    try expect_prompt_stop(service, io);
}

const FickleNatPmp = struct {
    socket: Io.net.Socket,
    answer_mappings: bool = false,
    mapped: std.atomic.Value(u32) = .init(0),
    deletions: std.atomic.Value(u32) = .init(0),

    fn run(self: *FickleNatPmp, io: Io) !void {
        var bytes: [128]u8 = undefined;
        while (true) {
            const packet = try self.socket.receive(io, &bytes);
            if (packet.data.len == 12 and packet.data[0] == 0) {
                if (std.mem.readInt(u32, packet.data[8..12], .big) == 0) {
                    _ = self.deletions.fetchAdd(1, .acq_rel);
                    continue;
                }
                _ = self.mapped.fetchAdd(1, .acq_rel);
            }
            if (packet.data.len == 12 and !self.answer_mappings) continue;
            if (packet.data.len != 2 and packet.data.len != 12) continue;
            var response: [16]u8 = @splat(0);
            response[1] = 128 + packet.data[1];
            std.mem.writeInt(u32, response[4..8], epoch_seconds(io), .big);
            @memcpy(response[8..12], &[4]u8{ 203, 0, 113, 9 });
            if (packet.data.len == 12) {
                @memcpy(response[8..10], packet.data[4..6]);
                std.mem.writeInt(u16, response[10..12], 12345, .big);
                std.mem.writeInt(u32, response[12..16], 3600, .big);
            }
            const length: usize = if (packet.data.len == 2) 12 else 16;
            try self.socket.send(io, &packet.from, response[0..length]);
        }
    }
};

test "port mapping stop: cancellation absorbed by NAT-PMP cleanup never reaches UPnP" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const igd = try std.testing.allocator.create(StalledIgd);
    defer std.testing.allocator.destroy(igd);
    igd.* = .{
        .server = try loopback.listen(io, .{ .reuse_address = true }),
        .answer_description = false,
    };
    defer igd.server.deinit(io);
    var remote = try io.concurrent(StalledIgd.run, .{ igd, io });
    defer remote.cancel(io) catch {};
    var gateway: FickleNatPmp = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer gateway.socket.close(io);
    var natpmp_remote = try io.concurrent(FickleNatPmp.run, .{ &gateway, io });
    defer natpmp_remote.cancel(io) catch {};
    var url: [128]u8 = undefined;
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.enable_upnp = true;
    config.natpmp_port = gateway.socket.address.getPort();
    config.probe_timeout_ms = 300;
    config.upnp_description_url = try std.fmt.bufPrint(
        &url,
        "http://127.0.0.1:{d}/description.xml",
        .{igd.server.socket.address.getPort()},
    );
    _ = try service.start(io, config, null);
    for (0..1000) |_| {
        if (gateway.deletions.load(.acquire) != 0) break;
        try io.sleep(.fromMilliseconds(1), .boot);
    }
    try std.testing.expect(gateway.deletions.load(.acquire) != 0);
    var future = try io.concurrent(expect_prompt_stop, .{ service, io });
    try io.sleep(.fromMilliseconds(2500), .boot);
    if (service.running) return error.PortMappingStopHung;
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 0), igd.requests.load(.acquire));
}

test "port mapping stop: gateways silent after granting mappings stay bounded" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var gateway: FickleNatPmp = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .answer_mappings = true,
    };
    defer gateway.socket.close(io);
    var remote = try io.concurrent(FickleNatPmp.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var pcp_gateway = try PcpGateway.init(io);
    defer pcp_gateway.socket.close(io);
    var pcp_remote = try io.concurrent(PcpGateway.run, .{ &pcp_gateway, io });
    var pcp_live = true;
    defer if (pcp_live) pcp_remote.cancel(io) catch {};
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.strategy = .parallel;
    config.enable_pcp = true;
    config.natpmp_port = gateway.socket.address.getPort();
    config.pcp_port = pcp_gateway.socket.address.getPort();
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, null);
    _ = try wait_for(service, io, all_mapped);
    pcp_remote.cancel(io) catch {};
    pcp_live = false;
    try expect_prompt_stop(service, io);
    try std.testing.expect(gateway.deletions.load(.acquire) >= 1);
}

test "port mapping stop: listener changes retire a silent UPnP gateway promptly" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const igd = try std.testing.allocator.create(Igd);
    defer std.testing.allocator.destroy(igd);
    igd.* = try Igd.init(io);
    defer igd.server.deinit(io);
    var remote = try io.concurrent(Igd.run, .{ igd, io });
    var live = true;
    defer if (live) remote.cancel(io) catch {};
    var url: [128]u8 = undefined;
    const service = try std.testing.allocator.create(module.Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    var config = loopback_config(6882, 6881);
    config.enable_natpmp = false;
    config.enable_upnp = true;
    config.local_address = loopback;
    config.upnp_description_url = try std.fmt.bufPrint(
        &url,
        "http://127.0.0.1:{d}/description.xml",
        .{igd.server.socket.address.getPort()},
    );
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, config, null);
    _ = try wait_for(service, io, upnp_mapped);
    remote.cancel(io) catch {};
    live = false;
    const started = Io.Clock.boot.now(io).toMilliseconds();
    _ = try service.update_ports(io, 7002, 7001);
    const elapsed = Io.Clock.boot.now(io).toMilliseconds() - started;
    if (elapsed >= close_ms_max) return error.PortMappingUpdateTooSlow;
    remote = try io.concurrent(Igd.run, .{ igd, io });
    live = true;
    _ = try wait_for(service, io, upnp_mapped);
    try std.testing.expectEqual(@as(u32, 1), igd.deletions[0].load(.acquire));
    try std.testing.expectEqual(@as(u16, 7001), igd.entries[0].?.external_port);
    try expect_prompt_stop(service, io);
}

test "port mapping stop: engine listener stop and close stay prompt behind a silent gateway" {
    const io = std.testing.io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const igd = try std.testing.allocator.create(StalledIgd);
    defer std.testing.allocator.destroy(igd);
    igd.* = .{
        .server = try loopback.listen(io, .{ .reuse_address = true }),
        .answer_description = true,
    };
    defer igd.server.deinit(io);
    var remote = try io.concurrent(StalledIgd.run, .{ igd, io });
    defer remote.cancel(io) catch {};
    var url: [128]u8 = undefined;
    var responder: SsdpResponder = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .location = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/description.xml", .{
            igd.server.socket.address.getPort(),
        }),
    };
    defer responder.socket.close(io);
    var discovery = try io.concurrent(SsdpResponder.run, .{ &responder, io });
    defer discovery.cancel(io) catch {};
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var template = loopback_config(0, 0);
    template.ssdp_destination = responder.socket.address;
    try engine.configure_port_mapping(template);
    var settings = engine.network;
    settings.enable_upnp = true;
    try engine.apply_settings(settings);
    _ = try engine.listen_tcp(loopback);
    try igd.wait(io, 2);
    const started = Io.Clock.boot.now(io).toMilliseconds();
    try engine.listen_tcp_stop();
    try engine.close();
    const elapsed = Io.Clock.boot.now(io).toMilliseconds() - started;
    if (elapsed >= close_ms_max) return error.EngineCloseTooSlow;
}
