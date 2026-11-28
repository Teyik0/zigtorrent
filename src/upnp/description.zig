const std = @import("std");
const xml = @import("xml.zig");

pub const Description = struct {
    service_type: []const u8,
    control_url: []const u8,
    url_base: ?[]const u8 = null,
};

const Field = enum { none, kind, control, base };

const Candidate = struct {
    kind: ?[]const u8 = null,
    control: ?[]const u8 = null,
};

pub fn decode(input: []const u8) !Description {
    var reader: xml.Reader = .{ .input = input };
    var service_depth: ?usize = null;
    var field: Field = .none;
    var candidate: Candidate = .{};
    var url_base: ?[]const u8 = null;
    var result: ?Description = null;
    while (try reader.next()) |event| {
        switch (event) {
            .open => |name| {
                field = .none;
                if (std.mem.eql(u8, name, "service")) {
                    if (service_depth != null) return error.NestedService;
                    service_depth = reader.depth;
                    candidate = .{};
                } else if (service_depth != null and reader.depth == service_depth.? + 1) {
                    if (std.mem.eql(u8, name, "serviceType")) field = .kind;
                    if (std.mem.eql(u8, name, "controlURL")) field = .control;
                } else if (reader.depth == 2 and std.mem.eql(u8, name, "URLBase")) {
                    field = .base;
                }
            },
            .text => |text| try capture(field, text, &candidate, &url_base),
            .close => |name| {
                field = .none;
                if (!std.mem.eql(u8, name, "service") or service_depth == null) continue;
                service_depth = null;
                try consider(candidate, &result);
            },
        }
    }
    var selected = result orelse return error.NoSupportedService;
    selected.url_base = url_base;
    return selected;
}

fn capture(field: Field, text: []const u8, candidate: *Candidate, base: *?[]const u8) !void {
    const value = std.mem.trim(u8, text, " \t\r\n");
    if (value.len == 0) return;
    const slot = switch (field) {
        .none => return,
        .kind => &candidate.kind,
        .control => &candidate.control,
        .base => base,
    };
    if (slot.* != null) return error.DuplicateField;
    if (std.mem.indexOfScalar(u8, value, '&') != null) return error.XmlEntityForbidden;
    slot.* = value;
}

fn consider(candidate: Candidate, result: *?Description) !void {
    const service_type = candidate.kind orelse return;
    const rank = preference(service_type) orelse return;
    const control = candidate.control orelse return error.MissingControlUrl;
    if (result.*) |current| {
        if (preference(current.service_type).? >= rank) return;
    }
    result.* = .{ .service_type = service_type, .control_url = control };
}

pub fn preference(kind: []const u8) ?u8 {
    const ranked = [_][]const u8{
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANIPConnection:2",
    };
    for (ranked, 1..) |candidate, rank| {
        if (std.mem.eql(u8, kind, candidate)) return @intCast(rank);
    }
    return null;
}

pub fn supported(kind: []const u8) bool {
    return preference(kind) != null;
}

test "description selects the preferred WAN service and records URLBase" {
    const input = "<?xml version=\"1.0\"?><root><URLBase>http://192.168.1.1:5000/</URLBase>" ++
        "<device><serviceList><service><serviceType>urn:schemas-upnp-org:service:" ++
        "Layer3Forwarding:1</serviceType><controlURL>/l3f</controlURL></service>" ++
        "<service><serviceType>urn:schemas-upnp-org:service:WANPPPConnection:1" ++
        "</serviceType><controlURL>/ppp</controlURL></service>" ++
        "<service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1" ++
        "</serviceType><controlURL>ctl/IPConn</controlURL></service></serviceList>" ++
        "</device></root>";
    const selected = try decode(input);
    try std.testing.expectEqualStrings("ctl/IPConn", selected.control_url);
    try std.testing.expectEqualStrings("http://192.168.1.1:5000/", selected.url_base.?);
    try std.testing.expectError(error.NoSupportedService, decode("<root></root>"));
    try std.testing.expectError(error.MissingControlUrl, decode("<root><service><serviceType>" ++
        "urn:schemas-upnp-org:service:WANIPConnection:2</serviceType></service></root>"));
}
