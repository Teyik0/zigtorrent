const std = @import("std");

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
    try std.testing.expect(retryable(error.HashMismatch));
    try std.testing.expect(retryable(error.UploadPieceUnavailable));
    try std.testing.expect(retryable(error.MissingInitialAvailability));
    try std.testing.expect(retryable(error.UnexpectedReject));
    try std.testing.expect(retryable(error.TrackerExchangeInvalidMessage));
    try std.testing.expect(retryable(error.SslCertificateRequired));
    try std.testing.expect(retryable(error.PeerRelayFull));
    try std.testing.expect(!retryable(error.UploadIntegrityMismatch));
    try std.testing.expect(retryable(error.PexForbiddenAddress));
    try std.testing.expect(retryable(error.PexInvalidMessage));
    try std.testing.expect(retryable(error.PexSourceCapacityExceeded));
    try std.testing.expect(!retryable(error.TooManyPexPeers));
    try std.testing.expect(retryable(error.Timeout));
    try std.testing.expect(retryable(error.ConnectionAborted));
    try std.testing.expect(retryable(error.BrokenPipe));
    try std.testing.expect(retryable(error.ConnectionReset));
    try std.testing.expect(retryable(error.ConnectionClosed));
    try std.testing.expect(retryable(error.InvalidHandshake));
    try std.testing.expect(retryable(error.TooManyPackets));
    try std.testing.expect(!retryable(error.EngineBusy));
    try std.testing.expect(!retryable(error.ClockWentBackwards));
    try std.testing.expect(!retryable(error.BufferTooSmall));
    try std.testing.expect(!retryable(error.AccessDenied));
    try std.testing.expect(!retryable(error.SystemResources));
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
