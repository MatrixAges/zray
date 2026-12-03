const std = @import("std");
const format = @import("format.zig");
const Reader = @import("reader.zig");

pub fn read(comptime T: type, reader: *Reader, allocator: std.mem.Allocator) format.Error!T {
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var value: T = undefined;

            inline for (info.field_names) |name| {
                @field(value, name) = if (comptime format.byteColumn(T, name))
                    try reader.sections.column(u8)
                else
                    try read(@FieldType(T, name), reader, allocator);
            }

            return value;
        },
        .pointer => |info| switch (info.size) {
            .one => {
                const value = try allocator.create(info.child);

                value.* = try read(info.child, reader, allocator);

                return value;
            },
            .slice => {
                if (info.child == u8) return reader.text();
                if (comptime format.column(info.child)) return reader.sections.column(info.child);

                const len = try reader.read(u32);

                if (len > reader.remaining()) return error.InvalidCache;

                const items = try allocator.alloc(info.child, len);

                for (items) |*item| item.* = try read(info.child, reader, allocator);

                return items;
            },
            else => @compileError("Unsupported cache pointer"),
        },
        .optional => |info| return if (try read(bool, reader, allocator)) try read(info.child, reader, allocator) else null,
        .@"union" => |info| switch (try read(info.tag_type.?, reader, allocator)) {
            inline else => |tag| return @unionInit(T, @tagName(tag), try read(@FieldType(T, @tagName(tag)), reader, allocator)),
        },
        .@"enum" => return std.enums.fromInt(T, try reader.read(format.enumStorage(T))) orelse error.InvalidCache,
        .bool => return switch (try reader.read(u8)) {
            0 => false,
            1 => true,
            else => error.InvalidCache,
        },
        .int, .float, .array => return reader.read(T),
        .void => return {},
        else => @compileError("Unsupported cache field: " ++ @typeName(T)),
    }
}
