const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const bytes_max = zigtorrent.certificate_trust_bundle.bytes_max;

pub const Root = struct {
    bytes: [bytes_max + 1]u8 = undefined,

    pub fn load(self: *Root, io: Io, path: []const u8) ![]const u8 {
        const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
        defer file.close(io);
        if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
        const length = try file.readPositionalAll(io, &self.bytes, 0);
        if (length > bytes_max) return error.CertificateInputTooLarge;
        if (length == 0) return error.InvalidCertificateEncoding;
        const root_der = self.bytes[0..length];
        var spans: [zigtorrent.certificate_chain.roots_max]zigtorrent.certificate_chain.Span =
            undefined;
        _ = try zigtorrent.certificate_trust_bundle.parse(root_der, &spans);
        return root_der;
    }
};
