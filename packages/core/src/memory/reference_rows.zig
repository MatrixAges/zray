const std = @import("std");
pub const Rows = []const [*]const u8;
const IndexError = error{IndexOutOfBounds};

pub fn borrow(items: anytype) Rows {
    const pointer = @typeInfo(std.meta.Elem(@TypeOf(items))).pointer;

    comptime if (pointer.size != .one or pointer.attrs.@"allowzero") @compileError("Expected non-null row pointers");

    return @ptrCast(items);
}

pub inline fn count(source: *const anyopaque) u64 {
    return rows(source).len;
}

pub inline fn same(left: *const anyopaque, right: *const anyopaque, left_row: u64, right_row: u64) IndexError!bool {
    return try at(left, left_row) == try at(right, right_row);
}

pub inline fn range(source: *const anyopaque, first: u64, end: u64) IndexError![]const u8 {
    return byteRange(source, first, end, @sizeOf([*]const u8));
}

pub inline fn column(source: *const anyopaque, offset: u64, shape: anytype) IndexError!std.meta.Child(@TypeOf(shape)) {
    const Pointer = std.meta.Child(@TypeOf(shape));

    return field(std.meta.Child(Pointer), @ptrCast(source), offset);
}

pub inline fn byteRange(source: *const anyopaque, first: u64, end: u64, width: u64) IndexError![]const u8 {
    const list: *const []const u8 = @ptrCast(@alignCast(source));

    if (first > end or end > list.len) return error.IndexOutOfBounds;

    const size = std.math.cast(usize, width) orelse return error.IndexOutOfBounds;
    const start = std.math.mul(usize, @intCast(first), size) catch return error.IndexOutOfBounds;
    const length = std.math.mul(usize, @intCast(end - first), size) catch return error.IndexOutOfBounds;

    return list.ptr[start..][0..length];
}

pub inline fn nested(source: anytype, row: u64, offset: u64) IndexError!@TypeOf(source) {
    return @ptrCast(try field(Rows, try at(source, row), offset));
}

pub inline fn select(source: *const anyopaque, row: u64, shape: anytype) IndexError!std.meta.Child(@TypeOf(shape)) {
    return @ptrCast(try at(source, row));
}

pub inline fn bytes(source: *const anyopaque, offset: u64, width: u64) IndexError![]const u8 {
    const slice = (try field([]const u8, @ptrCast(source), offset)).*;
    const length = std.math.mul(usize, slice.len, std.math.cast(usize, width) orelse return error.IndexOutOfBounds) catch return error.IndexOutOfBounds;

    return slice.ptr[0..length];
}

pub inline fn optionalU32(source: *const anyopaque, offset: u64) IndexError![]const ?u32 {
    return (try field([]const ?u32, @ptrCast(source), offset)).*;
}

pub inline fn text(source: *const anyopaque, offset: u64) IndexError![]const []const u8 {
    return (try field([]const []const u8, @ptrCast(source), offset)).*;
}

pub inline fn borrowedText(row: []const u8, offset: u64) IndexError![]const u8 {
    return borrowedField([]const u8, row, offset);
}

pub inline fn borrowedOptionalText(row: []const u8, offset: u64) IndexError!?[]const u8 {
    return borrowedField(?[]const u8, row, offset);
}

pub inline fn sameBorrowedBytes(left: []const u8, right: []const u8) bool {
    return left.ptr == right.ptr and left.len == right.len;
}

pub inline fn borrowedReference(row: []const u8, offset: u64, width: u64) IndexError!?[]const u8 {
    const pointer = (try borrowedField(?[*]const u8, row, offset)) orelse return null;

    return pointer[0 .. std.math.cast(usize, width) orelse return error.IndexOutOfBounds];
}

pub inline fn borrowedOffset(storage: []const u8, view: []const u8) IndexError!u64 {
    const offset = std.math.sub(usize, @intFromPtr(view.ptr), @intFromPtr(storage.ptr)) catch return error.IndexOutOfBounds;

    if (offset > storage.len or view.len > storage.len - offset) return error.IndexOutOfBounds;

    return offset;
}

inline fn borrowedField(comptime T: type, row: []const u8, offset: u64) IndexError!T {
    if (offset > row.len or row.len - offset < @sizeOf(T)) return error.IndexOutOfBounds;

    return (try field(T, row.ptr, offset)).*;
}

pub inline fn borrowedList(row: []const u8, offset: u64, width: u64) IndexError![]const u8 {
    const slice = try borrowedText(row, offset);
    const length = std.math.mul(usize, slice.len, std.math.cast(usize, width) orelse return error.IndexOutOfBounds) catch return error.IndexOutOfBounds;

    return slice.ptr[0..length];
}

inline fn rows(source: *const anyopaque) Rows {
    return @as(*const Rows, @ptrCast(@alignCast(source))).*;
}

inline fn at(source: *const anyopaque, row: u64) IndexError![*]const u8 {
    const references = rows(source);

    if (row >= references.len) return error.IndexOutOfBounds;

    return references[@intCast(row)];
}

inline fn field(comptime T: type, item: [*]const u8, offset: u64) IndexError!*const T {
    const position = std.math.cast(usize, offset) orelse return error.IndexOutOfBounds;

    return @ptrCast(@alignCast(item + position));
}

pub const Column = struct {
    items: []const [*]const u8,
    offset: u64,
    size: u64,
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
                @offsetOf(View, "offset") != @offsetOf(Column, "offset") or
                @offsetOf(View, "size") != @offsetOf(Column, "size"))
            {
                @compileError("Incompatible referenced column descriptor");
            }
        }

        return .{
            .items = @ptrCast(items),
            .offset = @offsetOf(Pointer.child, name),
            .size = @sizeOf(Field),
        };
    }

    pub inline fn readBytes(source: *const anyopaque, index: u64) IndexError![]const u8 {
        const descriptor: *const Column = @ptrCast(@alignCast(source));
        const item = try descriptor.at(index);

        return item[0..@intCast(descriptor.size)];
    }

    inline fn at(self: *const Column, index: u64) IndexError![*]const u8 {
        if (index >= self.items.len) return error.IndexOutOfBounds;

        return self.items[@intCast(index)] + @as(usize, @intCast(self.offset));
    }
};
