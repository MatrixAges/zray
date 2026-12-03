pub const allocator = if (@import("builtin").link_libc) @import("std").heap.c_allocator else @import("std").heap.smp_allocator;

pub fn resetSyncArena(arena: *@import("std").heap.ArenaAllocator) void {
    _ = arena.reset(.{ .retain_with_limit = 128 << 10 });
}

pub fn readString(mem: @import("std").mem.Allocator, env: Env, value: Value) ![]const u8 {
    var stack: [256]u8 = undefined;
    var size: usize = 0;
    const first = napi_get_value_string_utf8(env, value, &stack, stack.len, &size);

    if (first == .pending_exception) return error.PendingException;
    if (first != .ok) return error.InvalidNodeValue;
    if (size + 4 < stack.len) return mem.dupe(u8, stack[0..size]);

    const query = napi_get_value_string_utf8(env, value, null, 0, &size);

    if (query == .pending_exception) return error.PendingException;
    if (query != .ok) return error.InvalidNodeValue;

    const bytes = try mem.alloc(u8, try @import("std").math.add(usize, size, 1));

    errdefer mem.free(bytes);

    const second = napi_get_value_string_utf8(env, value, bytes.ptr, bytes.len, &size);

    if (second == .pending_exception) return error.PendingException;
    if (second != .ok) return error.InvalidNodeValue;

    return bytes[0..size];
}

pub const Env = ?*opaque {};
pub const Value = ?*opaque {};
pub const Info = ?*opaque {};
pub const Ref = ?*opaque {};
pub const Work = ?*opaque {};
pub const Deferred = ?*opaque {};
pub const AsyncExecute = *const fn (Env, ?*anyopaque) callconv(.c) void;
pub const AsyncComplete = *const fn (Env, Status, ?*anyopaque) callconv(.c) void;
pub const Cleanup = *const fn (?*anyopaque) callconv(.c) void;
pub const Status = enum(c_int) { ok = 0, pending_exception = 10, _ };
pub const Kind = enum(c_int) { undefined, null, boolean, number, string, symbol, object, function, external, bigint };
pub const Callback = *const fn (Env, Info) callconv(.c) Value;
pub const Finalize = *const fn (Env, ?*anyopaque, ?*anyopaque) callconv(.c) void;

pub const Property = extern struct {
    utf8name: ?[*:0]const u8 = null,
    name: Value = null,
    method: ?Callback = null,
    getter: ?Callback = null,
    setter: ?Callback = null,
    value: Value = null,
    attributes: c_int = 7,
    data: ?*anyopaque = null,
};

pub extern fn napi_typeof(Env, Value, *Kind) Status;
pub extern fn napi_get_undefined(Env, *Value) Status;
pub extern fn napi_get_null(Env, *Value) Status;
pub extern fn napi_get_boolean(Env, bool, *Value) Status;
pub extern fn napi_get_value_bool(Env, Value, *bool) Status;
pub extern fn napi_get_value_double(Env, Value, *f64) Status;
pub extern fn napi_create_double(Env, f64, *Value) Status;
pub extern fn napi_get_value_int32(Env, Value, *i32) Status;
pub extern fn napi_get_value_uint32(Env, Value, *u32) Status;
pub extern fn napi_create_int32(Env, i32, *Value) Status;
pub extern fn napi_create_uint32(Env, u32, *Value) Status;
pub extern fn napi_get_value_bigint_int64(Env, Value, *i64, *bool) Status;
pub extern fn napi_get_value_bigint_uint64(Env, Value, *u64, *bool) Status;
pub extern fn napi_create_bigint_int64(Env, i64, *Value) Status;
pub extern fn napi_create_bigint_uint64(Env, u64, *Value) Status;
pub extern fn napi_get_value_string_utf8(Env, Value, ?[*]u8, usize, *usize) Status;
pub extern fn napi_create_string_utf8(Env, [*]const u8, usize, *Value) Status;
pub extern fn napi_is_array(Env, Value, *bool) Status;
pub extern fn napi_get_array_length(Env, Value, *u32) Status;
pub extern fn napi_get_element(Env, Value, u32, *Value) Status;
pub extern fn napi_set_element(Env, Value, u32, Value) Status;
pub extern fn napi_create_array_with_length(Env, usize, *Value) Status;
pub extern fn napi_create_object(Env, *Value) Status;
pub extern fn napi_get_named_property(Env, Value, [*:0]const u8, *Value) Status;
pub extern fn napi_get_property(Env, Value, Value, *Value) Status;
pub extern fn napi_set_property(Env, Value, Value, Value) Status;
pub extern fn napi_define_properties(Env, Value, usize, [*]const Property) Status;
pub extern fn napi_is_typedarray(Env, Value, *bool) Status;
pub extern fn napi_get_typedarray_info(Env, Value, *c_int, *usize, *?[*]u8, *Value, *usize) Status;
pub extern fn napi_create_buffer_copy(Env, usize, [*]const u8, ?*?*anyopaque, *Value) Status;
pub extern fn napi_create_function(Env, [*]const u8, usize, Callback, ?*anyopaque, *Value) Status;
pub extern fn napi_get_cb_info(Env, Info, *usize, ?[*]Value, ?*Value, *?*anyopaque) Status;
pub extern fn napi_add_finalizer(Env, Value, ?*anyopaque, Finalize, ?*anyopaque, ?*?*anyopaque) Status;
pub extern fn napi_is_exception_pending(Env, *bool) Status;
pub extern fn napi_throw_error(Env, ?[*:0]const u8, [*:0]const u8) Status;
pub extern fn napi_create_async_work(Env, Value, Value, AsyncExecute, AsyncComplete, ?*anyopaque, *Work) Status;
pub extern fn napi_queue_async_work(Env, Work) Status;
pub extern fn napi_delete_async_work(Env, Work) Status;
pub extern fn napi_create_reference(Env, Value, u32, *Ref) Status;
pub extern fn napi_delete_reference(Env, Ref) Status;
pub extern fn napi_get_reference_value(Env, Ref, *Value) Status;
pub extern fn napi_call_function(Env, Value, Value, usize, ?[*]const Value, *Value) Status;
pub extern fn napi_create_error(Env, Value, Value, *Value) Status;
pub extern fn napi_get_and_clear_last_exception(Env, *Value) Status;
pub extern fn napi_add_env_cleanup_hook(Env, Cleanup, ?*anyopaque) Status;
pub extern fn napi_remove_env_cleanup_hook(Env, Cleanup, ?*anyopaque) Status;
pub extern fn napi_set_instance_data(Env, ?*anyopaque, Finalize, ?*anyopaque) Status;
pub extern fn napi_get_instance_data(Env, *?*anyopaque) Status;
pub extern fn napi_create_promise(Env, *Deferred, *Value) Status;
pub extern fn napi_resolve_deferred(Env, Deferred, Value) Status;
pub extern fn napi_reject_deferred(Env, Deferred, Value) Status;
