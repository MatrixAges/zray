const std = @import("std");
const api = @import("api.zig");
const value_api = @import("value.zig");
const check = value_api.check;

pub fn read(comptime T: type, comptime shape: anytype, allocator: std.mem.Allocator, env: api.Env, value: api.Value) anyerror!T {
    return readWith(T, shape, false, allocator, env, value);
}

pub fn readBorrowed(comptime T: type, comptime shape: anytype, allocator: std.mem.Allocator, env: api.Env, value: api.Value) anyerror!T {
    return readWith(T, shape, true, allocator, env, value);
}

fn readWith(comptime T: type, comptime shape: anytype, comptime borrow_bytes: bool, allocator: std.mem.Allocator, env: api.Env, value: api.Value) anyerror!T {
    return switch (@typeInfo(T)) {
        .void => {},
        .bool => result: {
            var result: bool = false;

            try check(api.napi_get_value_bool(env, value, &result));

            break :result result;
        },
        .int, .float => value_api.number(T, env, value),
        .@"enum" => {
            var stack: [256]u8 = undefined;
            const short = try value_api.shortString(env, value, &stack);
            const owned: ?[:0]const u8 = if (short != null) null else try value_api.string(allocator, env, value);

            defer if (owned) |slice| allocator.free(slice);

            const name = short orelse owned.?;

            return std.meta.stringToEnum(T, name) orelse error.InvalidEnumMember;
        },
        .error_set => |info| result: {
            var stack: [256]u8 = undefined;
            const short = try value_api.shortString(env, value, &stack);
            const owned: ?[:0]const u8 = if (short != null) null else try value_api.string(allocator, env, value);

            defer if (owned) |slice| allocator.free(slice);

            const name = short orelse owned.?;

            inline for (info.error_names orelse @compileError("Node input requires a finite error set")) |member| {
                if (std.mem.eql(u8, name, member)) break :result @field(T, member);
            }

            return error.InvalidErrorMember;
        },
        .optional => |info| if (switch (try value_api.kind(env, value)) {
            .null, .undefined => true,
            else => false,
        }) null else try readWith(info.child, shape.child, borrow_bytes, allocator, env, value),
        .pointer => |info| switch (info.size) {
            .one => result: {
                const result = try allocator.create(info.child);
                result.* = try readWith(info.child, shape, borrow_bytes, allocator, env, value);

                break :result result;
            },
            .slice => if (shape.kind == .string) value_api.string(allocator, env, value) else list(T, shape.child, borrow_bytes, allocator, env, value),
            else => @compileError("unsupported Node input pointer"),
        },
        .@"struct" => |info| result: {
            if (info.is_tuple) {
                if (try value_api.length(env, value) != info.field_names.len) return error.InvalidTupleLength;
            } else if (try value_api.kind(env, value) != .object) return error.ExpectedObject;

            var result: T = undefined;

            inline for (info.field_names, 0..) |field_name, index| {
                var item: api.Value = null;

                try check(if (info.is_tuple) api.napi_get_element(env, value, index, &item) else api.napi_get_named_property(env, value, field_name ++ "\x00", &item));

                @field(result, field_name) = try readWith(info.field_types[index], @field(shape.fields, field_name), borrow_bytes, allocator, env, item);
            }

            break :result result;
        },
        .@"union" => |info| result: {
            if (info.tag_type == null) @compileError("unsupported Node input union");
            if (try value_api.kind(env, value) != .object) return error.ExpectedObject;

            var tag_value: api.Value = null;

            try check(api.napi_get_named_property(env, value, "tag\x00", &tag_value));

            var stack: [256]u8 = undefined;
            const short = try value_api.shortString(env, tag_value, &stack);
            const owned: ?[:0]const u8 = if (short != null) null else try value_api.string(allocator, env, tag_value);

            defer if (owned) |slice| allocator.free(slice);

            const tag_name = short orelse owned.?;

            inline for (info.fields) |field| {
                if (std.mem.eql(u8, tag_name, field.name)) {
                    if (field.type == void) break :result @unionInit(T, field.name, {});

                    var payload: api.Value = null;

                    try check(api.napi_get_named_property(env, value, "value\x00", &payload));

                    break :result @unionInit(T, field.name, try readWith(field.type, @field(shape.variants, field.name), borrow_bytes, allocator, env, payload));
                }
            }

            return error.InvalidUnionTag;
        },
        else => @compileError("unsupported Node input type"),
    };
}

fn list(comptime T: type, comptime child_shape: anytype, comptime borrow_bytes: bool, allocator: std.mem.Allocator, env: api.Env, value: api.Value) !T {
    const Child = @typeInfo(T).pointer.child;

    if (Child == u8) {
        var is_typed = false;

        try check(api.napi_is_typedarray(env, value, &is_typed));

        if (is_typed) {
            var kind: c_int = 0;
            var count: usize = 0;
            var bytes: ?[*]u8 = null;
            var buffer: api.Value = null;
            var offset: usize = 0;

            try check(api.napi_get_typedarray_info(env, value, &kind, &count, &bytes, &buffer, &offset));

            if (kind != 1 and kind != 2) return error.ExpectedByteArray;
            if (count == 0) return &.{};

            return if (borrow_bytes) bytes.?[0..count] else allocator.dupe(u8, bytes.?[0..count]);
        }
    }

    const count = try value_api.length(env, value);
    const result = try allocator.alloc(Child, count);

    for (result, 0..) |*item, index| {
        var input: api.Value = null;

        try check(api.napi_get_element(env, value, @intCast(index), &input));

        item.* = try readWith(Child, child_shape, borrow_bytes, allocator, env, input);
    }

    return result;
}
