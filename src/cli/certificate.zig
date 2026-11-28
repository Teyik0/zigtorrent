const std = @import("std");
const zigtorrent = @import("zigtorrent");
const chain = zigtorrent.certificate_chain;
const Io = std.Io;

const Inputs = struct {
    bytes: [(chain.chain_max + 1) * (chain.certificate_bytes_max + 1)]u8 = undefined,
    used: usize = 0,
    spans: [chain.chain_max]chain.Span = undefined,

    fn append(self: *Inputs, io: Io, path: []const u8) !chain.Span {
        const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
        defer file.close(io);
        if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
        const buffer = self.bytes[self.used..][0 .. chain.certificate_bytes_max + 1];
        const length = try file.readPositionalAll(io, buffer, 0);
        if (length > chain.certificate_bytes_max) return error.CertificateInputTooLarge;
        if (length == 0) return error.InvalidCertificateEncoding;
        const span: chain.Span = .{
            .start = @intCast(self.used),
            .end = @intCast(self.used + length),
        };
        self.used += length;
        return span;
    }
};

pub fn run(io: Io, args: []const []const u8, writer: *Io.Writer) !void {
    if (args.len < 6 or args.len > 5 + chain.chain_max) return error.InvalidArguments;
    const now_sec = std.fmt.parseInt(u64, args[3], 10) catch return error.InvalidArguments;
    var inputs: Inputs = undefined;
    zigtorrent.in_place.assign_defaults(Inputs, &inputs);
    const root_span = try inputs.append(io, args[4]);
    const chain_start = inputs.used;
    for (args[5..], 0..) |path, index| {
        const span = try inputs.append(io, path);
        inputs.spans[index] = .{
            .start = @intCast(span.start - chain_start),
            .end = @intCast(span.end - chain_start),
        };
    }
    var workspace: chain.Workspace = undefined;
    const verified = try chain.verify(.{
        .chain = .{
            .bytes = inputs.bytes[chain_start..inputs.used],
            .spans = inputs.spans[0 .. args.len - 5],
        },
        .roots = .{ .bytes = inputs.bytes[0..root_span.end], .spans = &.{root_span} },
        .hostname = args[2],
        .now_sec = now_sec,
    }, &workspace);
    const profile = switch (verified.public_key) {
        .ed25519 => "Ed25519",
        .ecdsa_p256 => "ECDSA P256",
        .ecdsa_p384 => "ECDSA P384",
        .rsa => "RSA",
    };
    try writer.print("certificate chain verified\nprofile: {s} server\ncertificates: {d}\n", .{
        profile,
        verified.chain_len,
    });
    try writer.flush();
}
