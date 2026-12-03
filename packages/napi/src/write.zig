const api = @import("api.zig");
const check = @import("value.zig").check;

pub fn write(comptime shape: anytype, env: api.Env, value: anytype) anyerror!api.Value {
    const T = @TypeOf(value);
    var result: api.Value = null;

    switch (@typeInfo(T)) {
        .void => try check(api.napi_get_undefined(env, &result)),
        .bool => try check(api.napi_get_boolean(env, value, &result)),
        .int => |info| try check(if (info.bits == 64)
            if (info.signedness == .signed) api.napi_create_bigint_int64(env, value, &result) else api.napi_create_bigint_uint64(env, value, &result)
        else if (info.bits <= 32)
            if (info.signedness == .signed) api.napi_create_int32(env, @intCast(value), &result) else api.napi_create_uint32(env, @intCast(value), &result)
        else
            api.napi_create_double(env, @floatFromInt(value), &result)),
        .float => try check(api.napi_create_double(env, value, &result)),
        .@"enum" => {
            const name = @tagName(value);

            try check(api.napi_create_string_utf8(env, name.ptr, name.len, &result));
        },
        .error_set => {
            const name = @errorName(value);

            try check(api.napi_create_string_utf8(env, name.ptr, name.len, &result));
        },
        .optional => if (value) |child| return write(shape.child, env, child) else try check(api.napi_get_null(env, &result)),
        .pointer => |info| switch (info.size) {
            .one => return write(shape, env, value.*),
            .slice => if (shape.kind == .string) {
                try check(api.napi_create_string_utf8(env, value.ptr, value.len, &result));
            } else if (info.child == u8) {
                try check(api.napi_create_buffer_copy(env, value.len, value.ptr, null, &result));
            } else {
                try check(api.napi_create_array_with_length(env, value.len, &result));
                for (value, 0..) |item, index| try check(api.napi_set_element(env, result, @intCast(index), try write(shape.child, env, item)));
            },
            else => @compileError("unsupported Node output pointer"),
        },
        .@"struct" => |info| {
            try check(if (info.is_tuple) api.napi_create_array_with_length(env, info.field_names.len, &result) else api.napi_create_object(env, &result));

            if (info.is_tuple) {
                inline for (info.field_names, 0..) |field_name, index| {
                    try check(api.napi_set_element(env, result, index, try write(@field(shape.fields, field_name), env, @field(value, field_name))));
                }
            } else if (info.field_names.len > 0) {
                var properties: [info.field_names.len]api.Property = undefined;

                inline for (info.field_names, 0..) |field_name, index| {
                    properties[index] = .{ .utf8name = field_name ++ "\x00", .value = try write(@field(shape.fields, field_name), env, @field(value, field_name)) };
                }

                try check(api.napi_define_properties(env, result, properties.len, &properties));
            }
        },
        .@"union" => |info| {
            if (info.tag_type == null) @compileError("unsupported Node output union");
            try check(api.napi_create_object(env, &result));

            switch (value) {
                inline else => |payload, tag| {
                    const tag_name = @tagName(tag);
                    var tag_value: api.Value = null;

                    try check(api.napi_create_string_utf8(env, tag_name.ptr, tag_name.len, &tag_value));

                    if (@TypeOf(payload) == void) {
                        const properties = [_]api.Property{.{ .utf8name = "tag\x00", .value = tag_value }};

                        try check(api.napi_define_properties(env, result, 1, &properties));
                    } else {
                        const item = try write(@field(shape.variants, tag_name), env, payload);

                        const properties = [_]api.Property{
                            .{ .utf8name = "tag\x00", .value = tag_value },
                            .{ .utf8name = "value\x00", .value = item },
                        };

                        try check(api.napi_define_properties(env, result, 2, &properties));
                    }
                },
            }
        },
        else => @compileError("unsupported Node output type"),
    }

    return result;
}
