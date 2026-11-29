const std = @import("std");
pub const NamedId = struct { name: []const u8, id: u32 };

pub const ReadColumn = struct {
    bytes: []const u8,
    count: u64,
    offset: u64,
    stride: u64,
};

pub const TextColumn = ReadColumn;

pub const Scalar = union(enum) {
    integer: u64,
    negative_integer: u64,
    float: f64,
    string: []const u8,
    boolean: bool,
    enumeration: u32,
};

pub const IndirectTextColumn = struct {
    bytes: []const u8,
    count: u64,
    offset: u64,
    stride: u64,
    text_offset: u64,
    fn init(pointers: ReadColumn, text_offset: u64) IndirectTextColumn {
        return .{
            .bytes = pointers.bytes,
            .count = pointers.count,
            .offset = pointers.offset,
            .stride = pointers.stride,
            .text_offset = text_offset,
        };
    }
};

pub const ListColumn = struct {
    bytes: []const u8,
    count: u64,
    list_offset: u64,
    list_stride: u64,
    offset: u64,
    stride: u64,
    fn init(lists: ReadColumn, offset: u64, stride: u64) ListColumn {
        return .{
            .bytes = lists.bytes,
            .count = lists.count,
            .list_offset = lists.offset,
            .list_stride = lists.stride,
            .offset = offset,
            .stride = stride,
        };
    }
    fn list(self: *const ListColumn, comptime T: type, index: u64) error{IndexOutOfBounds}!T {
        if (index >= self.count) return error.IndexOutOfBounds;

        const offset: usize = @intCast(index * self.list_stride + self.list_offset);

        return @as(*align(1) const T, @ptrCast(self.bytes.ptr + offset)).*;
    }
};

pub inline fn borrow(comptime id: []const u8, items: anytype) if (@typeInfo(@TypeOf(items)).pointer.attrs.@"const") []const NamedId else []NamedId {
    const Item = std.meta.Child(@TypeOf(items));
    const Field = @FieldType(Item, id);
    const Raw = if (@typeInfo(Field) == .@"enum") @typeInfo(Field).@"enum".tag_type else Field;

    comptime {
        if (@sizeOf(Item) != @sizeOf(NamedId) or @alignOf(Item) != @alignOf(NamedId) or
            @FieldType(Item, "name") != []const u8 or Raw != u32 or
            @offsetOf(Item, "name") != @offsetOf(NamedId, "name") or
            @offsetOf(Item, id) != @offsetOf(NamedId, "id"))
        {
            @compileError("Incompatible layout for borrowing name and ID rows");
        }
    }

    return @ptrCast(items);
}

