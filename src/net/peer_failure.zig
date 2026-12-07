const std = @import("std");
const files = @import("../storage/files.zig");
const piece_stage = @import("../storage/piece_stage.zig");

pub const Scope = enum { peer, transfer };

pub const Local = error{
    Canceled,
    OutOfMemory,
    SystemResources,
    ProcessFdQuotaExceeded,
    SystemFdQuotaExceeded,
    ConcurrencyUnavailable,
    ClockWentBackwards,
};

pub const Storage = ErrorSetOf(files.Storage.sync) || ErrorSetOf(piece_stage.Stage.open) || error{
    NotOpenForReading,
    NotOpenForWriting,
    LockViolation,
    Unseekable,
    FileLengthMismatch,
    FileTooLarge,
    FileNotSelected,
    InvalidStorage,
    InvalidStorageRange,
    InvalidFileIndex,
    InvalidPartFile,
    StageClosed,
    StageNotVerified,
    StageIntegrityMismatch,
};

pub fn ErrorSetOf(comptime function: anytype) type {
    const info = @typeInfo(@TypeOf(function)).@"fn";
    if (info.is_generic) @compileError("error sets are reflected from non-generic functions");
    const Return = info.return_type orelse @compileError("function has no return type");
    return switch (@typeInfo(Return)) {
        .error_union => |error_union| error_union.error_set,
        .error_set => Return,
        else => error{},
    };
}

pub fn in_set(comptime Set: type, err: anyerror) bool {
    const names = @typeInfo(Set).error_set.error_names orelse
        @compileError("failure scopes require a closed error set");
    inline for (names) |name| {
        if (err == @field(anyerror, name)) return true;
    }
    return false;
}

pub fn scope(comptime Fatal: type, err: anyerror) Scope {
    return if (in_set(Local || Fatal, err)) .transfer else .peer;
}

pub const remote_samples = [_]anyerror{
    error.InvalidRequestQueue,
    error.InvalidListenPort,
    error.UploadRequestsFull,
    error.InvalidFieldType,
    error.MissingField,
    error.UnexpectedPayload,
    error.MetadataNotNegotiated,
    error.TooManyPexPeers,
    error.BufferTooSmall,
    error.TooManyPeers,
    error.ConnectionResetByPeer,
    error.ConnectionRefused,
    error.BrokenPipe,
    error.EndOfStream,
    error.Timeout,
    error.InvalidHandshake,
    error.InvalidMessageLength,
    error.InvalidPieceIndex,
    error.InvalidBlockRange,
};

pub fn expect_scopes(comptime Fatal: type, peer_errors: []const anyerror) !void {
    const names = @typeInfo(Local || Fatal).error_set.error_names.?;
    inline for (names) |name| {
        try std.testing.expectEqual(Scope.transfer, scope(Fatal, @field(anyerror, name)));
    }
    try std.testing.expectEqual(Scope.transfer, scope(Fatal, error.Canceled));
    for (peer_errors) |err| try std.testing.expectEqual(Scope.peer, scope(Fatal, err));
}

test "peer failure: only local faults and the declared fatal set end a transfer" {
    const Fatal = error{InvalidPieceLease};
    try expect_scopes(Fatal, &remote_samples);
    try expect_scopes(Storage, &remote_samples);
    try std.testing.expectEqual(Scope.peer, scope(error{}, error.InvalidPieceLease));
    try std.testing.expectEqual(Scope.peer, scope(error{}, error.NoSpaceLeft));
    for ([_]anyerror{
        error.NoSpaceLeft,
        error.AccessDenied,
        error.InputOutput,
        error.FileNotFound,
        error.FileLengthMismatch,
        error.StageCapacityExceeded,
    }) |err| try std.testing.expectEqual(Scope.transfer, scope(Storage, err));
}

test "peer failure: reflected error sets follow the function signature" {
    const Probe = struct {
        fn closed() error{ Alpha, Beta }!void {
            return error.Alpha;
        }
        fn bare() error{Gamma} {
            return error.Gamma;
        }
        fn plain() void {}
    };
    try std.testing.expect(in_set(ErrorSetOf(Probe.closed), error.Beta));
    try std.testing.expect(!in_set(ErrorSetOf(Probe.closed), error.Gamma));
    try std.testing.expect(in_set(ErrorSetOf(Probe.bare), error.Gamma));
    try std.testing.expect(!in_set(ErrorSetOf(Probe.plain), error.Gamma));
    try std.testing.expect(in_set(ErrorSetOf(files.Storage.sync), error.NoSpaceLeft));
}

