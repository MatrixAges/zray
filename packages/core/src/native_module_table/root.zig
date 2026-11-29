const std = @import("std");
const ir = @import("../ir.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;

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
    var storage: Storage = .{};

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

pub const Storage = struct {
    const Table = Self;

    identities: column_storage.List(Table, "identities") = .empty,
    import_names: column_storage.List(Table, "import_names") = .empty,
    specifiers: column_storage.List(Table, "specifiers") = .empty,
    type_ids: column_storage.List(Table, "type_ids") = .empty,
    type_names: column_storage.List(Table, "type_names") = .empty,
    type_namespaces: column_storage.List(Table, "type_namespaces") = .empty,
    pub fn count(self: *const Storage) usize {
        return self.specifiers.items.len;
    }
    pub fn at(self: *const Storage, index: usize) ir.NativeModule {
        return self.view().at(index);
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.NativeModule) std.mem.Allocator.Error!void {
        try self.reserve(allocator, 1);

        self.identities.appendAssumeCapacity(value.identity);
        self.import_names.appendAssumeCapacity(value.import_name);
        self.specifiers.appendAssumeCapacity(value.specifier);
        self.type_ids.appendAssumeCapacity(value.types.type_ids);
        self.type_names.appendAssumeCapacity(value.types.names);
        self.type_namespaces.appendAssumeCapacity(value.type_namespace);
    }
    pub fn reserve(self: *Storage, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
        if (additional > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;
        try column_storage.reserve(self, allocator, additional);
    }

    pub fn commitTail(self: *Storage, len: usize) void {
        inline for (@typeInfo(Storage).@"struct".field_names) |name| _ = @field(self, name).addManyAsSliceAssumeCapacity(len);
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
