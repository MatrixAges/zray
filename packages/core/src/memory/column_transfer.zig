const std = @import("std");
const Bytes = []const u8;
const Kind = enum { value, strided, repeated, text, optional_text, words, texts, optional_texts, text_views, optional_text_views };

const Destination = struct {
    column: *const Column,
    allocator: *const std.mem.Allocator,
};

const StorageOps = struct {
    grow: *const fn (*anyopaque, std.mem.Allocator, usize) bool,
    tail: *const fn (*anyopaque) []u8,
    fn of(comptime Storage: type) *const StorageOps {
        const Typed = struct {
            fn grow(context: *anyopaque, allocator: std.mem.Allocator, count: usize) bool {
                const list: *Storage = @ptrCast(@alignCast(context));

                list.ensureUnusedCapacity(allocator, count) catch return false;

                return true;
            }
            fn tail(context: *anyopaque) []u8 {
                const list: *Storage = @ptrCast(@alignCast(context));

                return std.mem.sliceAsBytes(list.unusedCapacitySlice());
            }
        };

        return &.{ .grow = Typed.grow, .tail = Typed.tail };
    }
};

pub const Column = struct {
    source: Bytes,
    source_count: usize,
    length: *usize,
    list: *anyopaque,
    capacity: *const usize,
    ops: *const StorageOps,
    width: usize,
    stride: u32 = 0,
    kind: Kind,
    fn describe(self: *const Column, comptime View: type, destination: *const Destination) View {
        return .{
            .target = std.mem.asBytes(destination),
            .layout = switch (self.kind) {
                .value => .Contiguous,
                .strided, .repeated => .Projected,
                else => .Retained,
            },
            .stride = self.stride,
            .width = self.width,
            .text_lists = if (self.kind == .texts) alignedItems([]const Bytes, self.source) else null,
            .optional_text_lists = if (self.kind == .optional_texts) alignedItems(?[]const Bytes, self.source) else null,
        };
    }
    pub fn reserve(self: Column, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!usize {
        if (count > self.capacity.* - self.length.*) {
            if (!self.ops.grow(self.list, allocator, count)) return error.OutOfMemory;
        }

        return self.length.*;
    }

    pub fn appendBorrowed(self: Column, first: usize, count: usize) void {
        self.copyAt(first * self.width, 0, count);

        self.length.* += count;
    }

    fn copyAt(self: Column, offset: usize, row: usize, count: usize) void {
        if (self.width == 0 or count == 0) return;

        const target = self.tail()[row * self.width ..];
        const length = count * self.width;

        @memcpy(target[0..length], self.source[offset..][0..length]);
    }
    pub fn sourceLength(self: Column) ?u64 {
        return if (self.width != 0 and self.kind != .repeated) self.source_count else null;
    }
    fn tail(self: Column) []u8 {
        return self.ops.tail(self.list);
    }
};

pub const Groups = []const []const Column;

pub fn bind(target: anytype, source: anytype, comptime copy_payloads: bool, comptime borrow_text: bool) Column {
    const Value = std.meta.Elem(@TypeOf(target.items));

    return .{
        .source = std.mem.sliceAsBytes(source),
        .source_count = source.len,
        .length = &target.items.len,
        .list = target,
        .capacity = &target.capacity,
        .ops = StorageOps.of(std.meta.Child(@TypeOf(target))),
        .width = @sizeOf(Value),
        .kind = comptime kind(Value, copy_payloads, borrow_text),
    };
}

pub fn borrowRowField(target: anytype, comptime name: []const u8, rows: anytype) Column {
    const Row = std.meta.Elem(@TypeOf(rows));
    const Value = std.meta.Elem(@TypeOf(target.items));
    const Field = @FieldType(Row, name);

    comptime std.debug.assert(@sizeOf(Field) == @sizeOf(Value) and @alignOf(Field) == @alignOf(Value));

    var column = bind(target, @as([]const Value, &.{}), false, true);
    const bytes = std.mem.sliceAsBytes(rows);

    column.source = if (rows.len == 0) bytes else bytes[@offsetOf(Row, name)..];
    column.source_count = rows.len;
    column.stride = @sizeOf(Row);
    column.kind = .strided;

    return column;
}

pub fn repeat(target: anytype, value: anytype) Column {
    const Value = std.meta.Elem(@TypeOf(target.items));
    var column = bind(target, @as([]const Value, &.{}), false, false);

    column.source = std.mem.asBytes(value);
    column.source_count = 1;
    column.kind = .repeated;

    return column;
}

fn kind(comptime Value: type, comptime copy_payloads: bool, comptime borrow_text: bool) Kind {
    if (!copy_payloads) return .value;
    if (Value == Bytes) return if (borrow_text) .value else .text;
    if (Value == ?Bytes) return if (borrow_text) .value else .optional_text;
    if (Value == []const Bytes) return if (borrow_text) .text_views else .texts;
    if (Value == ?[]const Bytes) return if (borrow_text) .optional_text_views else .optional_texts;

    const info = @typeInfo(Value);

    if (info == .pointer and info.pointer.size == .slice) {
        const Element = info.pointer.child;

        if (Element == u32 or (@typeInfo(Element) == .@"enum" and @typeInfo(Element).@"enum".tag_type == u32)) return .words;

        @compileError("Unsupported owned column element " ++ @typeName(Value));
    }

    if (info == .optional and @typeInfo(info.optional.child) == .pointer) @compileError("Unsupported owned optional column element " ++ @typeName(Value));

    return .value;
}

pub fn Description(comptime GroupsView: type, comptime group_count: usize, comptime column_count: usize) type {
    const Group = std.meta.Elem(GroupsView);
    const ColumnView = std.meta.Child(std.meta.Elem(@FieldType(Group, "columns")));

    return struct {
        const Self = @This();

        groups: [group_count]Group = undefined,
        destinations: [column_count]Destination = undefined,
        columns: [column_count]ColumnView = undefined,
        column_views: [column_count]*const ColumnView = undefined,
        pub fn bind(self: *Self, allocator: *const std.mem.Allocator, groups: Groups) GroupsView {
            var first: usize = 0;

            for (groups, &self.groups) |group, *view| {
                const end = first + group.len;

                for (group, self.destinations[first..end], self.columns[first..end], self.column_views[first..end]) |*column, *destination, *value, *pointer| {
                    destination.* = .{ .column = column, .allocator = allocator };
                    value.* = column.describe(ColumnView, destination);
                    pointer.* = value;
                }

                view.* = .{ .columns = self.column_views[first..end] };
                first = end;
            }

            return &self.groups;
        }
    };
}

pub fn copy(allocator: std.mem.Allocator, columns: []const Column, first: usize, count: usize) bool {
    if (count == 0) return true;

    for (columns, 0..) |column, field| {
        copyColumn(allocator, column, first, count) catch {
            discard(allocator, columns[0..field], count);

            return false;
        };
    }

    return true;
}

pub fn discard(allocator: std.mem.Allocator, columns: []const Column, count: usize) void {
    if (count != 0) discardColumns(allocator, columns, count);
}

pub fn publish(columns: []const Column, count: usize) void {
    for (columns) |column| column.length.* += count;
}

pub fn reserveOne(target: Bytes, count: u64) std.mem.Allocator.Error!u64 {
    const length = std.math.cast(usize, count) orelse return error.OutOfMemory;
    const destination = destinationFrom(target);

    return destination.column.reserve(destination.allocator.*, length);
}

pub inline fn copyRange(target: Bytes, offset: u64, row: u64, count: u64) void {
    const column = destinationFrom(target).column;
    const first: usize = @intCast(offset);
    const start: usize = @intCast(row);
    const length: usize = @intCast(count);

    column.copyAt(first, start, length);
}

pub fn retainItem(target: Bytes, from: u64, to: u64, texts: ?[]const Bytes) bool {
    const bound = destinationFrom(target);
    const column = bound.column;
    const row: usize = @intCast(to);
    const allocator = bound.allocator.*;

    switch (column.kind) {
        .value, .strided, .repeated => unreachable,
        inline else => |format| {
            const payload = Payload(format);
            const destination = alignedItems(payload.Value, column.tail());

            if (destination.len == 0) return false;

            destination[row] = switch (format) {
                .texts => clone(allocator, texts.?, false) catch return false,
                .optional_texts => clone(allocator, texts, false) catch return false,
                else => item: {
                    const source = alignedItems(payload.Value, column.source);

                    if (source.len == 0) return false;

                    break :item clone(allocator, source[@intCast(from)], payload.borrow_text) catch return false;
                },
            };
        },
    }

    return true;
}

pub fn releaseItem(target: Bytes, row: u64) void {
    const bound = destinationFrom(target);
    const column = bound.column;

    switch (column.kind) {
        .value, .strided, .repeated => unreachable,
        inline else => |format| {
            const payload = Payload(format);
            const destination = alignedItems(payload.Value, column.tail());

            if (destination.len == 0) return;

            release(bound.allocator.*, destination[@intCast(row)], payload.borrow_text);
        },
    }
}

fn destinationFrom(target: Bytes) *const Destination {
    return @ptrCast(@alignCast(target.ptr));
}

fn Payload(comptime kind_value: Kind) type {
    return struct {
        const Value = switch (kind_value) {
            .text => Bytes,
            .optional_text => ?Bytes,
            .words => []const u32,
            .texts, .text_views => []const Bytes,
            .optional_texts, .optional_text_views => ?[]const Bytes,
            .value, .strided, .repeated => unreachable,
        };

        const borrow_text = kind_value == .text_views or kind_value == .optional_text_views;
    };
}

fn copyBytes(column: Column, first: usize, count: usize) void {
    switch (column.kind) {
        .value => column.copyAt(first * column.width, 0, count),
        .strided, .repeated => for (0..count) |row| {
            column.copyAt((first + row) * @as(usize, column.stride), row, 1);
        },
        else => unreachable,
    }
}

fn copyColumn(allocator: std.mem.Allocator, column: Column, first: usize, count: usize) std.mem.Allocator.Error!void {
    switch (column.kind) {
        .value, .strided, .repeated => copyBytes(column, first, count),
        inline else => |format| {
            const payload = Payload(format);

            try cloneRange(payload.Value, payload.borrow_text, allocator, column, first, count);
        },
    }
}

fn discardColumns(allocator: std.mem.Allocator, columns: []const Column, count: usize) void {
    var iterator = std.mem.reverseIterator(columns);

    while (iterator.next()) |column| switch (column.kind) {
        .value, .strided, .repeated => {},
        inline else => |format| {
            const payload = Payload(format);

            releaseRange(payload.Value, payload.borrow_text, allocator, column, count);
        },
    };
}

fn cloneRange(comptime Value: type, comptime borrow_text: bool, allocator: std.mem.Allocator, column: Column, first: usize, count: usize) std.mem.Allocator.Error!void {
    if (count == 0) return;

    const source = alignedItems(Value, column.source);
    const tail = alignedItems(Value, column.tail())[0..count];
    var copied: usize = 0;

    errdefer for (tail[0..copied]) |value| release(allocator, value, borrow_text);

    for (source[first..][0..count], tail) |value, *slot| {
        slot.* = try clone(allocator, value, borrow_text);
        copied += 1;
    }
}

fn releaseRange(comptime Value: type, comptime borrow_text: bool, allocator: std.mem.Allocator, column: Column, count: usize) void {
    if (count == 0) return;

    const tail = alignedItems(Value, column.tail());

    for (tail[0..count]) |value| release(allocator, value, borrow_text);
}

fn alignedItems(comptime Value: type, bytes: anytype) if (@TypeOf(bytes) == Bytes) []const Value else []Value {
    if (bytes.len == 0) return &.{};

    const Aligned = if (@TypeOf(bytes) == Bytes) []align(@alignOf(Value)) const u8 else []align(@alignOf(Value)) u8;

    return std.mem.bytesAsSlice(Value, @as(Aligned, @alignCast(bytes)));
}

fn clone(allocator: std.mem.Allocator, value: anytype, comptime borrow_text: bool) std.mem.Allocator.Error!@TypeOf(value) {
    const Value = @TypeOf(value);

    if (comptime borrow_text and Value == Bytes) return value;

    return switch (@typeInfo(Value)) {
        .optional => if (value) |item| try clone(allocator, item, borrow_text) else null,
        .pointer => |pointer| if (@typeInfo(pointer.child) != .pointer or borrow_text)
            try allocator.dupe(pointer.child, value)
        else copy: {
            const output = try allocator.alloc(pointer.child, value.len);
            var initialized: usize = 0;

            errdefer {
                for (output[0..initialized]) |item| release(allocator, item, borrow_text);

                allocator.free(output);
            }

            for (value, output) |item, *slot| {
                slot.* = try clone(allocator, item, borrow_text);
                initialized += 1;
            }

            break :copy output;
        },
        else => unreachable,
    };
}

fn release(allocator: std.mem.Allocator, value: anytype, comptime borrow_text: bool) void {
    if (comptime borrow_text and @TypeOf(value) == Bytes) return;

    switch (@typeInfo(@TypeOf(value))) {
        .optional => if (value) |item| release(allocator, item, borrow_text),
        .pointer => |pointer| {
            if (@typeInfo(pointer.child) == .pointer and !borrow_text) for (value) |item| release(allocator, item, borrow_text);

            allocator.free(value);
        },
        else => unreachable,
    }
}

pub fn borrowLengths(storage: anytype) [@typeInfo(std.meta.Child(@TypeOf(storage))).@"struct".field_names.len]*usize {
    const fields = @typeInfo(std.meta.Child(@TypeOf(storage))).@"struct".field_names;
    var lengths: [fields.len]*usize = undefined;

    inline for (fields, &lengths) |name, *length| {
        length.* = &@field(storage, name).items.len;
    }

    return lengths;
}

pub inline fn advanceLength(target: Bytes, added: u64) void {
    destinationFrom(target).column.length.* += @intCast(added);
}