pub fn retryable(err: anyerror) bool {
    return switch (err) {
        error.ProxyRefused,
        error.ProxyUdpAssociateFailed,
        error.AssociationClosed,
        error.AuthenticationRejected,
        error.AuthenticationUnsupported,
        error.UploadPieceUnavailable,
        error.PexForbiddenAddress,
        error.PexNotNegotiated,
        error.PexInvalidMessage,
        error.PexInvalidHandshake,
        error.PexRateLimited,
        error.PexSourceCapacityExceeded,
        error.ConnectionRefused,
        error.PortUnreachable,
        error.ConnectionAborted,
        error.BrokenPipe,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.SocketUnconnected,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        error.ConnectionTimedOut,
        error.Timeout,
        error.EndOfStream,
        error.TruncatedFrame,
        error.InfoHashMismatch,
        error.PeerIdMismatch,
        error.InvalidProtocol,
        error.InvalidHandshake,
        error.TooManyPackets,
        error.BitfieldOutOfOrder,
        error.UnexpectedExtension,
        error.InvalidMessageLength,
        error.UnsupportedMessage,
        error.InvalidPieceIndex,
        error.InvalidBlockRange,
        error.InvalidBitfield,
        error.MessageTooLarge,
        error.HashMismatch,
        error.MissingInitialAvailability,
        error.UnexpectedFastExtension,
        error.UnexpectedPiece,
        error.UnexpectedReject,
        error.AllowedFastFull,
        error.DuplicateUpload,
        error.UploadsFull,
        error.TrackerExchangeInvalidMessage,
        error.SslCertificateRequired,
        error.PeerRelayFull,
        => true,
        else => false,
    };
}

test "download: retries distinguish peer failures from storage and resource errors" {
    for ([_]anyerror{
        error.HashMismatch,
        error.UploadPieceUnavailable,
        error.MissingInitialAvailability,
        error.UnexpectedReject,
        error.TrackerExchangeInvalidMessage,
        error.SslCertificateRequired,
        error.PeerRelayFull,
        error.PexForbiddenAddress,
        error.PexInvalidMessage,
        error.PexSourceCapacityExceeded,
        error.TooManyPexPeers,
        error.Timeout,
        error.ConnectionAborted,
        error.BrokenPipe,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.InvalidHandshake,
        error.TooManyPackets,
        error.EngineBusy,
        error.BufferTooSmall,
    }) |err| try std.testing.expectEqual(Scope.peer, scope(Storage, err));
    for ([_]anyerror{
        error.ClockWentBackwards,
        error.AccessDenied,
        error.SystemResources,
        error.NoSpaceLeft,
        error.Canceled,
    }) |err| try std.testing.expectEqual(Scope.transfer, scope(Storage, err));
    try std.testing.expect(retryable(error.ConnectionResetByPeer));
    try std.testing.expect(!retryable(error.NoSpaceLeft));
}

pub fn read_error(err: anyerror, partial_frame: bool) anyerror {
    if (!partial_frame) return err;
    return switch (err) {
        error.EndOfStream,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.ConnectionAborted,
        error.SocketUnconnected,
        => error.TruncatedFrame,
        else => err,
    };
}

test "download: connection closure preserves partial frame diagnostics" {
    const closed = [_]anyerror{
        error.EndOfStream,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.ConnectionAborted,
        error.SocketUnconnected,
    };
    for (closed) |err| {
        try std.testing.expectEqual(error.TruncatedFrame, read_error(err, true));
        try std.testing.expectEqual(err, read_error(err, false));
    }
    for ([_]anyerror{ error.Timeout, error.Canceled, error.SystemResources }) |err| {
        try std.testing.expectEqual(err, read_error(err, true));
    }
}

pub fn transport_retryable(err: anyerror) bool {
    return switch (err) {
        error.ConnectionRefused,
        error.PortUnreachable,
        error.ConnectionAborted,
        error.BrokenPipe,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.SocketUnconnected,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        error.ConnectionTimedOut,
        error.Timeout,
        error.EndOfStream,
        error.UnexpectedEof,
        error.TruncatedFrame,
        error.ProxyRefused,
        error.ProxyUdpAssociateFailed,
        error.AssociationClosed,
        => true,
        else => false,
    };
}

test "peer failure: a proxy refusing one destination lets the transfer try another transport" {
    try std.testing.expect(transport_retryable(error.ProxyRefused));
    try std.testing.expect(!transport_retryable(error.AuthenticationRejected));
    for ([_]anyerror{
        error.ProxyRefused,
        error.ProxyUdpAssociateFailed,
        error.AssociationClosed,
        error.AuthenticationRejected,
        error.AuthenticationUnsupported,
    }) |err| try std.testing.expect(retryable(err));
}
