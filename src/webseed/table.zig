const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const bencode = @import("../bencode.zig");
const metadata = @import("../torrent/webseed.zig");
const magnet = @import("../torrent/magnet.zig");
const catalog_module = @import("catalog.zig");
const url = @import("client.zig").url;
const hoffman = @import("hoffman.zig");
const dns_client = @import("../net/dns_client.zig");

pub const capacity = catalog_module.capacity;
pub const url_bytes_max = catalog_module.url_bytes_max;
pub const Kind = metadata.Kind;
pub const Provenance = metadata.Provenance;

pub const Source = struct {
    bytes: []const u8,
    kind: Kind = .url_list,
    provenance: Provenance = .explicit_user,
    address: ?Io.net.IpAddress = null,
};

pub const Entry = struct {
    bytes: [url_bytes_max]u8,
    length: u16,
    kind: Kind,
    provenance: Provenance,
    address: ?Io.net.IpAddress,

    pub fn url_bytes(self: *const Entry) []const u8 {
        return self.bytes[0..self.length];
    }
};

pub const Snapshot = struct {
    entries: [capacity]Entry = undefined,
    count: u32 = 0,
    generation: u64 = 0,

    pub fn slice(self: *const Snapshot) []const Entry {
        return self.entries[0..self.count];
    }
};

pub const Table = struct {
    generation: std.atomic.Value(u64) = .init(0),
    lock: Io.Mutex align(8) = .init,
    count: u32 align(8) = 0,
    entries: [capacity]Entry = undefined,

    pub fn add(self: *Table, io: Io, source: Source) !bool {
        try validate_source(source);
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        if (self.find(source.bytes, source.kind)) |index| {
            const entry = &self.entries[index];
            if (source.address == null) return false;
            if (entry.address) |current| if (current.eql(&source.address.?)) return false;
            entry.address = source.address;
            _ = self.generation.fetchAdd(1, .acq_rel);
            return false;
        }
        if (self.count == capacity) return error.TooManyWebseeds;
        const entry = &self.entries[self.count];
        @memcpy(entry.bytes[0..source.bytes.len], source.bytes);
        entry.length = @intCast(source.bytes.len);
        entry.kind = source.kind;
        entry.provenance = source.provenance;
        entry.address = source.address;
        self.count += 1;
        _ = self.generation.fetchAdd(1, .acq_rel);
        return true;
    }

    pub fn remove(self: *Table, io: Io, bytes: []const u8, kind: Kind) !void {
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        const index = self.find(bytes, kind) orelse return error.WebseedNotFound;
        self.count -= 1;
        if (index != self.count) self.entries[index] = self.entries[self.count];
        _ = self.generation.fetchAdd(1, .acq_rel);
    }

    pub fn set_address(
        self: *Table,
        io: Io,
        bytes: []const u8,
        kind: Kind,
        address: Io.net.IpAddress,
    ) !void {
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        const index = self.find(bytes, kind) orelse return error.WebseedNotFound;
        self.entries[index].address = address;
        _ = self.generation.fetchAdd(1, .acq_rel);
    }

    pub fn current_generation(self: *const Table) u64 {
        return self.generation.load(.acquire);
    }

    pub fn snapshot(self: *Table, io: Io, output: *Snapshot) void {
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        for (self.entries[0..self.count], 0..) |*entry, index| {
            const target = &output.entries[index];
            @memcpy(target.bytes[0..entry.length], entry.url_bytes());
            target.length = entry.length;
            target.kind = entry.kind;
            target.provenance = entry.provenance;
            target.address = entry.address;
        }
        output.count = self.count;
        output.generation = self.generation.load(.acquire);
    }

    fn find(self: *const Table, bytes: []const u8, kind: Kind) ?usize {
        for (self.entries[0..self.count], 0..) |*entry, index| {
            if (entry.kind == kind and std.mem.eql(u8, entry.url_bytes(), bytes)) return index;
        }
        return null;
    }

    pub fn add_from_metainfo(
        self: *Table,
        io: Io,
        source: []const u8,
        nodes: []bencode.Node,
    ) !u32 {
        var parsed: [metadata.urls_max]metadata.Source = undefined;
        var added: u32 = 0;
        for ([_]Kind{ .url_list, .http_seed }) |kind| {
            const sources = switch (kind) {
                .url_list => try metadata.parse(source, nodes, &parsed),
                .http_seed => try metadata.parse_httpseeds(source, nodes, &parsed),
            };
            for (sources) |item| added += try self.add_lenient(io, .{
                .bytes = item.bytes,
                .kind = kind,
                .provenance = .metainfo,
            });
        }
        return added;
    }

    pub fn add_from_magnet(self: *Table, io: Io, link: magnet.Magnet) !u32 {
        var added: u32 = 0;
        for (link.parameters) |parameter| {
            if (!std.mem.eql(u8, link.text(parameter.key), "ws")) continue;
            const value = link.text(parameter.value);
            if (!std.ascii.startsWithIgnoreCase(value, "http://") and
                !std.ascii.startsWithIgnoreCase(value, "https://")) continue;
            added += try self.add_lenient(io, .{ .bytes = value, .provenance = .magnet });
        }
        return added;
    }

    fn add_lenient(self: *Table, io: Io, source: Source) !u32 {
        const added = self.add(io, source) catch |err| switch (err) {
            error.TooManyWebseeds => return err,
            else => return 0,
        };
        return @intFromBool(added);
    }
};

