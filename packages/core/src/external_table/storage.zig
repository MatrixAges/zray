const std = @import("std");
const ir = @import("../ir.zig");
const column_storage = @import("../columns.zig").storage;
const columns = @import("../columns.zig");
const Table = @import("root.zig");
const Self = @This();

inputs: column_storage.List(Table, "inputs") = .empty,
modules: column_storage.List(Table, "modules") = .empty,
members: column_storage.List(Table, "members") = .empty,
exports: column_storage.List(Table, "exports") = .empty,
allocators: column_storage.List(Table, "allocators") = .empty,
io: column_storage.List(Table, "io") = .empty,
process: column_storage.List(Table, "process") = .empty,
tuples: column_storage.List(Table, "tuples") = .empty,
fallible: column_storage.List(Table, "fallible") = .empty,
errors: column_storage.List(Table, "errors") = .empty,
concurrent: column_storage.List(Table, "concurrent") = .empty,
pub fn count(self: *const Self) usize {
    return self.modules.items.len;
}

pub fn view(self: *const Self) Table {
    return column_storage.items(Table, self);
}

pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
    var result: Table = .{};

    const complete = collect: {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            @field(result, name) = @field(self, name).toOwnedSlice(allocator) catch break :collect false;
        }

        break :collect true;
    };

    if (!complete) {
        inline for (@typeInfo(Table).@"struct".field_names) |name| allocator.free(@field(result, name));
        self.deinit(allocator);

        return error.OutOfMemory;
    }

    return result;
}

pub fn reserve(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
    if (additional == 0) return;
    if (self.count() > std.math.maxInt(u32) or additional > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;
    try column_storage.reserve(self, allocator, additional);
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    column_storage.deinit(self, allocator);
}

pub fn shrinkRetainingCapacity(self: *Self, retained: usize) void {
    std.debug.assert(retained <= self.count());

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        @field(self, name).shrinkRetainingCapacity(retained);
    }
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: ir.External) std.mem.Allocator.Error!u32 {
    try self.reserve(allocator, 1);

    return self.appendAssumeCapacity(value);
}

pub fn appendAssumeCapacity(self: *Self, value: ir.External) u32 {
    const index: u32 = @intCast(self.count());

    self.inputs.appendAssumeCapacity(if (value.input) |input| input.names else null);
    self.modules.appendAssumeCapacity(@backingInt(value.module));
    self.members.appendAssumeCapacity(value.member);
    self.exports.appendAssumeCapacity(value.export_name);
    self.allocators.appendAssumeCapacity(value.allocator_argument);
    self.io.appendAssumeCapacity(value.io_argument);
    self.process.appendAssumeCapacity(value.process_argument);
    self.tuples.appendAssumeCapacity(value.expand_tuple);
    self.fallible.appendAssumeCapacity(value.fallible);
    self.errors.appendAssumeCapacity(value.errors);
    self.concurrent.appendAssumeCapacity(value.concurrent);

    return index;
}

pub fn publishRow(self: *Self, allocator: std.mem.Allocator, row: anytype) std.mem.Allocator.Error!u32 {
    try self.reserve(allocator, 1);

    const index: u32 = @intCast(self.count());

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        const list = &@field(self, name);
        const Item = std.meta.Elem(@TypeOf(list.items));

        list.appendAssumeCapacity(columns.view(Item, @field(row, name)));
    }

    return index;
}

fn copyString(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    return if (text.len == 0) "" else try allocator.dupe(u8, text);
}

fn copyStrings(allocator: std.mem.Allocator, values: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (values.len == 0) return &.{};

    const result = try allocator.alloc([]const u8, values.len);

    for (values, result) |text, *slot| slot.* = try copyString(allocator, text);

    return result;
}

fn copyOptionalStrings(allocator: std.mem.Allocator, values: []const ?[]const u8) std.mem.Allocator.Error![]const ?[]const u8 {
    if (values.len == 0) return &.{};

    const result = try allocator.alloc(?[]const u8, values.len);

    for (values, result) |maybe_text, *slot| {
        slot.* = if (maybe_text) |text| try copyString(allocator, text) else null;
    }

    return result;
}

pub fn publishRowCopied(self: *Self, allocator: std.mem.Allocator, row: anytype) std.mem.Allocator.Error!u32 {
    try self.reserve(allocator, 1);

    const index: u32 = @intCast(self.count());

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        const list = &@field(self, name);
        const Item = std.meta.Elem(@TypeOf(list.items));
        const raw = columns.view(Item, @field(row, name));

        if (comptime std.mem.eql(u8, name, "inputs")) {
            list.appendAssumeCapacity(if (raw) |names| try copyOptionalStrings(allocator, names) else null);
        } else if (comptime std.mem.eql(u8, name, "members")) {
            list.appendAssumeCapacity(try copyStrings(allocator, raw));
        } else if (comptime std.mem.eql(u8, name, "exports")) {
            list.appendAssumeCapacity(if (raw) |text| try copyString(allocator, text) else null);
        } else if (comptime std.mem.eql(u8, name, "errors")) {
            list.appendAssumeCapacity(if (raw) |errs| try copyStrings(allocator, errs) else null);
        } else {
            list.appendAssumeCapacity(raw);
        }
    }

    return index;
}

pub fn appendTable(self: *Self, allocator: std.mem.Allocator, table: Table) std.mem.Allocator.Error!void {
    if (table.count() == 0) return;
    try self.reserve(allocator, table.count());

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        @field(self, name).appendSliceAssumeCapacity(@field(table, name));
    }
}

pub fn pop(self: *Self) void {
    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        _ = @field(self, name).pop();
    }
}
