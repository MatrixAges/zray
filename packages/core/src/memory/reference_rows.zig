const std = @import("std");
const IndexError = error{IndexOutOfBounds};
const Pointers = []const [*]const u8;

pub const Rows = struct {
    bytes: []const u8,
    count: u64,
    row_size: u64,
};

pub fn borrow(items: anytype) Rows {
    const Pointer = @typeInfo(std.meta.Elem(@TypeOf(items))).pointer;

    comptime if (Pointer.size != .one or Pointer.attrs.@"allowzero") @compileError("Expected non-null row pointers");

    return .{
        .bytes = pointerBytes(items),
        .count = items.len,
        .row_size = @sizeOf(Pointer.child),
    };
}

pub inline fn select(source: *const anyopaque, row: u64) IndexError![]const u8 {
    const view: *const Rows = @ptrCast(@alignCast(source));
    const item = try rowPointer(view.bytes, row);

    return item[0 .. std.math.cast(usize, view.row_size) orelse return error.IndexOutOfBounds];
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

fn pointerBytes(items: anytype) []const u8 {
    return std.mem.sliceAsBytes(@as(Pointers, @ptrCast(items)));
}

inline fn rowPointer(storage: []const u8, row: u64) IndexError![*]const u8 {
    const width = @sizeOf([*]const u8);

    if (row >= storage.len / width) return error.IndexOutOfBounds;

    const offset: usize = @intCast(row * width);

    return std.mem.bytesToValue([*]const u8, storage[offset..][0..width]);
}

inline fn field(comptime T: type, item: [*]const u8, offset: u64) IndexError!*const T {
    const position = std.math.cast(usize, offset) orelse return error.IndexOutOfBounds;

    return @ptrCast(@alignCast(item + position));
}

pub const Column = struct {
    items: []const u8,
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
            .items = pointerBytes(items),
            .offset = @offsetOf(Pointer.child, name),
            .size = @sizeOf(Field),
        };
    }

    pub inline fn readBytes(source: *const anyopaque, index: u64) IndexError![]const u8 {
        const descriptor: *const Column = @ptrCast(@alignCast(source));
        const row = try rowPointer(descriptor.items, index);
        const item = row + @as(usize, @intCast(descriptor.offset));

        return item[0..@intCast(descriptor.size)];
    }
};