pub fn metainfo_lists(source: []const u8, nodes: []bencode.Node) bool {
    var parsed: [metadata.urls_max]metadata.Source = undefined;
    const listed = metadata.parse(source, nodes, &parsed) catch &.{};
    if (listed.len != 0) return true;
    const seeds = metadata.parse_httpseeds(source, nodes, &parsed) catch &.{};
    return seeds.len != 0;
}

pub fn magnet_lists(link: magnet.Magnet) bool {
    for (link.parameters) |parameter|
        if (std.mem.eql(u8, link.text(parameter.key), "ws")) return true;
    return false;
}

pub fn validate_source(source: Source) !void {
    if (source.bytes.len == 0 or source.bytes.len > url_bytes_max) return error.WebseedUrlTooLarge;
    const parsed = try url.parse(source.bytes);
    switch (source.kind) {
        .url_list => if (std.mem.indexOfScalar(u8, parsed.target, '?') != null)
            return error.QueryUnsupported,
        .http_seed => try hoffman.validate_request(.{
            .base_url = source.bytes,
            .info_hash = @splat(0),
            .piece_index = 0,
            .piece_length_bytes = 1,
        }),
    }
    if (source.address) |address| try @import("../net/utp/address.zig").validate_peer(address);
}

pub const ResolveOptions = struct {
    server: Io.net.IpAddress,
    timeout_ms: u32 = 3000,
};

pub fn resolve(
    io: Io,
    bytes: []const u8,
    options: ResolveOptions,
    packet: []u8,
) !Io.net.IpAddress {
    const parsed = try url.parse(bytes);
    if (parsed.literal) |literal| return literal;
    var addresses: [dns_client.addresses_max]Io.net.IpAddress = undefined;
    const resolved = try dns_client.resolve(io, .{
        .server = options.server,
        .host = parsed.host,
        .port = parsed.port,
        .timeout_ms = options.timeout_ms,
    }, .{ .packet = packet, .addresses = &addresses });
    if (resolved.len == 0) return error.NoAddress;
    return resolved[0];
}

pub const SyncReport = struct { added: u32 = 0, removed: u32 = 0, unresolved: u32 = 0 };

pub fn sync_catalog(
    catalog: *catalog_module.Catalog,
    addresses: []Io.net.IpAddress,
    snapshot: *const Snapshot,
) !SyncReport {
    if (addresses.len < capacity) return error.BufferTooSmall;
    var report: SyncReport = .{};
    for (0..catalog.count) |index| {
        const bytes = try catalog.url_bytes(@intCast(index));
        if (contains(snapshot, bytes, catalog.kinds[index])) continue;
        if (!catalog.removed[index]) report.removed += 1;
        catalog.remove(@intCast(index));
    }
    for (snapshot.slice()) |*entry| {
        const address = entry.address orelse {
            report.unresolved += 1;
            continue;
        };
        const previous = catalog.count;
        const index = try catalog.add(.{
            .bytes = entry.url_bytes(),
            .provenance = entry.provenance,
            .kind = entry.kind,
        });
        if (index >= previous or catalog.removed[index]) report.added += 1;
        catalog.restore(index);
        addresses[index] = address;
    }
    return report;
}

fn contains(snapshot: *const Snapshot, bytes: []const u8, kind: Kind) bool {
    for (snapshot.slice()) |*entry| {
        if (entry.kind == kind and entry.address != null and
            std.mem.eql(u8, entry.url_bytes(), bytes)) return true;
    }
    return false;
}

test "webseed table: runtime add remove dedupe and validation" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    @import("../io/in_place.zig").assign_defaults(Table, table);
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 8080 } };
    try std.testing.expect(try table.add(io, .{ .bytes = "http://a/x" }));
    try std.testing.expect(!try table.add(io, .{ .bytes = "http://a/x" }));
    try std.testing.expect(try table.add(io, .{ .bytes = "http://a/x", .kind = .http_seed }));
    try std.testing.expectError(
        error.QueryUnsupported,
        table.add(io, .{ .bytes = "http://a/x?y" }),
    );
    try std.testing.expectError(error.UnsupportedTrackerScheme, table.add(io, .{
        .bytes = "ftp://a/x",
    }));
    try std.testing.expectError(error.WebseedUrlTooLarge, table.add(io, .{ .bytes = "" }));
    const before = table.current_generation();
    try table.set_address(io, "http://a/x", .url_list, address);
    try std.testing.expect(table.current_generation() > before);
    try table.remove(io, "http://a/x", .http_seed);
    try std.testing.expectError(error.WebseedNotFound, table.remove(io, "http://a/x", .http_seed));
    var snapshot: Snapshot = .{};
    table.snapshot(io, &snapshot);
    try std.testing.expectEqual(@as(u32, 1), snapshot.count);
    try std.testing.expectEqualStrings("http://a/x", snapshot.slice()[0].url_bytes());
    for (1..capacity) |index| {
        var bytes: [32]u8 = undefined;
        _ = try table.add(io, .{ .bytes = try std.fmt.bufPrint(&bytes, "http://h/{d}", .{index}) });
    }
    try std.testing.expectError(error.TooManyWebseeds, table.add(io, .{ .bytes = "http://z/z" }));
}

