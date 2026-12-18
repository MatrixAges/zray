const std = @import("std");
const references = @import("reference_rows.zig");

pub const NamedRows = struct {
    bytes: []const u8,
    count: u64,
    id_offset: u64,
    name_offset: u64,
    stride: u64,
};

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
    list: []const Scalar,
    pub fn clone(self: Scalar, allocator: std.mem.Allocator) std.mem.Allocator.Error!Scalar {
        return switch (self) {
            .string => |text| .{ .string = try allocator.dupe(u8, text) },
            .list => |items| blk: {
                if (items.len == 0) break :blk .{ .list = &.{} };

                const copy = try allocator.alloc(Scalar, items.len);
                var initialized: usize = 0;

                errdefer {
                    for (copy[0..initialized]) |item| item.deinit(allocator);

                    allocator.free(copy);
                }

                for (items, copy) |item, *slot| {
                    slot.* = try item.clone(allocator);
                    initialized += 1;
                }

                break :blk .{ .list = copy };
            },
            else => self,
        };
    }

    pub fn deinit(self: Scalar, allocator: std.mem.Allocator) void {
        switch (self) {
            .string => |text| allocator.free(text),
            .list => |items| {
                for (items) |item| item.deinit(allocator);

                allocator.free(items);
            },
            else => {},
        }
    }
};

pub const IndirectTextColumn = references.Column;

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
    inline fn list(self: *const ListColumn, comptime T: type, index: u64) error{IndexOutOfBounds}!T {
        const lists: ReadColumn = .{
            .bytes = self.bytes,
            .count = self.count,
            .offset = self.list_offset,
            .stride = self.list_stride,
        };

        return std.mem.bytesToValue(T, try columnBytes(T, &lists, index));
    }
};

pub inline fn borrowNames(comptime id: []const u8, items: anytype) NamedRows {
    const Item = std.meta.Child(@TypeOf(items));
    const Field = @FieldType(Item, id);
    const Raw = if (@typeInfo(Field) == .@"enum") @typeInfo(Field).@"enum".tag_type else Field;

    comptime if (@FieldType(Item, "name") != []const u8 or Raw != u32) {
        @compileError("Expected text names and 32-bit IDs");
    };

    return .{
        .bytes = std.mem.sliceAsBytes(items),
        .count = items.len,
        .id_offset = @offsetOf(Item, id),
        .name_offset = @offsetOf(Item, "name"),
        .stride = @sizeOf(Item),
    };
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

    return .{
        .items = std.mem.sliceAsBytes(items),
        .count = items.len,
        .offset = layout.offset,
        .pointer_offset = 0,
        .size = @sizeOf([]const u8),
        .stride = @sizeOf(Pointer),
    };
}

