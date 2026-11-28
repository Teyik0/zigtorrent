const std = @import("std");
const Io = std.Io;
const http = @import("client.zig");
const soap = @import("soap.zig");
const description = @import("description.zig");

pub const permanent_refresh_seconds = 1800;
pub const fallback_steps_max = 16;
pub const fault_no_such_entry = 714;
pub const fault_conflict = 718;
pub const fault_same_port_required = 724;
pub const fault_only_permanent_leases = 725;

pub const Config = struct {
    gateway: Io.net.IpAddress,
    description_url: []const u8,
    mapping: soap.Mapping,
    conflicts_max: u8 = 8,
};
pub const Snapshot = struct {
    provider: enum { upnp } = .upnp,
    phase: enum { stopped, mapping, mapped, expired, failed } = .stopped,
    gateway: ?Io.net.IpAddress = null,
    protocol: soap.Protocol = .tcp,
    internal_address: [4]u8 = @splat(0),
    internal_port: u16 = 0,
    external_port: ?u16 = null,
    external_address: ?[4]u8 = null,
    permanent: bool = false,
    conflicts: u8 = 0,
    generation: u64 = 0,
    obtained_at_boot_ms: i64 = 0,
    expires_at_boot_ms: i64 = 0,
    gateway_result: ?u16 = null,
    failure: ?anyerror = null,
    cleanup_failure: ?anyerror = null,
};
pub const Workspace = struct {
    http: http.Workspace = .{},
    body: [4096]u8 = undefined,
    action: [256]u8 = undefined,
};

