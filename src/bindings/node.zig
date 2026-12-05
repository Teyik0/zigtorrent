const std = @import("std");
const abi = @import("zigtorrent").metadata_abi;
const native = @import("zigtorrent").native_abi;
const engine = @import("zigtorrent").engine_abi;

comptime {
    _ = native;
    _ = @import("zigtorrent").ffi_async;
}

pub const std_options: std.Options = .{
    .signal_stack_size = null,
    .unexpected_error_tracing = @import("builtin").os.tag == .windows,
};

const api = @import("zigtorrent").node_api;
const asynchronous = @import("zigtorrent").node_async;
const Env = api.Env;
const Value = api.Value;
const CallbackInfo = api.CallbackInfo;
const Source = struct { data: ?*anyopaque, length: usize };
const InputOptions = struct { bytes_max: usize };

fn fail(env: Env, message: [*:0]const u8) Value {
    _ = api.napi_throw_error(env, message, message);
    return null;
}

fn type_error(env: Env, message: [*:0]const u8) Value {
    _ = api.napi_throw_type_error(env, "InvalidInput", message);
    return null;
}

fn get_source(env: Env, info: CallbackInfo, options: InputOptions) ?Source {
    var argc: usize = 1;
    var arguments: [1]Value = .{null};
    if (api.napi_get_cb_info(env, info, &argc, &arguments, null, null) != 0) {
        _ = fail(env, "NodeApiFailure");
        return null;
    }
    var is_typedarray = false;
    if (argc == 0 or api.napi_is_typedarray(env, arguments[0], &is_typedarray) != 0 or
        !is_typedarray)
    {
        _ = type_error(env, "ExpectedUint8Array");
        return null;
    }
    return typed_source(env, arguments[0], options);
}

fn typed_source(env: Env, value: Value, options: InputOptions) ?Source {
    var array_type: c_int = 0;
    var length: usize = 0;
    var data: ?*anyopaque = null;
    var backing: Value = null;
    var offset: usize = 0;
    if (api.napi_get_typedarray_info(
        env,
        value,
        &array_type,
        &length,
        &data,
        &backing,
        &offset,
    ) != 0) {
        _ = fail(env, "NodeApiFailure");
        return null;
    }
    var is_arraybuffer = false;
    var detached = false;
    if (array_type != 1 or api.napi_is_arraybuffer(env, backing, &is_arraybuffer) != 0 or
        !is_arraybuffer)
    {
        _ = type_error(env, "ExpectedUnsharedUint8Array");
        return null;
    }
    if (api.napi_is_detached_arraybuffer(env, backing, &detached) != 0 or detached) {
        _ = type_error(env, "DetachedArrayBuffer");
        return null;
    }
    if (length > options.bytes_max) {
        _ = fail(env, "InputTooLarge");
        return null;
    }
    if (length != 0 and data == null) {
        _ = type_error(env, "InvalidArrayBuffer");
        return null;
    }
    return .{ .data = data, .length = length };
}

fn inspect(env: Env, info: CallbackInfo) callconv(.c) Value {
    const source = get_source(env, info, .{ .bytes_max = abi.source_bytes_max }) orelse return null;
    const pointer: ?[*]const u8 = if (source.data) |data| @ptrCast(data) else null;
    const lease = native.zt_inspect_begin(pointer, source.length);
    if (lease == 0) return fail(env, "EngineBusy");
    defer _ = native.zt_release(lease);
    if (native.zt_inspect_status(lease) != 0) return torrent_error(env, lease);
    const pointer_bytes = native.zt_result_ptr(lease);
    const length = native.zt_result_len(lease);
    if (pointer_bytes == 0 or length == 0) return fail(env, "InvalidNativeResult");
    const bytes: [*]const u8 = @ptrFromInt(pointer_bytes);
    var result: Value = null;
    if (api.napi_create_buffer_copy(env, length, bytes, null, &result) != 0) {
        return fail(env, "NodeApiFailure");
    }
    return result;
}

fn torrent_error(env: Env, lease: u32) Value {
    const pointer = native.zt_error_ptr(lease);
    const name_length = native.zt_error_len(lease);
    if (pointer == 0 or name_length == 0) return fail(env, "InvalidTorrent");
    const bytes: [*]const u8 = @ptrFromInt(pointer);
    const name = bytes[0..name_length];
    var message: [128]u8 = undefined;
    const length = @min(name.len, message.len - 1);
    @memcpy(message[0..length], name[0..length]);
    message[length] = 0;
    _ = api.napi_throw_error(env, "InvalidTorrent", message[0..length :0].ptr);
    return null;
}

fn engine_open(env: Env, info: CallbackInfo) callconv(.c) Value {
    var argc: usize = 1;
    var args: [1]Value = .{null};
    if (api.napi_get_cb_info(env, info, &argc, &args, null, null) != 0 or argc != 1) {
        return fail(env, "InvalidCallback");
    }
    var callback_type: c_int = 0;
    if (api.napi_typeof(env, args[0], &callback_type) != 0 or callback_type != 7) {
        return fail(env, "InvalidCallback");
    }
    asynchronous.open(env, args[0]) catch |err| return fail(env, @errorName(err));
    var result: Value = null;
    if (api.napi_create_uint32(env, asynchronous.requests_max, &result) != 0) {
        return fail(env, "NodeApiFailure");
    }
    return result;
}

fn engine_submit(env: Env, info: CallbackInfo) callconv(.c) Value {
    var argc: usize = 2;
    var args: [2]Value = .{ null, null };
    if (api.napi_get_cb_info(env, info, &argc, &args, null, null) != 0 or argc != 2) {
        return fail(env, "InvalidEngineRequest");
    }
    var id: u32 = 0;
    if (api.napi_get_value_uint32(env, args[1], &id) != 0) return fail(env, "InvalidRequestId");
    const source = typed_source(env, args[0], .{ .bytes_max = engine.request_bytes_max }) orelse return null;
    const pointer = source.data orelse return fail(env, "InvalidEngineRequest");
    const bytes: [*]const u8 = @ptrCast(pointer);
    asynchronous.submit(env, bytes[0..source.length], id) catch |err| {
        return fail(env, @errorName(err));
    };
    var result: Value = null;
    _ = api.napi_get_undefined(env, &result);
    return result;
}

pub export fn napi_get_module_api_version_v1() callconv(.c) i32 {
    return 8;
}

pub export fn napi_register_module_v1(env: Env, exports: Value) callconv(.c) Value {
    if (!api.resolve()) return null;
    var function: Value = null;
    if (api.napi_create_function(env, "inspect", "inspect".len, inspect, null, &function) != 0) {
        return fail(env, "NodeApiFailure");
    }
    if (api.napi_set_named_property(env, exports, "inspect", function) != 0) {
        return fail(env, "NodeApiFailure");
    }
    if (api.napi_create_function(env, "engine_open", 11, engine_open, null, &function) != 0 or
        api.napi_set_named_property(env, exports, "engine_open", function) != 0)
    {
        return fail(env, "NodeApiFailure");
    }
    if (api.napi_create_function(env, "engine_submit", 13, engine_submit, null, &function) != 0 or
        api.napi_set_named_property(env, exports, "engine_submit", function) != 0)
    {
        return fail(env, "NodeApiFailure");
    }
    return exports;
}