pub fn borrowSliceLengths(items: anytype) ReadColumn {
    const Slice = std.meta.Elem(@TypeOf(items));

    return .{
        .bytes = std.mem.sliceAsBytes(items),
        .count = items.len,
        .offset = if (items.len == 0) 0 else @intFromPtr(&items[0].len) - @intFromPtr(&items[0]),
        .stride = @sizeOf(Slice),
    };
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

pub inline fn readText(source: anytype, index: u64, nullable: bool) error{IndexOutOfBounds}!?[]const u8 {
    return if (nullable) try readColumn(?[]const u8, source, index) else try readColumn([]const u8, source, index);
}

pub inline fn readTextList(source: anytype, index: u64, nullable: bool) error{IndexOutOfBounds}!?[]const []const u8 {
    return if (nullable) try readColumn(?[]const []const u8, source, index) else try readColumn([]const []const u8, source, index);
}

pub inline fn readColumnIndex(source: anytype, index: u64) error{IndexOutOfBounds}!u64 {
    return try readColumn(usize, source, index);
}

pub inline fn readColumnU32List(source: anytype, index: u64) error{IndexOutOfBounds}![]const u32 {
    return readColumn([]const u32, source, index);
}

pub inline fn readColumnU64List(source: anytype, index: u64) error{IndexOutOfBounds}![]const u64 {
    return readColumn([]const u64, source, index);
}

pub inline fn readColumnU32Lists(source: anytype, index: u64) error{IndexOutOfBounds}![]const []const u32 {
    return readColumn([]const []const u32, source, index);
}

pub inline fn readFixedBytes(source: anytype, index: u64, width: u64) error{IndexOutOfBounds}![]const u8 {
    const column = readDescriptor(ReadColumn, source);
    const first = try checkedStart(&column, index, width);

    return column.bytes[first..][0..@intCast(width)];
}

pub inline fn readColumnOptionalU32(source: anytype, index: u64) error{IndexOutOfBounds}!?u32 {
    return readColumn(?u32, source, index);
}

pub inline fn readColumnOptionalU8(source: anytype, index: u64) error{IndexOutOfBounds}!?u8 {
    return readColumn(?u8, source, index);
}

pub inline fn requireColumnBounds(valid: bool) error{IndexOutOfBounds}!void {
    if (!valid) return error.IndexOutOfBounds;
}

pub inline fn listLength(source: anytype, index: u64) error{IndexOutOfBounds}!u64 {
    const column = readDescriptor(ListColumn, source);

    return (try column.list([]const u8, index)).len;
}

pub inline fn optionalListLength(source: anytype, index: u64) error{IndexOutOfBounds}!?u64 {
    const column = readDescriptor(ListColumn, source);
    const list = try column.list(?[]const u8, index) orelse return null;

    return list.len;
}

pub inline fn readOptionalTextListItem(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}![]const u8 {
    return readListMember([]const u8, true, source, index, member);
}

pub inline fn readListText(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}![]const u8 {
    return readListMember([]const u8, false, source, index, member);
}

pub inline fn readListOptionalText(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!?[]const u8 {
    return readListMember(?[]const u8, false, source, index, member);
}

pub inline fn borrowListBytes(source: anytype, index: u64) error{IndexOutOfBounds}![]const u8 {
    const column = try listColumn(source, index);
    const first: usize = if (column.count == 0) 0 else @intCast(column.offset);

    return column.bytes[first..];
}

pub inline fn readListBool(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!bool {
    return readListMember(bool, false, source, index, member);
}

pub inline fn readListIndex(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!u64 {
    return try readListMember(usize, false, source, index, member);
}

pub inline fn readListU64(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!u64 {
    return readListMember(u64, true, source, index, member);
}

pub inline fn readListOptionalU32(source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!?u32 {
    return readListMember(?u32, false, source, index, member);
}

inline fn readListMember(comptime T: type, comptime nullable: bool, source: anytype, index: u64, member: u64) error{IndexOutOfBounds}!T {
    const column = readDescriptor(ListColumn, source);

    const list = if (nullable)
        try column.list(?[]const u8, index) orelse return boundsError()

    else
        try column.list([]const u8, index);

    const items = try listItems(&column, list);
    const width = @sizeOf(T);

    if (member >= items.count or width > items.stride - items.offset) return boundsError();

    // The member fits within its stride, and listItems checked the full byte span.
    const first = member * items.stride + items.offset;

    return std.mem.bytesToValue(T, items.bytes[@intCast(first)..][0..width]);
}

pub inline fn listColumn(source: anytype, index: u64) error{IndexOutOfBounds}!ReadColumn {
    const column = readDescriptor(ListColumn, source);
    const list = try column.list([]const u8, index);

    return listItems(&column, list);
}

inline fn listItems(column: *const ListColumn, list: []const u8) error{IndexOutOfBounds}!ReadColumn {
    const size = @mulWithOverflow(@as(u64, list.len), column.stride);

    if (column.offset > column.stride or size[1] != 0 or size[0] > std.math.maxInt(usize)) return boundsError();

    return .{
        .bytes = list.ptr[0..@intCast(size[0])],
        .count = list.len,
        .stride = column.stride,
        .offset = column.offset,
    };
}

pub inline fn readColumn(comptime T: type, source: anytype, index: u64) error{IndexOutOfBounds}!T {
    const column = readDescriptor(ReadColumn, source);

    return std.mem.bytesToValue(T, try columnBytes(T, &column, index));
}

pub inline fn readScalarKind(source: anytype, index: u64) error{IndexOutOfBounds}!u8 {
    const Tag = @typeInfo(Scalar).@"union".tag_type.?;

    return @intCast(@backingInt(@as(Tag, try readColumn(Scalar, source, index))));
}

pub inline fn readScalarFloat(source: anytype, index: u64) error{ IndexOutOfBounds, UnexpectedScalarKind }!f64 {
    return switch (try readColumn(Scalar, source, index)) {
        .float => |value| value,
        else => error.UnexpectedScalarKind,
    };
}

pub inline fn borrowScalarListBytes(source: anytype, index: u64) error{ IndexOutOfBounds, UnexpectedScalarKind }![]const u8 {
    return switch (try readColumn(Scalar, source, index)) {
        .list => |items| std.mem.sliceAsBytes(items),
        else => error.UnexpectedScalarKind,
    };
}

pub inline fn scalarStride() u64 {
    return @sizeOf(Scalar);
}

pub inline fn borrowScalarList(source: anytype, index: u64) error{ IndexOutOfBounds, UnexpectedScalarKind }!ReadColumn {
    return switch (try readColumn(Scalar, source, index)) {
        .list => |items| .{
            .bytes = std.mem.sliceAsBytes(items),
            .count = items.len,
            .offset = 0,
            .stride = @sizeOf(Scalar),
        },
        else => error.UnexpectedScalarKind,
    };
}

pub inline fn borrowScalarPayload(source: anytype, index: u64) error{IndexOutOfBounds}![]const u8 {
    const column = readDescriptor(ReadColumn, source);
    const value = std.mem.bytesAsValue(Scalar, try columnBytes(Scalar, &column, index));

    return switch (value.*) {
        inline else => |*payload| std.mem.asBytes(payload),
    };
}

inline fn readDescriptor(comptime T: type, source: anytype) T {
    const Source = @TypeOf(source);

    if (@typeInfo(Source) == .pointer) return @as(*const T, @ptrCast(@alignCast(source))).*;
    if (Source == T) return source;

    var result: T = undefined;

    inline for (@typeInfo(T).@"struct".field_names) |name| @field(result, name) = @field(source, name);

    return result;
}

inline fn columnBytes(comptime T: type, column: *const ReadColumn, index: u64) error{IndexOutOfBounds}!*const [@sizeOf(T)]u8 {
    const width = @sizeOf(T);
    const first = try checkedStart(column, index, width);

    return column.bytes[first..][0..width];
}

inline fn checkedStart(column: *const ReadColumn, index: u64, width: u64) error{IndexOutOfBounds}!usize {
    if (index >= column.count) return boundsError();

    if (column.stride != 0 or column.count > 1) {
        if (column.offset > column.stride or width > column.stride - column.offset) return boundsError();
    }

    const step = @mulWithOverflow(index, column.stride);
    const first = @addWithOverflow(step[0], column.offset);
    const end = @addWithOverflow(first[0], width);

    if (step[1] != 0 or first[1] != 0 or end[1] != 0 or end[0] > column.bytes.len) return boundsError();

    return @intCast(first[0]);
}

noinline fn boundsError() error{IndexOutOfBounds} {
    @branchHint(.cold);

    return error.IndexOutOfBounds;
}
