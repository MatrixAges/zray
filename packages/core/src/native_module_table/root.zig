const std = @import("std");
const ir = @import("../ir.zig");
const Self = @This();

identities: []const ?[]const u8 = &.{},
import_names: []const []const u8 = &.{},
specifiers: []const []const u8 = &.{},
type_ids: []const []const u32 = &.{},
type_names: []const []const []const u8 = &.{},
type_namespaces: []const []const []const u8 = &.{},
pub fn count(self: Self) usize {
    return self.specifiers.len;
}

pub fn prefix(self: Self, len: usize) Self {
    var result: Self = .{};

    inline for (@typeInfo(Self).@"struct".field_names) |name| @field(result, name) = @field(self, name)[0..len];

    return result;
}

pub fn at(self: Self, index: usize) ir.NativeModule {
    return .{
        .specifier = self.specifiers[index],
        .import_name = self.import_names[index],
        .identity = self.identities[index],
        .type_namespace = self.type_namespaces[index],
        .types = .{ .names = self.type_names[index], .type_ids = self.type_ids[index] },
    };
}

pub fn validStructure(self: Self) bool {
    if (self.count() > std.math.maxInt(u32)) return false;

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        if (@field(self, name).len != self.count()) return false;
    }

    for (self.type_names, self.type_ids) |names, ids| {
        if (names.len != ids.len or names.len > std.math.maxInt(u32)) return false;
    }

    return true;
}

pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.NativeModule) std.mem.Allocator.Error!Self {
    var storage: @import("storage.zig") = .{};

    errdefer storage.deinit(allocator);

    for (values) |value| try storage.append(allocator, value);

    return storage.finish(allocator);
}

pub fn jsonRows(self: Self) JsonRows {
    return .{ .table = self };
}

const JsonRows = struct {
    table: Self,
    pub fn jsonStringify(self: @This(), writer: anytype) !void {
        try writer.beginArray();

        for (0..self.table.count()) |index| {
            const value = self.table.at(index);

            try writer.write(.{
                .specifier = value.specifier,
                .import_name = value.import_name,
                .identity = value.identity,
                .type_namespace = value.type_namespace,
                .types = BindingRows{ .bindings = value.types },
            });
        }

        try writer.endArray();
    }
};

const BindingRows = struct {
    bindings: ir.NativeBindings,
    pub fn jsonStringify(self: BindingRows, writer: anytype) !void {
        try writer.beginArray();
        for (0..self.bindings.count()) |index| try writer.write(self.bindings.at(index));
        try writer.endArray();
    }
};

pub const Bindings = struct {
    names: []const []const u8 = &.{},
    type_ids: []const u32 = &.{},
    pub fn count(self: Bindings) usize {
        return self.names.len;
    }

    pub fn at(self: Bindings, index: usize) ir.Export {
        return .{ .name = self.names[index], .type_id = @fromBackingInt(self.type_ids[index]) };
    }

    pub fn validStructure(self: Bindings) bool {
        return self.names.len == self.type_ids.len and self.count() <= std.math.maxInt(u32);
    }
    pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.Export) std.mem.Allocator.Error!Bindings {
        if (values.len > std.math.maxInt(u32)) return error.OutOfMemory;

        const names = try allocator.alloc([]const u8, values.len);

        errdefer allocator.free(names);

        const ids = try allocator.alloc(u32, values.len);

        for (values, names, ids) |value, *name, *id| {
            name.* = value.name;
            id.* = @backingInt(value.type_id);
        }

        return .{ .names = names, .type_ids = ids };
    }
};
