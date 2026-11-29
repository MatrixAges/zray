const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
const ir = @import("../ir.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;
pub const Ownership = if (Layouts != void) Layouts.Ownership else enum { Copy, Borrowed, Owned };

names: []const []const u8 = &.{},
ownership: []const Ownership = &.{},
span_end: []const u64 = &.{},
span_start: []const u64 = &.{},
types: []const u32 = &.{},
pub fn count(self: Self) usize {
    return self.names.len;
}

pub fn at(self: Self, index: usize) ir.Symbol {
    return .{ .name = self.names[index], .type_id = @fromBackingInt(self.types[index]), .span = .{ .start = @intCast(self.span_start[index]), .end = @intCast(self.span_end[index]) }, .ownership = switch (self.ownership[index]) {
        .Copy => .copy,
        .Borrowed => .borrowed,
        .Owned => .owned,
    } };
}

pub fn get(self: Self, id: ir.SymbolId) ir.Symbol {
    return self.at(@backingInt(id));
}

pub fn validStructure(self: Self) bool {
    const len = self.count();

    if (len > std.math.maxInt(u32) or self.types.len != len or self.span_start.len != len or self.span_end.len != len or self.ownership.len != len) return false;

    for (self.span_start, self.span_end) |start, end| {
        if (start > std.math.maxInt(usize) or end > std.math.maxInt(usize)) return false;
    }

    return true;
}

pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.Symbol) std.mem.Allocator.Error!Self {
    var storage: Storage = .{};

    errdefer storage.deinit(allocator);

    for (values) |value| try storage.append(allocator, value);

    return storage.finish(allocator);
}

pub const Storage = struct {
    const Table = Self;

    names: column_storage.List(Table, "names") = .empty,
    types: column_storage.List(Table, "types") = .empty,
    span_start: column_storage.List(Table, "span_start") = .empty,
    span_end: column_storage.List(Table, "span_end") = .empty,
    ownership: column_storage.List(Table, "ownership") = .empty,
    pub fn count(self: *const Storage) usize {
        return self.names.items.len;
    }
    pub fn at(self: *const Storage, index: usize) ir.Symbol {
        return self.view().at(index);
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.Symbol) std.mem.Allocator.Error!void {
        if (self.count() == std.math.maxInt(u32)) return error.OutOfMemory;

        try column_storage.reserve(self, allocator, 1);

        self.names.appendAssumeCapacity(value.name);
        self.types.appendAssumeCapacity(@backingInt(value.type_id));
        self.span_start.appendAssumeCapacity(value.span.start);
        self.span_end.appendAssumeCapacity(value.span.end);

        self.ownership.appendAssumeCapacity(switch (value.ownership) {
            .copy => .Copy,
            .borrowed => .Borrowed,
            .owned => .Owned,
        });
    }
    /// Adds the source suffix as fresh symbols. Borrowed names must outlive the destination.
    pub fn appendFresh(self: *Storage, allocator: std.mem.Allocator, source: Table, first: usize, borrow_names: bool) std.mem.Allocator.Error!void {
        const length = source.count() - first;
        const base = self.count();

        if (length == 0) return;
        if (length > std.math.maxInt(u32) - base) return error.OutOfMemory;
        try column_storage.reserve(self, allocator, length);

        const names = self.names.unusedCapacitySlice()[0..length];

        if (borrow_names) {
            @memcpy(names, source.names[first..]);
        } else {
            var copied: usize = 0;

            errdefer for (names[0..copied]) |name| allocator.free(name);

            for (source.names[first..], names) |name, *target| {
                target.* = try allocator.dupe(u8, name);
                copied += 1;
            }
        }

        inline for (.{ "types", "span_start", "span_end" }) |name| {
            @memcpy(@field(self, name).unusedCapacitySlice()[0..length], @field(source, name)[first..]);
        }

        @memset(self.ownership.unusedCapacitySlice()[0..length], .Copy);

        inline for (@typeInfo(Storage).@"struct".field_names) |name| {
            @field(self, name).items.len += length;
        }
    }

    pub fn view(self: *const Storage) Table {
        return column_storage.items(Table, self);
    }
    pub fn finish(self: *Storage, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
        return column_storage.finish(Table, self, allocator);
    }
    pub fn deinit(self: *Storage, allocator: std.mem.Allocator) void {
        column_storage.deinit(self, allocator);
    }
};
