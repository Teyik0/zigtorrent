const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const api = @import("root.zig");
const catalog_module = @import("catalog.zig");
const staging = @import("../storage/piece_stage.zig");
const peer_failure = @import("../net/peer_failure.zig");

pub const Request = struct {
    source_index: u32,
    piece_index: u32,
    options: api.Options,
};

pub fn download_v1(
    io: std.Io,
    torrent: @import("../torrent/metainfo.zig").Torrent,
    catalog: *catalog_module.Catalog,
    stage: *staging.Stage,
    request: Request,
    workspace: *api.Workspace,
) !void {
    var source = try source_for(catalog, request.source_index);
    if (catalog.kinds[request.source_index] == .http_seed)
        return download_http_seed_v1(io, torrent, catalog, stage, request, workspace);
    const result = api.download_v1(
        io,
        torrent,
        request.piece_index,
        &source,
        stage,
        admitted_options(catalog, request.options),
        workspace,
    );
    try catalog.ban_corrupted(request.source_index, source.disabled);
    try result;
}

fn download_http_seed_v1(
    io: std.Io,
    torrent: @import("../torrent/metainfo.zig").Torrent,
    catalog: *catalog_module.Catalog,
    stage: *staging.Stage,
    request: Request,
    workspace: *api.Workspace,
) !void {
    const now_ms = std.Io.Clock.awake.now(io).toMilliseconds();
    try catalog.admit_http_seed(request.source_index, now_ms);
    var source = try source_for(catalog, request.source_index);
    const result = api.download_http_seed_v1(
        io,
        torrent,
        request.piece_index,
        &source,
        stage,
        admitted_options(catalog, request.options),
        workspace,
    );
    try catalog.ban_corrupted(request.source_index, source.disabled);
    if (result) |_| {} else |err| if (lookup_failure(err)) {
        catalog.defer_lookup(request.source_index, now_ms);
        return err;
    }
    const report: catalog_module.HttpSeedResult = if (result) |_|
        .success
    else |err| if (source.retry_after_sec) |seconds|
        .{ .busy = seconds }
    else if (source_failure(err))
        .failure
    else
        return err;
    try catalog.record_http_seed(request.source_index, .{ .now_ms = now_ms, .result = report });
    try result;
}

pub fn download_v2(
    io: std.Io,
    torrent: @import("../torrent/metainfo_v2.zig").Torrent,
    catalog: *catalog_module.Catalog,
    stage: *staging.Stage,
    request: Request,
    workspace: *api.Workspace,
) !void {
    var source = try source_for(catalog, request.source_index);
    if (catalog.kinds[request.source_index] == .http_seed)
        return download_http_seed_v2(io, torrent, catalog, stage, request, workspace);
    const result = api.download_v2(
        io,
        torrent,
        request.piece_index,
        &source,
        stage,
        admitted_options(catalog, request.options),
        workspace,
    );
    try catalog.ban_corrupted(request.source_index, source.disabled);
    try result;
}

fn download_http_seed_v2(
    io: std.Io,
    torrent: @import("../torrent/metainfo_v2.zig").Torrent,
    catalog: *catalog_module.Catalog,
    stage: *staging.Stage,
    request: Request,
    workspace: *api.Workspace,
) !void {
    const now_ms = std.Io.Clock.awake.now(io).toMilliseconds();
    try catalog.admit_http_seed(request.source_index, now_ms);
    var source = try source_for(catalog, request.source_index);
    const result = api.download_http_seed_v2(
        io,
        torrent,
        request.piece_index,
        &source,
        stage,
        admitted_options(catalog, request.options),
        workspace,
    );
    try record_http_seed(catalog, request.source_index, .{
        .now_ms = now_ms,
        .source = source,
        .result = result,
    });
}

const HttpSeedOutcome = struct {
    now_ms: i64,
    source: api.Source,
    result: anyerror!void,
};

fn record_http_seed(
    catalog: *catalog_module.Catalog,
    index: u32,
    outcome: HttpSeedOutcome,
) !void {
    try catalog.ban_corrupted(index, outcome.source.disabled);
    const report: catalog_module.HttpSeedResult = if (outcome.result) |_|
        .success
    else |err| if (outcome.source.retry_after_sec) |seconds|
        .{ .busy = seconds }
    else if (source_failure(err))
        .failure
    else
        return err;
    try catalog.record_http_seed(index, .{ .now_ms = outcome.now_ms, .result = report });
    try outcome.result;
}

fn admitted_options(catalog: *const catalog_module.Catalog, options: api.Options) api.Options {
    var admitted = options;
    admitted.local_network_allowed = options.local_network_allowed or
        catalog.local_network_allowed;
    return admitted;
}

fn source_for(catalog: *catalog_module.Catalog, index: u32) !api.Source {
    const bytes = try catalog.url_bytes(index);
    return .{
        .url = bytes,
        .provenance = catalog.provenance[index],
        .disabled = catalog.disabled[index],
    };
}

test "webseed adapter rejects invalid source before metadata or staging access" {
    const catalog = try std.testing.allocator.create(catalog_module.Catalog);
    defer std.testing.allocator.destroy(catalog);
    in_place.assign_defaults(@TypeOf(catalog.*), catalog);
    const request: Request = .{
        .source_index = 0,
        .piece_index = 0,
        .options = .{
            .address = .{ .ip4 = .loopback(80) },
            .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
            .metadata_authenticated = false,
        },
    };
    try std.testing.expectError(
        error.InvalidWebseedIndex,
        download_v1(testing_io, undefined, catalog, undefined, request, undefined),
    );
    try std.testing.expectError(
        error.InvalidWebseedIndex,
        download_v2(testing_io, undefined, catalog, undefined, request, undefined),
    );
}

pub fn lookup_failure(err: anyerror) bool {
    return err == error.WebseedUnresolved or err == error.UnresolvedAddress;
}

pub const WebseedFatal = peer_failure.Storage || error{
    InvalidWebseedIndex,
    InvalidPieceLease,
    PieceAlreadyVerified,
    PieceAlreadyDownloading,
    PieceNotDownloading,
    InvalidSlotIndex,
    SlotBusy,
    InvalidWorkerIndex,
    InvalidSwarmState,
};

pub fn source_failure(err: anyerror) bool {
    return peer_failure.scope(WebseedFatal, err) == .peer;
}

test "webseed adapter: remote source faults back off the source while local faults stop" {
    try peer_failure.expect_scopes(WebseedFatal, &peer_failure.remote_samples);
    for ([_]anyerror{
        error.MerkleRootMismatch,
        error.RedirectRejected,
        error.StatusRejected,
        error.TruncatedBody,
        error.SsrfRejected,
        error.WebseedUnresolved,
        error.HttpSeedUnsupported,
        error.ConnectionResetByPeer,
        error.ProxyRefused,
    }) |err| try std.testing.expect(source_failure(err));
    for ([_]anyerror{
        error.NoSpaceLeft,
        error.Canceled,
        error.SystemResources,
        error.InvalidWebseedIndex,
        error.InvalidPieceLease,
        error.StageCapacityExceeded,
    }) |err| try std.testing.expect(!source_failure(err));
}
