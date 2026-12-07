const std = @import("std");
const builtin = @import("builtin");

pub const Env = *opaque {};
pub const Value = ?*opaque {};
pub const CallbackInfo = *opaque {};
pub const Callback = *const fn (Env, CallbackInfo) callconv(.c) Value;
pub const Status = c_int;
pub const ThreadsafeFunction = *opaque {};
pub const CallJs = *const fn (?Env, Value, ?*anyopaque, ?*anyopaque) callconv(.c) void;
pub const Finalize = *const fn (?Env, ?*anyopaque, ?*anyopaque) callconv(.c) void;
pub const Cleanup = *const fn (?*anyopaque) callconv(.c) void;

const resolves_at_load = builtin.os.tag == .windows;

const Functions = struct {
    napi_create_function: *const fn (
        Env,
        [*:0]const u8,
        usize,
        Callback,
        ?*anyopaque,
        *Value,
    ) callconv(.c) Status,
    napi_set_named_property: *const fn (Env, Value, [*:0]const u8, Value) callconv(.c) Status,
    napi_get_cb_info: *const fn (
        Env,
        CallbackInfo,
        *usize,
        [*]Value,
        ?*Value,
        ?*?*anyopaque,
    ) callconv(.c) Status,
    napi_is_typedarray: *const fn (Env, Value, *bool) callconv(.c) Status,
    napi_get_typedarray_info: *const fn (
        Env,
        Value,
        *c_int,
        *usize,
        *?*anyopaque,
        *Value,
        *usize,
    ) callconv(.c) Status,
    napi_is_arraybuffer: *const fn (Env, Value, *bool) callconv(.c) Status,
    napi_is_detached_arraybuffer: *const fn (Env, Value, *bool) callconv(.c) Status,
    napi_create_buffer_copy: *const fn (
        Env,
        usize,
        [*]const u8,
        ?*?*anyopaque,
        *Value,
    ) callconv(.c) Status,
    napi_throw_error: *const fn (Env, ?[*:0]const u8, [*:0]const u8) callconv(.c) Status,
    napi_throw_type_error: *const fn (Env, ?[*:0]const u8, [*:0]const u8) callconv(.c) Status,
    napi_create_string_utf8: *const fn (Env, [*]const u8, usize, *Value) callconv(.c) Status,
    napi_create_uint32: *const fn (Env, u32, *Value) callconv(.c) Status,
    napi_get_value_uint32: *const fn (Env, Value, *u32) callconv(.c) Status,
    napi_get_null: *const fn (Env, *Value) callconv(.c) Status,
    napi_get_undefined: *const fn (Env, *Value) callconv(.c) Status,
    napi_call_function: *const fn (
        Env,
        Value,
        Value,
        usize,
        [*]const Value,
        *Value,
    ) callconv(.c) Status,
    napi_create_threadsafe_function: *const fn (
        Env,
        Value,
        Value,
        Value,
        usize,
        usize,
        ?*anyopaque,
        ?Finalize,
        ?*anyopaque,
        CallJs,
        *ThreadsafeFunction,
    ) callconv(.c) Status,
    napi_call_threadsafe_function: *const fn (
        ThreadsafeFunction,
        ?*anyopaque,
        c_int,
    ) callconv(.c) Status,
    napi_release_threadsafe_function: *const fn (ThreadsafeFunction, c_int) callconv(.c) Status,
    napi_add_env_cleanup_hook: *const fn (Env, Cleanup, ?*anyopaque) callconv(.c) Status,
    napi_remove_env_cleanup_hook: *const fn (Env, Cleanup, ?*anyopaque) callconv(.c) Status,
    napi_acquire_threadsafe_function: *const fn (ThreadsafeFunction) callconv(.c) Status,
    napi_ref_threadsafe_function: *const fn (Env, ThreadsafeFunction) callconv(.c) Status,
    napi_unref_threadsafe_function: *const fn (Env, ThreadsafeFunction) callconv(.c) Status,
    napi_typeof: *const fn (Env, Value, *c_int) callconv(.c) Status,
};

pub const napi_create_function = import("napi_create_function");
pub const napi_set_named_property = import("napi_set_named_property");
pub const napi_get_cb_info = import("napi_get_cb_info");
pub const napi_is_typedarray = import("napi_is_typedarray");
pub const napi_get_typedarray_info = import("napi_get_typedarray_info");
pub const napi_is_arraybuffer = import("napi_is_arraybuffer");
pub const napi_is_detached_arraybuffer = import("napi_is_detached_arraybuffer");
pub const napi_create_buffer_copy = import("napi_create_buffer_copy");
pub const napi_throw_error = import("napi_throw_error");
pub const napi_throw_type_error = import("napi_throw_type_error");
pub const napi_create_string_utf8 = import("napi_create_string_utf8");
pub const napi_create_uint32 = import("napi_create_uint32");
pub const napi_get_value_uint32 = import("napi_get_value_uint32");
pub const napi_get_null = import("napi_get_null");
pub const napi_get_undefined = import("napi_get_undefined");
pub const napi_call_function = import("napi_call_function");
pub const napi_create_threadsafe_function = import("napi_create_threadsafe_function");
pub const napi_call_threadsafe_function = import("napi_call_threadsafe_function");
pub const napi_release_threadsafe_function = import("napi_release_threadsafe_function");
pub const napi_add_env_cleanup_hook = import("napi_add_env_cleanup_hook");
pub const napi_remove_env_cleanup_hook = import("napi_remove_env_cleanup_hook");
pub const napi_acquire_threadsafe_function = import("napi_acquire_threadsafe_function");
pub const napi_ref_threadsafe_function = import("napi_ref_threadsafe_function");
pub const napi_unref_threadsafe_function = import("napi_unref_threadsafe_function");
pub const napi_typeof = import("napi_typeof");

