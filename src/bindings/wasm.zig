const abi = @import("metadata.zig");

export fn zt_input_ptr() usize {
    return @intFromPtr(&abi.input);
}

export fn zt_input_capacity() u32 {
    return abi.source_bytes_max;
}

export fn zt_inspect(length: u32) u32 {
    return abi.inspect(length);
}

export fn zt_result_ptr() usize {
    return @intFromPtr(abi.result().ptr);
}

export fn zt_result_len() u32 {
    return @intCast(abi.result().len);
}

export fn zt_error_ptr() usize {
    return @intFromPtr(abi.error_name().ptr);
}

export fn zt_error_len() u32 {
    return @intCast(abi.error_name().len);
}

comptime {
    _ = @import("browser.zig");
    _ = @import("browser_tracker.zig");
    _ = @import("browser_seed.zig");
}