test "webseed table: metainfo url-list httpseeds and magnet ws seed the table" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    @import("../io/in_place.zig").assign_defaults(Table, table);
    var nodes: [64]bencode.Node = undefined;
    const source = "d9:httpseedsl10:http://b/xe8:url-listl10:http://a/x9:ftp://a/xee";
    try std.testing.expect(metainfo_lists(source, &nodes));
    try std.testing.expect(!metainfo_lists("d4:name1:xe", &nodes));
    try std.testing.expect(!metainfo_lists("d8:url-listi1ee", &nodes));
    try std.testing.expectEqual(@as(u32, 2), try table.add_from_metainfo(io, source, &nodes));
    var parameters: [16]magnet.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const link = try magnet.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&ws=http%3A%2F%2Fc%2Fy&ws=http://a/x&ws=ftp://d/z",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    try std.testing.expect(magnet_lists(link));
    try std.testing.expectEqual(@as(u32, 1), try table.add_from_magnet(io, link));
    var snapshot: Snapshot = .{};
    table.snapshot(io, &snapshot);
    try std.testing.expectEqual(@as(u32, 3), snapshot.count);
    try std.testing.expectEqual(Kind.http_seed, snapshot.slice()[1].kind);
    try std.testing.expectEqual(Provenance.magnet, snapshot.slice()[2].provenance);
    try std.testing.expectEqualStrings("http://c/y", snapshot.slice()[2].url_bytes());
}

test "webseed table: sync keeps catalog indices and removes absent sources" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const table = try allocator.create(Table);
    defer allocator.destroy(table);
    @import("../io/in_place.zig").assign_defaults(Table, table);
    const catalog = try allocator.create(catalog_module.Catalog);
    defer allocator.destroy(catalog);
    @import("../io/in_place.zig").assign_defaults(catalog_module.Catalog, catalog);
    var addresses: [capacity]Io.net.IpAddress = undefined;
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 80 } };
    _ = try table.add(io, .{ .bytes = "http://a/x", .address = address });
    _ = try table.add(io, .{ .bytes = "http://b/x", .address = address });
    _ = try table.add(io, .{ .bytes = "http://c/x" });
    const snapshot = try allocator.create(Snapshot);
    defer allocator.destroy(snapshot);
    table.snapshot(io, snapshot);
    var report = try sync_catalog(catalog, &addresses, snapshot);
    try std.testing.expectEqual(@as(u32, 2), report.added);
    try std.testing.expectEqual(@as(u32, 1), report.unresolved);
    try table.remove(io, "http://a/x", .url_list);
    table.snapshot(io, snapshot);
    report = try sync_catalog(catalog, &addresses, snapshot);
    try std.testing.expectEqual(@as(u32, 1), report.removed);
    try std.testing.expect(catalog.disabled[0] and !catalog.disabled[1]);
    try catalog.ban(1);
    try table.remove(io, "http://b/x", .url_list);
    table.snapshot(io, snapshot);
    _ = try sync_catalog(catalog, &addresses, snapshot);
    _ = try table.add(io, .{ .bytes = "http://a/x", .address = address });
    _ = try table.add(io, .{ .bytes = "http://b/x", .address = address });
    table.snapshot(io, snapshot);
    report = try sync_catalog(catalog, &addresses, snapshot);
    try std.testing.expectEqual(@as(u32, 2), report.added);
    try std.testing.expect(!catalog.disabled[0] and catalog.disabled[1]);
    try std.testing.expectEqual(@as(u32, 2), catalog.count);
}

test "webseed table: concurrent add remove and snapshot stay consistent" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const table = try allocator.create(Table);
    defer allocator.destroy(table);
    @import("../io/in_place.zig").assign_defaults(Table, table);
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*thread, worker| {
        thread.* = try std.Thread.spawn(.{}, churn, .{ io, table, worker });
    }
    const snapshot = try allocator.create(Snapshot);
    defer allocator.destroy(snapshot);
    for (0..200) |_| {
        table.snapshot(io, snapshot);
        try std.testing.expect(snapshot.count <= capacity);
        for (snapshot.slice()) |*entry| try std.testing.expect(std.mem.startsWith(
            u8,
            entry.url_bytes(),
            "http://w",
        ));
    }
    for (threads) |thread| thread.join();
    table.snapshot(io, snapshot);
    try std.testing.expectEqual(@as(u32, 4), snapshot.count);
}

fn churn(io: Io, table: *Table, worker: usize) void {
    var bytes: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&bytes, "http://w{d}/x", .{worker}) catch return;
    for (0..500) |_| {
        _ = table.add(io, .{ .bytes = name }) catch return;
        table.remove(io, name, .url_list) catch return;
    }
    _ = table.add(io, .{ .bytes = name }) catch return;
}