pub const Service = struct {
    status: Snapshot = .{},
    mapping: soap.Mapping = undefined,
    conflicts_max: u8 = 8,
    owner: [32]u8 = undefined,
    control: [2048]u8 = undefined,
    control_len: usize = 0,
    kind: [128]u8 = undefined,
    kind_len: usize = 0,
    attempted: bool = false,
    granted_seconds: u32 = 0,
    finish_boot_ms: ?i64 = null,

    pub fn start(self: *Service, io: Io, config: Config, workspace: *Workspace) !Snapshot {
        if (self.status.phase != .stopped or self.attempted) return error.AlreadyRunning;
        if (config.mapping.lifetime_seconds == 0) return error.PermanentLeaseForbidden;
        return self.start_impl(io, config, workspace) catch |err| {
            self.status.phase = .failed;
            self.status.failure = err;
            return err;
        };
    }

    fn start_impl(self: *Service, io: Io, config: Config, workspace: *Workspace) !Snapshot {
        self.status = .{
            .phase = .mapping,
            .gateway = config.gateway,
            .protocol = config.mapping.protocol,
            .internal_address = config.mapping.internal_address,
            .internal_port = config.mapping.internal_port,
            .generation = self.status.generation +| 1,
        };
        const response = try http.exchange(io, .{
            .gateway = config.gateway,
            .url = config.description_url,
        }, &workspace.http);
        if (response.status_code != 200) return error.DescriptionRejected;
        const selected = try description.decode(response.body);
        if (selected.service_type.len > self.kind.len) return error.ServiceTypeTooLong;
        @memcpy(self.kind[0..selected.service_type.len], selected.service_type);
        self.kind_len = selected.service_type.len;
        const base = selected.url_base orelse config.description_url;
        self.control_len = (try resolve_control(
            config.gateway,
            base,
            selected.control_url,
            &self.control,
        )).len;
        var entropy: [16]u8 = undefined;
        io.random(&entropy);
        const digits = "0123456789abcdef";
        for (entropy, 0..) |byte, index| {
            self.owner[index * 2] = digits[byte >> 4];
            self.owner[index * 2 + 1] = digits[byte & 15];
        }
        self.mapping = config.mapping;
        self.conflicts_max = config.conflicts_max;
        try self.refresh(io, workspace);
        return self.snapshot(io);
    }

    pub fn snapshot(self: *const Service, io: Io) Snapshot {
        var result = self.status;
        if (result.phase == .mapped and
            Io.Clock.boot.now(io).toMilliseconds() >= result.expires_at_boot_ms)
        {
            result.phase = .expired;
            result.external_port = null;
            result.external_address = null;
        }
        return result;
    }

    pub fn refresh(self: *Service, io: Io, workspace: *Workspace) !void {
        if (self.status.phase == .stopped) return error.NotRunning;
        return self.refresh_impl(io, workspace) catch |err| {
            self.status.phase = .failed;
            self.status.failure = err;
            return err;
        };
    }

    fn refresh_impl(self: *Service, io: Io, workspace: *Workspace) !void {
        self.withdraw();
        const sent = Io.Clock.boot.now(io).toMilliseconds();
        self.attempted = true;
        try self.add_with_fallbacks(io, workspace);
        try self.verify(io, workspace);
        const address = try self.invoke(io, .external_address, workspace);
        try self.require_success(address);
        const text = try soap.field(address.body, "NewExternalIPAddress");
        const parsed = Io.net.IpAddress.parseIp4(text, 1) catch
            return error.InvalidExternalAddress;
        const seconds = if (self.granted_seconds == 0)
            permanent_refresh_seconds
        else
            self.granted_seconds;
        self.status.external_address = parsed.ip4.bytes;
        self.status.external_port = self.mapping.external_port;
        self.status.permanent = self.granted_seconds == 0;
        self.status.obtained_at_boot_ms = sent;
        self.status.expires_at_boot_ms = try std.math.add(i64, sent, @as(i64, seconds) * 1000);
        self.status.phase = .mapped;
        self.status.failure = null;
    }

    fn add_with_fallbacks(self: *Service, io: Io, workspace: *Workspace) !void {
        for (0..fallback_steps_max) |_| {
            if (try self.occupied(io, workspace)) {
                try self.next_port(io);
                continue;
            }
            const added = try self.invoke(io, .add, workspace);
            if (added.status_code == 200) return;
            const code = try self.fault_code(added);
            switch (code) {
                fault_only_permanent_leases => {
                    if (self.mapping.lifetime_seconds == 0) return error.GatewayRefused;
                    self.mapping.lifetime_seconds = 0;
                },
                fault_conflict => try self.next_port(io),
                fault_same_port_required => {
                    if (self.mapping.external_port == self.mapping.internal_port)
                        return error.GatewayRefused;
                    self.mapping.external_port = self.mapping.internal_port;
                },
                else => return error.GatewayRefused,
            }
        }
        return error.UpnpMappingAttemptsExhausted;
    }

    fn occupied(self: *Service, io: Io, workspace: *Workspace) !bool {
        const result = try self.invoke(io, .query, workspace);
        if (result.status_code != 200) return false;
        return !try self.entry_owned(result.body);
    }

    fn entry_owned(self: *const Service, body: []const u8) !bool {
        const port = try soap.field(body, "NewInternalPort");
        const internal_port = std.fmt.parseInt(u16, port, 10) catch
            return error.InvalidSoapField;
        const text = try soap.field(body, "NewInternalClient");
        const address = Io.net.IpAddress.parseIp4(text, 1) catch return false;
        return internal_port == self.mapping.internal_port and
            std.mem.eql(u8, &address.ip4.bytes, &self.mapping.internal_address);
    }

    fn next_port(self: *Service, io: Io) !void {
        if (self.status.conflicts >= self.conflicts_max) return error.UpnpPortConflict;
        self.status.conflicts += 1;
        for (0..8) |_| {
            var bytes: [2]u8 = undefined;
            io.random(&bytes);
            const port: u16 = 1025 + std.mem.readInt(u16, &bytes, .little) % (65535 - 1025);
            if (port == self.mapping.external_port) continue;
            self.mapping.external_port = port;
            return;
        }
        return error.UpnpRandomExhausted;
    }

    fn verify(self: *Service, io: Io, workspace: *Workspace) !void {
        const result = try self.invoke(io, .query, workspace);
        if (result.status_code != 200) {
            self.granted_seconds = self.mapping.lifetime_seconds;
            return;
        }
        if (!try self.entry_owned(result.body)) return error.MappingOwnershipLost;
        const duration = try soap.field(result.body, "NewLeaseDuration");
        const seconds = std.fmt.parseInt(u32, duration, 10) catch
            return error.InvalidSoapField;
        const requested = self.mapping.lifetime_seconds;
        self.granted_seconds = if (seconds == 0 or requested == 0)
            seconds
        else
            @min(seconds, requested);
    }

    pub fn stop(
        self: *Service,
        io: Io,
        workspace: *Workspace,
        finish_boot_ms: i64,
    ) Snapshot {
        self.withdraw();
        self.status.cleanup_failure = null;
        self.finish_boot_ms = finish_boot_ms;
        defer self.finish_boot_ms = null;
        if (self.attempted) {
            self.cleanup(io, workspace) catch |err| {
                self.status.cleanup_failure = err;
            };
        }
        self.status.phase = .stopped;
        return self.status;
    }

    fn cleanup(self: *Service, io: Io, workspace: *Workspace) !void {
        const query = try self.invoke(io, .query, workspace);
        if (query.status_code == 200 and !try self.entry_owned(query.body))
            return error.MappingOwnershipLost;
        const result = try self.invoke(io, .delete, workspace);
        if (result.status_code != 200 and try self.fault_code(result) != fault_no_such_entry)
            return error.GatewayRefused;
        self.attempted = false;
    }

    fn withdraw(self: *Service) void {
        self.status.generation +|= 1;
        self.status.external_address = null;
        self.status.external_port = null;
        self.status.phase = .mapping;
    }

    fn fault_code(self: *Service, result: http.Response) !u16 {
        const code = try soap.field(result.body, "errorCode");
        const value = std.fmt.parseInt(u16, code, 10) catch return error.InvalidSoapField;
        self.status.gateway_result = value;
        return value;
    }

    fn require_success(self: *Service, result: http.Response) !void {
        if (result.status_code == 200) return;
        _ = try self.fault_code(result);
        return error.GatewayRefused;
    }

    fn invoke(self: *Service, io: Io, action: soap.Action, workspace: *Workspace) !http.Response {
        var mapping = self.mapping;
        mapping.owner = &self.owner;
        const kind = self.kind[0..self.kind_len];
        const body = try soap.encode(kind, action, mapping, &workspace.body);
        const header = try std.fmt.bufPrint(
            &workspace.action,
            "{s}#{s}",
            .{ kind, soap.action_name(action) },
        );
        return http.exchange(io, .{
            .gateway = self.status.gateway orelse return error.NotRunning,
            .url = self.control[0..self.control_len],
            .action = header,
            .body = body,
            .timeout_ms = try self.request_timeout_ms(io),
        }, &workspace.http);
    }

    fn request_timeout_ms(self: *const Service, io: Io) !u32 {
        const finish = self.finish_boot_ms orelse return http.timeout_ms_default;
        const remaining = finish - Io.Clock.boot.now(io).toMilliseconds();
        if (remaining <= 0) return error.Timeout;
        return @intCast(@min(remaining, http.timeout_ms_default));
    }
};

