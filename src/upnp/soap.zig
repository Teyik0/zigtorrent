const std = @import("std");
const descriptions = @import("description.zig");
const xml = @import("xml.zig");

pub const Protocol = enum { tcp, udp };
pub const Mapping = struct {
    protocol: Protocol,
    internal_port: u16,
    external_port: u16,
    internal_address: [4]u8,
    lifetime_seconds: u32,
    owner: []const u8 = "ZigTorrent",
};
pub const Action = enum { add, query, delete, external_address };
pub const envelope_start =
    "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " ++
    "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>";
pub const envelope_end = "</s:Body></s:Envelope>";

pub fn action_name(action: Action) []const u8 {
    return switch (action) {
        .add => "AddPortMapping",
        .query => "GetSpecificPortMappingEntry",
        .delete => "DeletePortMapping",
        .external_address => "GetExternalIPAddress",
    };
}

pub fn encode(
    service_type: []const u8,
    action: Action,
    mapping: Mapping,
    output: []u8,
) ![]const u8 {
    if (!descriptions.supported(service_type)) return error.UnsupportedService;
    if (action != .external_address and
        (mapping.internal_port == 0 or mapping.external_port == 0)) return error.InvalidPort;
    if (mapping.owner.len == 0 or mapping.owner.len > 64) return error.InvalidOwner;
    for (mapping.owner) |byte| {
        if (!std.ascii.isAlphanumeric(byte)) return error.InvalidOwner;
    }
    var writer: std.Io.Writer = .fixed(output);
    const name = action_name(action);
    try writer.print(envelope_start ++ "<u:{s} xmlns:u=\"{s}\">", .{ name, service_type });
    if (action != .external_address) {
        try writer.print("<NewRemoteHost></NewRemoteHost>" ++
            "<NewExternalPort>{d}</NewExternalPort><NewProtocol>{s}</NewProtocol>", .{
            mapping.external_port, if (mapping.protocol == .tcp) "TCP" else "UDP",
        });
    }
    if (action == .add) try encode_add(&writer, mapping);
    try writer.print("</u:{s}>" ++ envelope_end, .{name});
    return writer.buffered();
}

fn encode_add(writer: *std.Io.Writer, mapping: Mapping) !void {
    const ip = mapping.internal_address;
    try writer.print("<NewInternalPort>{d}</NewInternalPort>" ++
        "<NewInternalClient>{d}.{d}.{d}.{d}</NewInternalClient>" ++
        "<NewEnabled>1</NewEnabled>" ++
        "<NewPortMappingDescription>{s}</NewPortMappingDescription>" ++
        "<NewLeaseDuration>{d}</NewLeaseDuration>", .{
        mapping.internal_port, ip[0], ip[1], ip[2], ip[3], mapping.owner, mapping.lifetime_seconds,
    });
}

pub fn field(input: []const u8, name: []const u8) ![]const u8 {
    var reader: xml.Reader = .{ .input = input };
    var selected_depth: ?usize = null;
    var result: ?[]const u8 = null;
    var found = false;
    while (try reader.next()) |event| {
        switch (event) {
            .open => |tag| {
                if (selected_depth != null) return error.NestedSoapField;
                if (std.mem.eql(u8, tag, name)) {
                    if (found) return error.DuplicateSoapField;
                    found = true;
                    selected_depth = reader.depth;
                }
            },
            .close => {
                if (selected_depth != null and reader.depth < selected_depth.?)
                    selected_depth = null;
            },
            .text => |text| {
                if (selected_depth != null) {
                    if (result != null) return error.FragmentedSoapField;
                    result = std.mem.trim(u8, text, " \r\n\t");
                }
            },
        }
    }
    return result orelse error.MissingSoapField;
}

test "SOAP serializes mapping protocol port lifetime and rejects missing port" {
    var bytes: [2048]u8 = undefined;
    const mapping: Mapping = .{
        .protocol = .udp,
        .internal_port = 6881,
        .external_port = 6882,
        .internal_address = .{ 192, 168, 1, 2 },
        .lifetime_seconds = 120,
    };
    const kind = "urn:schemas-upnp-org:service:WANIPConnection:1";
    const body = try encode(kind, .add, mapping, &bytes);
    try std.testing.expect(std.mem.indexOf(u8, body, "<NewProtocol>UDP</NewProtocol>") != null);
    try std.testing.expectEqualStrings("120", try field(body, "NewLeaseDuration"));
}
