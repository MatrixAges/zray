const std = @import("std");
const format = @import("format.zig");

pub fn write(sink: anytype, value: anytype) format.EncodeError!void {
    const T = @TypeOf(value);

    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            inline for (info.field_names) |name| {
                if (comptime format.byteColumn(T, name)) {
                    try sink.column(@field(value, name));
                } else {
                    try write(sink, @field(value, name));
                }
            }
        },
        .pointer => |info| switch (info.size) {
            .one => try write(sink, value.*),
            .slice => {
                if (info.child == u8) {
                    try sink.text(value);
                } else if (comptime format.column(info.child)) {
                    try sink.column(std.mem.sliceAsBytes(value));
                } else {
                    try write(sink, std.math.cast(u32, value.len) orelse return error.OutOfMemory);
                    for (value) |item| try write(sink, item);
                }
            },
            else => @compileError("Unsupported cache pointer"),
        },
        .optional => {
            try write(sink, value != null);
            if (value) |item| try write(sink, item);
        },
        .@"union" => {
            try write(sink, std.meta.activeTag(value));

            switch (value) {
                inline else => |item| try write(sink, item),
            }
        },
        .@"enum" => try write(sink, @as(format.enumStorage(T), @backingInt(value))),
        .bool => try write(sink, @as(u8, @intFromBool(value))),
        .array, .int, .float => try sink.bytes(std.mem.asBytes(&value)),
        .void => {},
        else => @compileError("Unsupported cache field: " ++ @typeName(T)),
    }
}
