const std = @import("std");
const builtin = @import("builtin");

pub const family_unspecified: u16 = 0;
pub const family_ip4: u16 = 2;
pub const family_ip6: u16 = 23;
pub const status_success: u32 = 0;
pub const status_buffer_overflow: u32 = 111;
pub const status_not_enough_memory: u32 = 8;
pub const status_access_denied: u32 = 5;
pub const status_not_found: u32 = 1168;
pub const status_no_data: u32 = 232;
pub const status_not_supported: u32 = 50;
pub const status_network_unreachable: u32 = 1231;
pub const status_host_unreachable: u32 = 1232;
pub const adapter_flags_skip_extras: u32 = 0x2 | 0x4 | 0x8 | 0x20;

pub const Sockaddr = extern struct {
    family: u16 = family_unspecified,
    port: u16 = 0,
    ip4_bytes: [4]u8 = @splat(0),
    ip6_bytes: [16]u8 = @splat(0),
    scope_id: u32 = 0,
};

pub const AddressPrefix = extern struct {
    prefix: Sockaddr = .{},
    prefix_length: u8 = 0,
};

pub const ForwardRow = extern struct {
    interface_luid: u64 = 0,
    interface_index: u32 = 0,
    destination_prefix: AddressPrefix = .{},
    next_hop: Sockaddr = .{},
    site_prefix_length: u8 = 0,
    valid_lifetime: u32 = 0,
    preferred_lifetime: u32 = 0,
    metric: u32 = 0,
    protocol: u32 = 0,
    loopback: u8 = 0,
    autoconfigure_address: u8 = 0,
    publish: u8 = 0,
    immortal: u8 = 0,
    age: u32 = 0,
    origin: u32 = 0,
};

pub const ForwardTable = extern struct {
    entries_len: u32,
    first_row: ForwardRow,
};

pub const SocketAddress = extern struct {
    sockaddr: ?*const Sockaddr,
    sockaddr_len: i32,
};

pub const UnicastAddress = extern struct {
    length: u32,
    flags: u32,
    next: ?*const UnicastAddress,
    address: SocketAddress,
    prefix_origin: u32,
    suffix_origin: u32,
    dad_state: u32,
    valid_lifetime: u32,
    preferred_lifetime: u32,
    lease_lifetime: u32,
    on_link_prefix_length: u8,
};

pub const Adapter = extern struct {
    length: u32,
    interface_index: u32,
    next: ?*const Adapter,
    adapter_name: ?[*:0]const u8,
    first_unicast: ?*const UnicastAddress,
    first_anycast: ?*const anyopaque,
    first_multicast: ?*const anyopaque,
    first_dns_server: ?*const anyopaque,
    dns_suffix: ?[*:0]const u16,
    description: ?[*:0]const u16,
    friendly_name: ?[*:0]const u16,
    physical_address: [8]u8,
    physical_address_len: u32,
    flags: u32,
    mtu: u32,
    interface_type: u32,
    operational_status: u32,
    ipv6_interface_index: u32,
};

comptime {
    std.debug.assert(@sizeOf(Sockaddr) == 28);
    std.debug.assert(@sizeOf(AddressPrefix) == 32);
    std.debug.assert(@offsetOf(ForwardRow, "destination_prefix") == 12);
    std.debug.assert(@offsetOf(ForwardRow, "next_hop") == 44);
    std.debug.assert(@offsetOf(ForwardRow, "metric") == 84);
    std.debug.assert(@sizeOf(ForwardRow) == 104);
    std.debug.assert(@offsetOf(ForwardTable, "first_row") == 8);
    if (@sizeOf(usize) == 8) {
        std.debug.assert(@offsetOf(UnicastAddress, "address") == 16);
        std.debug.assert(@offsetOf(UnicastAddress, "on_link_prefix_length") == 56);
        std.debug.assert(@offsetOf(Adapter, "physical_address") == 80);
        std.debug.assert(@offsetOf(Adapter, "ipv6_interface_index") == 108);
    }
}

const is_windows = builtin.os.tag == .windows;
const winapi: std.builtin.CallingConvention = if (is_windows) .winapi else .c;

pub const api = if (is_windows) struct {
    pub extern "iphlpapi" fn GetIpForwardTable2(
        family: u16,
        table: *?*ForwardTable,
    ) callconv(winapi) u32;
    pub extern "iphlpapi" fn FreeMibTable(memory: *anyopaque) callconv(winapi) void;
    pub extern "iphlpapi" fn GetBestRoute2(
        interface_luid: ?*const u64,
        interface_index: u32,
        source: ?*const Sockaddr,
        destination: *const Sockaddr,
        sort_options: u32,
        best_route: *ForwardRow,
        best_source: *Sockaddr,
    ) callconv(winapi) u32;
    pub extern "iphlpapi" fn GetAdaptersAddresses(
        family: u32,
        flags: u32,
        reserved: ?*anyopaque,
        adapters: ?*Adapter,
        size: *u32,
    ) callconv(winapi) u32;
} else struct {};
