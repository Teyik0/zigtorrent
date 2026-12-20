const std = @import("std");
const testing_io = @import("io_testing").io();
const context = @import("context.zig");
const peer = @import("metadata_peer.zig");

fn transfer(mode: peer.Mode, expected: ?[]const u8, custom: ?[]const u8, existing: bool) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var info_buffer: [22000]u8 = undefined;
    const info = custom orelse peer.large_info(&info_buffer);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &digest, .{});
    const hash = std.fmt.bytesToHex(digest, .lower);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{listener.socket.address});
    var worker = try io.concurrent(peer.serve, .{ io, &listener, mode, info, null });
    defer _ = worker.cancel(io) catch {};
    if (existing) try test_context.write("info", "preserve");
    const result = try test_context.invoke(&.{
        "metadata", &hash, text, "info", if (mode == .stall) "100" else "2000",
    });
    try worker.await(io);
    try context.expect_result(result, expected);
    if (expected == null) {
        try test_context.expect_file("info", info);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "verified metadata:") != null);
    } else if (existing) {
        try test_context.expect_file("info", "preserve");
    } else {
        try std.testing.expectError(
            error.FileNotFound,
            test_context.directory.dir.openFile(io, "info", .{}),
        );
    }
}

test "integration metadata: test_multiblock_fragmented_transfer" {
    try transfer(.valid, null, null, false);
}

test "integration metadata: test_updated_remote_id_while_request_in_flight" {
    try transfer(.updated_id, null, null, false);
}

test "integration metadata: test_unverified_metadata_request_is_rejected" {
    try transfer(.request_before_verified, null, null, false);
}

test "integration metadata: test_peer_rejection" {
    try transfer(.reject, "MetadataRejected", null, false);
}

test "integration metadata: test_peer_disables_metadata" {
    try transfer(.disabled, "MetadataDisabled", null, false);
}

test "integration metadata: test_global_deadline" {
    try transfer(.stall, "Timeout", null, false);
}

test "integration metadata: test_work_budget" {
    try transfer(.flood, "MetadataFrameLimit", null, false);
}

test "integration metadata: test_oversized_frame" {
    try transfer(.oversized_frame, "MessageTooLarge", null, false);
}

test "integration metadata: test_truncated_frame" {
    try transfer(.truncated, "TruncatedFrame", null, false);
}

test "integration metadata: test_metadata_capacity" {
    try transfer(.oversized_metadata, "MetadataTooLarge", null, false);
}

test "integration metadata: test_unrequested_block" {
    try transfer(.unsolicited, "UnsolicitedMetadata", null, false);
}

test "integration metadata: test_inconsistent_size" {
    try transfer(.size_mismatch, "SizeMismatch", null, false);
}

test "integration metadata: test_hash_failure_does_not_create_output" {
    try transfer(.corrupt, "HashMismatch", null, false);
}

test "integration metadata: test_infohash_binding" {
    try transfer(.wrong_hash, "InfoHashMismatch", null, false);
}

test "integration metadata: test_extensions_required" {
    try transfer(.unsupported, "ExtensionsUnsupported", null, false);
}

test "integration metadata: test_matching_hash_does_not_bypass_canonicality" {
    try transfer(.valid, "UnsortedKeys", "d1:bi1e1:ai2ee", false);
}

test "integration metadata: test_existing_file_is_preserved" {
    try transfer(.valid, "PathAlreadyExists", null, true);
}
