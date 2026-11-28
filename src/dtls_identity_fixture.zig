const std = @import("std");
const identity_module = @import("net/dtls/identity.zig");
const dtls = @import("net/dtls/root.zig");

pub fn main(init: std.process.Init) !void {
    var identity = try identity_module.Identity.init(.{
        .private_seed = @splat(0x42),
        .now_sec = 1793741712,
    });
    defer identity.clear();
    const certificate = try identity.certificate_bytes();
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("transcript", &hash, .{});
    var signature_buffer: [72]u8 = undefined;
    const signature = try identity.sign_hash(hash, &signature_buffer);
    var fingerprint_buffer: [identity_module.fingerprint_text_bytes]u8 = undefined;
    const fingerprint = try identity.fingerprint.encode(&fingerprint_buffer);
    var output: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &output);
    try writer.interface.print(
        "{{\"certificate\":\"{x}\",\"signature\":\"{x}\",\"fingerprint\":\"{s}\"," ++
            "\"layout\":{{\"sender\":{d},\"receiver\":{d},\"identity\":{d}," ++
            "\"reassembler\":{d},\"reassembly_workspace\":{d}," ++
            "\"flight\":{d},\"flight_workspace\":{d}}}}}\n",
        .{
            certificate,
            signature,
            fingerprint,
            @sizeOf(dtls.record.Sender),
            @sizeOf(dtls.record.Receiver),
            @sizeOf(dtls.identity.Identity),
            @sizeOf(dtls.fragments.Reassembler),
            @sizeOf(dtls.fragments.Workspace),
            @sizeOf(dtls.flight.Flight),
            @sizeOf(dtls.flight.Workspace),
        },
    );
    try writer.interface.flush();
}
