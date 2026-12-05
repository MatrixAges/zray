const std = @import("std");
const IndexError = error{IndexOutOfBounds};

pub fn borrowRows(items: anytype) Column {
    const Pointer = @typeInfo(std.meta.Elem(@TypeOf(items))).pointer;

    comptime if (Pointer.size != .one or Pointer.attrs.@"allowzero") @compileError("Expected non-null row pointers");

    return .{
        .items = std.mem.sliceAsBytes(items),
        .count = items.len,
        .offset = 0,
        .pointer_offset = 0,
        .size = @sizeOf(Pointer.child),
        .stride = @sizeOf([*]const u8),
    };
}

pub inline fn borrowedText(row: []const u8, offset: u64, nullable: bool) IndexError!?[]const u8 {
    return if (nullable) try borrowedField(?[]const u8, row, offset) else try borrowedField([]const u8, row, offset);
}

pub inline fn sameBorrowedBytes(left: []const u8, right: []const u8) bool {
    return left.ptr == right.ptr and left.len == right.len;
}

inline fn borrowedField(comptime T: type, row: []const u8, offset: u64) IndexError!T {
    if (offset > row.len or row.len - offset < @sizeOf(T)) return error.IndexOutOfBounds;

    return std.mem.bytesToValue(T, row[@intCast(offset)..][0..@sizeOf(T)]);
}

pub const Column = struct {
    count: u64,
    items: []const u8,
    offset: u64,
    pointer_offset: u64,
    size: u64,
    stride: u64,
    pub inline fn borrow(comptime name: []const u8, items: anytype) Column {
        return borrowAs(Column, name, items);
    }
    pub inline fn borrowAs(comptime View: type, comptime name: []const u8, items: anytype) View {
        const Pointer = @typeInfo(std.meta.Child(@TypeOf(items))).pointer;
        const Field = @FieldType(Pointer.child, name);

        comptime {
            if (Pointer.size != .one or Pointer.attrs.@"allowzero") @compileError("Expected non-null row pointers");

            if (Field != ?[]const u8 and (@typeInfo(Field) != .array or @typeInfo(Field).array.child != u8)) {
                @compileError("Expected optional text or an inline byte array");
            }
            if (@sizeOf(View) != @sizeOf(Column) or @alignOf(View) != @alignOf(Column) or
                @offsetOf(View, "items") != @offsetOf(Column, "items") or
                @offsetOf(View, "count") != @offsetOf(Column, "count") or
                @offsetOf(View, "offset") != @offsetOf(Column, "offset") or
                @offsetOf(View, "pointer_offset") != @offsetOf(Column, "pointer_offset") or
                @offsetOf(View, "size") != @offsetOf(Column, "size") or
                @offsetOf(View, "stride") != @offsetOf(Column, "stride"))
            {
                @compileError("Incompatible referenced column descriptor");
            }
        }

        return .{
            .items = std.mem.sliceAsBytes(items),
            .count = items.len,
            .offset = @offsetOf(Pointer.child, name),
            .pointer_offset = 0,
            .size = @sizeOf(Field),
            .stride = @sizeOf([*]const u8),
        };
    }

    inline fn readDescriptor(source: anytype) Column {
        const Source = @TypeOf(source);

        if (@typeInfo(Source) == .pointer) return @as(*const Column, @ptrCast(@alignCast(source))).*;
        if (Source == Column) return source;

        var result: Column = undefined;

        inline for (@typeInfo(Column).@"struct".field_names) |name| @field(result, name) = @field(source, name);

        return result;
    }

    pub inline fn readBytes(source: anytype, index: u64) (IndexError || error{MissingField})![]const u8 {
        const descriptor = readDescriptor(source);
        const Pointer = ?[*]const u8;
        const width = @sizeOf(Pointer);

        if (index >= descriptor.count) return error.IndexOutOfBounds;

        const step = std.math.mul(u64, index, descriptor.stride) catch return error.IndexOutOfBounds;
        const position = std.math.add(u64, step, descriptor.pointer_offset) catch return error.IndexOutOfBounds;

        if (position > descriptor.items.len or width > descriptor.items.len - position) return error.IndexOutOfBounds;

        const row = std.mem.bytesToValue(Pointer, descriptor.items[@intCast(position)..][0..width]) orelse return error.MissingField;
        const item = row + @as(usize, @intCast(descriptor.offset));

        return item[0..@intCast(descriptor.size)];
    }
};