pub inline fn readName(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u8 {
    return (try read(source, index)).name;
}

pub inline fn readId(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u32 {
    return (try read(source, index)).id;
}

pub inline fn borrowText(comptime field: []const u8, items: anytype) TextColumn {
    return borrowColumn([]const u8, field, items);
}

// The selected field may be inside a tagged union. Read it only on rows with the same active tag.
pub inline fn borrowProjectedText(items: anytype, sample: *const std.meta.Child(@TypeOf(items)), field: *const []const u8) TextColumn {
    const offset = @intFromPtr(field) - @intFromPtr(sample);
    const stride = @sizeOf(std.meta.Child(@TypeOf(items)));

    std.debug.assert(offset + @sizeOf([]const u8) <= stride);

    return .{ .bytes = std.mem.sliceAsBytes(items), .count = items.len, .stride = stride, .offset = offset };
}

pub inline fn borrowTextSlice(items: []const []const u8) TextColumn {
    return .{ .bytes = std.mem.sliceAsBytes(items), .count = items.len, .stride = @sizeOf([]const u8), .offset = 0 };
}

/// Non-null pointers must keep their text fields alive for the life of this view.
pub inline fn borrowIndirectText(comptime field: []const u8, comptime text: []const u8, items: anytype) IndirectTextColumn {
    const Item = std.meta.Child(@TypeOf(items));
    const Optional = @FieldType(Item, field);
    const Pointer = @typeInfo(Optional).optional.child;
    const target = @typeInfo(Pointer).pointer;

    comptime {
        if (target.size != .one or target.attrs.@"allowzero" or @FieldType(target.child, text) != []const u8) {
            @compileError("Incompatible indirect text field");
        }
    }

    return .init(borrowColumn(Optional, field, items), @offsetOf(target.child, text));
}

pub inline fn borrowReferencedText(comptime field: []const u8, items: anytype) IndirectTextColumn {
    return borrowReferencedTextPath(&.{field}, items);
}

pub inline fn borrowReferencedTextPath(comptime fields: []const []const u8, items: anytype) IndirectTextColumn {
    const Pointer = std.meta.Child(@TypeOf(items));
    const info = @typeInfo(Pointer).pointer;
    const layout = comptime fieldLayout(info.child, fields);

    comptime {
        if (info.size != .one or info.attrs.@"allowzero" or layout.type != []const u8) @compileError("Expected references to rows with a text field");
    }

    return .init(.{ .bytes = std.mem.sliceAsBytes(items), .count = items.len, .offset = 0, .stride = @sizeOf(Pointer) }, layout.offset);
}

pub inline fn borrowColumn(comptime T: type, comptime field: []const u8, items: anytype) ReadColumn {
    return borrowNested(T, &.{field}, items);
}

pub inline fn borrowNested(comptime T: type, comptime fields: []const []const u8, items: anytype) ReadColumn {
    const Item = std.meta.Child(@TypeOf(items));
    const layout = comptime fieldLayout(Item, fields);

    comptime if (layout.type != T) @compileError("Incompatible borrowed column field");

    return .{ .bytes = std.mem.sliceAsBytes(items), .count = items.len, .stride = @sizeOf(Item), .offset = layout.offset };
}

pub inline fn borrowOptionalU32(comptime field: []const u8, items: anytype) ReadColumn {
    return borrowOptional(u32, field, items);
}

pub inline fn borrowOptionalU8(comptime field: []const u8, items: anytype) ReadColumn {
    return borrowOptional(u8, field, items);
}

inline fn borrowOptional(comptime T: type, comptime field: []const u8, items: anytype) ReadColumn {
    const Field = @FieldType(std.meta.Child(@TypeOf(items)), field);

    comptime requireOptional(T, Field);

    return borrowColumn(Field, field, items);
}

pub inline fn borrowList(comptime T: type, comptime field: []const u8, comptime member: []const u8, items: anytype) ListColumn {
    return borrowNestedList(T, field, &.{member}, items);
}

pub inline fn borrowNestedList(comptime T: type, comptime field: []const u8, comptime members: []const []const u8, items: anytype) ListColumn {
    return borrowListPath(T, &.{field}, members, items);
}

pub inline fn borrowListPath(comptime T: type, comptime fields: []const []const u8, comptime members: []const []const u8, items: anytype) ListColumn {
    const List = comptime fieldLayout(std.meta.Child(@TypeOf(items)), fields).type;
    const Row = std.meta.Child(List);
    const layout = comptime fieldLayout(Row, members);

    comptime {
        if (@typeInfo(List).pointer.size != .slice) @compileError("Expected a slice field");

        if (T == ?u32 or T == ?u8) {
            requireOptional(@typeInfo(T).optional.child, layout.type);
        } else if (layout.type != T) {
            @compileError("Incompatible borrowed list column field");
        }
    }

    return .init(borrowNested(List, fields, items), layout.offset, @sizeOf(Row));
}

pub inline fn borrowOptionalList(comptime field: []const u8, comptime member: ?[]const u8, items: anytype) ListColumn {
    const Optional = @FieldType(std.meta.Child(@TypeOf(items)), field);
    const Slice = @typeInfo(Optional).optional.child;
    const Row = std.meta.Child(Slice);

    comptime {
        if (@typeInfo(Slice).pointer.size != .slice) @compileError("Expected an optional slice field");

        if (member) |name| {
            if (@FieldType(Row, name) != []const u8) @compileError("Expected a text member");
        }
    }

    const offset = if (member) |name| @offsetOf(Row, name) else 0;

    return .init(borrowColumn(Optional, field, items), offset, @sizeOf(Row));
}

pub inline fn borrowSliceColumn(comptime fields: []const []const u8, items: anytype) ListColumn {
    const layout = comptime fieldLayout(std.meta.Child(@TypeOf(items)), fields);
    const List = layout.type;

    comptime if (@typeInfo(List).pointer.size != .slice) @compileError("Expected a slice field");

    return .init(borrowNested(List, fields, items), 0, @sizeOf(std.meta.Child(List)));
}

pub fn fieldLayout(comptime Item: type, comptime fields: []const []const u8) struct { type: type, offset: usize } {
    var current = Item;
    var offset: usize = 0;

    for (fields) |field| {
        offset += @offsetOf(current, field);
        current = @FieldType(current, field);
    }

    return .{ .type = current, .offset = offset };
}

fn requireOptional(comptime T: type, comptime Field: type) void {
    const Value = @typeInfo(Field).optional.child;
    const Raw = if (@typeInfo(Value) == .@"enum") @typeInfo(Value).@"enum".tag_type else Value;

    if (Raw != T or @sizeOf(Field) != @sizeOf(?T) or @alignOf(Field) != @alignOf(?T)) {
        @compileError("Incompatible optional integer column");
    }
}

pub inline fn readText(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u8 {
    return readColumn([]const u8, source, index);
}

pub inline fn readOptionalText(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!?[]const u8 {
    return readColumn(?[]const u8, source, index);
}

pub inline fn readTextList(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const []const u8 {
    return readColumn([]const []const u8, source, index);
}

pub inline fn readOptionalTextList(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!?[]const []const u8 {
    return readColumn(?[]const []const u8, source, index);
}

pub inline fn readIndirectText(source: *const anyopaque, index: u64) error{ IndexOutOfBounds, MissingField }![]const u8 {
    const column: *const IndirectTextColumn = @ptrCast(@alignCast(source));
    const item = try columnValue(?[*]const u8, column, index) orelse return error.MissingField;

    return @as(*align(1) const []const u8, @ptrCast(item + @as(usize, @intCast(column.text_offset)))).*;
}

pub inline fn readColumnU8(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u8 {
    return readColumn(u8, source, index);
}

pub inline fn readColumnBool(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!bool {
    return readColumn(bool, source, index);
}

pub inline fn readColumnU32(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u32 {
    return readColumn(u32, source, index);
}

pub inline fn readColumnU64(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u64 {
    return readColumn(u64, source, index);
}

pub inline fn readColumnIndex(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u64 {
    return try readColumn(usize, source, index);
}

pub inline fn readColumnU32List(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u32 {
    return readColumn([]const u32, source, index);
}

pub inline fn readColumnU64List(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u64 {
    return readColumn([]const u64, source, index);
}

pub inline fn readColumnU32Lists(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const []const u32 {
    return readColumn([]const []const u32, source, index);
}

pub inline fn readFixedBytes(source: *const anyopaque, index: u64, width: u64) error{IndexOutOfBounds}![]const u8 {
    const column: *const ReadColumn = @ptrCast(@alignCast(source));

    if (index >= column.count or width > column.stride - column.offset) return error.IndexOutOfBounds;

    const first: usize = @intCast(index * column.stride + column.offset);

    return column.bytes[first..][0..@intCast(width)];
}

pub inline fn readColumnOptionalU32(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!?u32 {
    return readColumn(?u32, source, index);
}

pub inline fn readColumnOptionalU8(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!?u8 {
    return readColumn(?u8, source, index);
}

pub inline fn requireColumnBounds(valid: bool) error{IndexOutOfBounds}!void {
    if (!valid) return error.IndexOutOfBounds;
}

pub inline fn columnLength(source: *const anyopaque) u64 {
    const column: *const ReadColumn = @ptrCast(@alignCast(source));

    return column.count;
}

pub inline fn listLength(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u64 {
    const column: *const ListColumn = @ptrCast(@alignCast(source));

    return (try column.list([]const u8, index)).len;
}

pub inline fn optionalListLength(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!?u64 {
    const column: *const ListColumn = @ptrCast(@alignCast(source));
    const list = try column.list(?[]const u8, index) orelse return null;

    return list.len;
}

pub inline fn readOptionalTextListItem(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}![]const u8 {
    return readPresentListMember([]const u8, source, index, member);
}

inline fn readPresentListMember(comptime T: type, source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!T {
    const column: *const ListColumn = @ptrCast(@alignCast(source));
    const list = try column.list(?[]const u8, index) orelse return error.IndexOutOfBounds;

    return readColumn(T, &listItems(column, list), member);
}

pub inline fn readListText(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}![]const u8 {
    const column = try listColumn(source, index);

    return readColumn([]const u8, &column, member);
}

pub inline fn readListOptionalText(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!?[]const u8 {
    const column = try listColumn(source, index);

    return readColumn(?[]const u8, &column, member);
}

pub inline fn borrowListBytes(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u8 {
    const column = try listColumn(source, index);

    return if (column.count == 0) &.{} else column.bytes[@intCast(column.offset)..];
}

pub inline fn readListBool(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!bool {
    const column = try listColumn(source, index);

    return readColumn(bool, &column, member);
}

pub inline fn readListIndex(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!u64 {
    const column = try listColumn(source, index);

    return try readColumn(usize, &column, member);
}

pub inline fn readListU32(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!u32 {
    const column = try listColumn(source, index);

    return readColumn(u32, &column, member);
}

pub inline fn readListU8(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!u8 {
    const column = try listColumn(source, index);

    return readColumn(u8, &column, member);
}

pub inline fn readListU64(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!u64 {
    return readPresentListMember(u64, source, index, member);
}

pub inline fn readListOptionalU32(source: *const anyopaque, index: u64, member: u64) error{IndexOutOfBounds}!?u32 {
    const column = try listColumn(source, index);

    return readColumn(?u32, &column, member);
}

pub inline fn listColumn(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!ReadColumn {
    const column: *const ListColumn = @ptrCast(@alignCast(source));
    const list = try column.list([]const u8, index);

    return listItems(column, list);
}

inline fn listItems(column: *const ListColumn, list: []const u8) ReadColumn {
    return .{
        .bytes = list.ptr[0..@intCast(list.len * column.stride)],
        .count = list.len,
        .stride = column.stride,
        .offset = column.offset,
    };
}

pub inline fn readColumn(comptime T: type, source: *const anyopaque, index: u64) error{IndexOutOfBounds}!T {
    const column: *const ReadColumn = @ptrCast(@alignCast(source));

    return columnValue(T, column, index);
}

inline fn columnValue(comptime T: type, column: anytype, index: u64) error{IndexOutOfBounds}!T {
    return (try columnItem(T, column, index)).*;
}

pub inline fn readScalarKind(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!u8 {
    const Tag = @typeInfo(Scalar).@"union".tag_type.?;

    return @intCast(@backingInt(@as(Tag, try readColumn(Scalar, source, index))));
}

pub inline fn readScalarFloat(source: *const anyopaque, index: u64) error{ IndexOutOfBounds, UnexpectedScalarKind }!f64 {
    return switch (try readColumn(Scalar, source, index)) {
        .float => |value| value,
        else => error.UnexpectedScalarKind,
    };
}

pub inline fn borrowScalarPayload(source: *const anyopaque, index: u64) error{IndexOutOfBounds}![]const u8 {
    const column: *const ReadColumn = @ptrCast(@alignCast(source));
    const value = try columnItem(Scalar, column, index);

    return switch (value.*) {
        inline else => |*payload| std.mem.asBytes(payload),
    };
}

inline fn columnItem(comptime T: type, column: anytype, index: u64) error{IndexOutOfBounds}!*align(1) const T {
    if (index >= column.count) return error.IndexOutOfBounds;

    const item = column.bytes.ptr + @as(usize, @intCast(index * column.stride + column.offset));

    return @ptrCast(item);
}

inline fn read(source: *const anyopaque, index: u64) error{IndexOutOfBounds}!*const NamedId {
    const rows: *const []const NamedId = @ptrCast(@alignCast(source));

    if (index >= rows.len) return error.IndexOutOfBounds;

    return &rows.*[@intCast(index)];
}