pub fn resolve_control(
    gateway: Io.net.IpAddress,
    base: []const u8,
    target: []const u8,
    output: []u8,
) ![]const u8 {
    const source = try http.validate_url(base, gateway);
    const resolved = if (std.mem.startsWith(u8, target, "http://"))
        try std.fmt.bufPrint(output, "{s}", .{target})
    else if (std.mem.startsWith(u8, target, "//"))
        return error.RelativeControlUrlUnsupported
    else if (std.mem.startsWith(u8, target, "/"))
        try std.fmt.bufPrint(output, "http://{s}{s}", .{ source.authority, target })
    else
        try relative_control(source.authority, source.target, target, output);
    _ = try http.validate_url(resolved, gateway);
    return resolved;
}

fn relative_control(
    authority: []const u8,
    base_target: []const u8,
    target: []const u8,
    output: []u8,
) ![]const u8 {
    if (target.len == 0 or std.mem.indexOfAny(u8, target, ":?#") != null)
        return error.RelativeControlUrlUnsupported;
    const path_end = std.mem.indexOfAny(u8, base_target, "?#") orelse base_target.len;
    const directory_end = (std.mem.lastIndexOfScalar(u8, base_target[0..path_end], '/') orelse
        return error.InvalidTarget) + 1;
    const directory = base_target[0..directory_end];
    return std.fmt.bufPrint(output, "http://{s}{s}{s}", .{ authority, directory, target });
}

test "control URL resolution covers absolute rooted and base-relative forms" {
    const gateway: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 1 }, .port = 0 } };
    var output: [256]u8 = undefined;
    const base = "http://192.168.1.1:5000/rootDesc.xml";
    try std.testing.expectEqualStrings(
        "http://192.168.1.1:5000/ctl/IPConn",
        try resolve_control(gateway, base, "/ctl/IPConn", &output),
    );
    try std.testing.expectEqualStrings(
        "http://192.168.1.1:5000/upnp/ctl",
        try resolve_control(gateway, "http://192.168.1.1:5000/upnp/", "ctl", &output),
    );
    try std.testing.expectEqualStrings(
        "http://192.168.1.1:49000/x",
        try resolve_control(gateway, base, "http://192.168.1.1:49000/x", &output),
    );
    try std.testing.expectError(
        error.GatewayAddressMismatch,
        resolve_control(gateway, base, "http://192.168.1.9/x", &output),
    );
    try std.testing.expectError(
        error.RelativeControlUrlUnsupported,
        resolve_control(gateway, base, "//192.168.1.1/x", &output),
    );
}