fn import(comptime name: []const u8) Import(name) {
    if (resolves_at_load) return Forwarder(name).call;
    return @extern(@FieldType(Functions, name), .{ .name = name });
}

fn Import(comptime name: []const u8) type {
    if (resolves_at_load) return @TypeOf(Forwarder(name).call);
    return @FieldType(Functions, name);
}

fn Forwarder(comptime name: []const u8) type {
    return struct {
        const Function = @typeInfo(@FieldType(Functions, name)).pointer.child;
        const params = @typeInfo(Function).@"fn".param_types;

        fn P(comptime index: usize) type {
            return params[index].?;
        }

        fn loaded() @FieldType(Functions, name) {
            std.debug.assert(resolve_state.load(.acquire) == resolve_state_resolved);
            return @field(functions_loaded, name);
        }

        fn call1(a: P(0)) Status {
            return loaded()(a);
        }
        fn call2(a: P(0), b: P(1)) Status {
            return loaded()(a, b);
        }
        fn call3(a: P(0), b: P(1), c: P(2)) Status {
            return loaded()(a, b, c);
        }
        fn call4(a: P(0), b: P(1), c: P(2), d: P(3)) Status {
            return loaded()(a, b, c, d);
        }
        fn call5(a: P(0), b: P(1), c: P(2), d: P(3), e: P(4)) Status {
            return loaded()(a, b, c, d, e);
        }
        fn call6(a: P(0), b: P(1), c: P(2), d: P(3), e: P(4), f: P(5)) Status {
            return loaded()(a, b, c, d, e, f);
        }
        fn call7(a: P(0), b: P(1), c: P(2), d: P(3), e: P(4), f: P(5), g: P(6)) Status {
            return loaded()(a, b, c, d, e, f, g);
        }
        fn call11(
            a: P(0),
            b: P(1),
            c: P(2),
            d: P(3),
            e: P(4),
            f: P(5),
            g: P(6),
            h: P(7),
            i: P(8),
            j: P(9),
            k: P(10),
        ) Status {
            return loaded()(a, b, c, d, e, f, g, h, i, j, k);
        }

        const call = switch (params.len) {
            1 => call1,
            2 => call2,
            3 => call3,
            4 => call4,
            5 => call5,
            6 => call6,
            7 => call7,
            11 => call11,
            else => @compileError("unsupported Node-API arity"),
        };
    };
}

const resolve_state_unresolved: u8 = 0;
const resolve_state_resolving: u8 = 1;
const resolve_state_resolved: u8 = 2;
var resolve_state = std.atomic.Value(u8).init(resolve_state_unresolved);
var functions_loaded: Functions = undefined;

const kernel32 = struct {
    const Module = *opaque {};
    extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?Module;
    extern "kernel32" fn GetProcAddress(
        module: Module,
        name: [*:0]const u8,
    ) callconv(.winapi) ?*const anyopaque;
};

const host_module_names = [_]?[*:0]const u16{
    null,
    std.unicode.utf8ToUtf16LeStringLiteral("node.dll"),
    std.unicode.utf8ToUtf16LeStringLiteral("libnode.dll"),
};

pub fn resolve() bool {
    if (!resolves_at_load) return true;
    while (true) {
        const observed = resolve_state.cmpxchgWeak(
            resolve_state_unresolved,
            resolve_state_resolving,
            .acquire,
            .acquire,
        ) orelse {
            const resolved = resolve_host();
            const state_next = if (resolved) resolve_state_resolved else resolve_state_unresolved;
            resolve_state.store(state_next, .release);
            return resolved;
        };
        if (observed == resolve_state_resolved) return true;
        std.atomic.spinLoopHint();
    }
}

fn resolve_host() bool {
    for (host_module_names) |module_name| {
        const module = kernel32.GetModuleHandleW(module_name) orelse continue;
        if (resolve_module(module)) return true;
    }
    return false;
}

fn resolve_module(module: kernel32.Module) bool {
    var candidate: Functions = undefined;
    inline for (@typeInfo(Functions).@"struct".field_names) |name| {
        const address = kernel32.GetProcAddress(module, name.ptr) orelse return false;
        @field(candidate, name) = @ptrCast(@alignCast(address));
    }
    functions_loaded = candidate;
    return true;
}

test "node api binds host symbols without load-time lookup off windows" {
    if (resolves_at_load) return error.SkipZigTest;
    try std.testing.expect(resolve());
    inline for (@typeInfo(Functions).@"struct".field_names) |name| {
        try std.testing.expect(Import(name) == @FieldType(Functions, name));
        _ = &Forwarder(name).call;
    }
}
