pub const xml = @import("xml.zig");
pub const ssdp = @import("ssdp.zig");
pub const description = @import("description.zig");
pub const client = @import("client.zig");
pub const soap = @import("soap.zig");
pub const service = @import("service.zig");
test {
    _ = xml;
    _ = ssdp;
    _ = description;
    _ = client;
    _ = soap;
    _ = service;
}
