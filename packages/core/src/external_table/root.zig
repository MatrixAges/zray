const std = @import("std");
const ir = @import("../ir.zig");
const columns = @import("../columns.zig");
const Layouts = @import("../ir.zig").Layouts;
const Self = @This();

inputs: []const ?[]const ?[]const u8 = &.{},
modules: []const u32 = &.{},
members: []const []const []const u8 = &.{},
exports: []const ?[]const u8 = &.{},
allocators: []const bool = &.{},
io: []const bool = &.{},
process: []const bool = &.{},
tuples: []const bool = &.{},
fallible: []const bool = &.{},
errors: []const ?[]const []const u8 = &.{},
concurrent: []const bool = &.{},
pub const Storage = @import("storage.zig");

comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.ExternalColumns, Self, false);
}

pub fn count(self: Self) usize {
    return self.modules.len;
}

pub fn at(self: Self, index: usize) ir.External {
    return .{
        .input = if (self.inputs[index]) |names| .{ .names = names } else null,
        .module = @fromBackingInt(self.modules[index]),
        .member = self.members[index],
        .export_name = self.exports[index],
        .allocator_argument = self.allocators[index],
        .io_argument = self.io[index],
        .process_argument = self.process[index],
        .expand_tuple = self.tuples[index],
        .fallible = self.fallible[index],
        .errors = self.errors[index],
        .concurrent = self.concurrent[index],
    };
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        if (@field(self, name).len != self.count()) return false;
    }

    return true;
}

pub fn snapshot(self: Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Self {
    var result: Self = .{};

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        const value = @field(self, name);

        @field(result, name) = try allocator.dupe(std.meta.Elem(@TypeOf(value)), value);
    }

    return result;
}

pub fn borrow(comptime Target: type, source: anytype) Target {
    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        const column = @field(source, name);

        const values = if (@typeInfo(@TypeOf(column)) == .pointer)
            column
        else
            @as([]const std.meta.Elem(@TypeOf(column.items)), column.items);

        @field(result, name) = columns.slice(@FieldType(Target, name), values);
    }

    return result;
}
