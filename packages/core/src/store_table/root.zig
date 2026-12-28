const std = @import("std");
const ir = @import("../ir.zig");
const Self = @This();
const column_storage = @import("../columns.zig").storage;
pub const pctx_prefix = "$pctx.";
pub const pctx_self_path = "$pctx.self";
pub const cap_handle_prefix = "$__zx_cap_";
pub const pctx_handle_prefix = "$__zx_pctx_";
pub const pctx_defer_handle = "$__zx_pctx_defer";
pub const effect_defer_handle_prefix = "__zx_eff_defer";
pub const effect_defer_listener_handle = "__zx_eff_defer_lst";

pub fn isEffectDeferHandle(handle: []const u8) bool {
    return std.mem.startsWith(u8, handle, effect_defer_handle_prefix);
}

handles: []const []const u8 = &.{},
paths: []const []const u8 = &.{},
readable: []const bool = &.{},
types: []const u32 = &.{},
writable: []const bool = &.{},
pub fn count(self: Self) usize {
    return self.paths.len;
}

pub fn at(self: Self, index: usize) ir.StoreSlot {
    return .{ .path = self.paths[index], .type_id = @fromBackingInt(self.types[index]), .handle = self.handles[index], .readable = self.readable[index], .writable = self.writable[index] };
}

pub fn validStructure(self: Self) bool {
    const len = self.count();

    return len <= std.math.maxInt(u32) and self.types.len == len and self.handles.len == len and self.readable.len == len and self.writable.len == len;
}

pub fn fromValues(allocator: std.mem.Allocator, values: []const ir.StoreSlot) std.mem.Allocator.Error!Self {
    var storage: Storage = .{};

    errdefer storage.deinit(allocator);

    for (values) |value| try storage.append(allocator, value);

    return storage.finish(allocator);
}

pub const Storage = struct {
    const Table = Self;

    paths: column_storage.List(Table, "paths") = .empty,
    types: column_storage.List(Table, "types") = .empty,
    handles: column_storage.List(Table, "handles") = .empty,
    readable: column_storage.List(Table, "readable") = .empty,
    writable: column_storage.List(Table, "writable") = .empty,
    pub fn count(self: *const Storage) usize {
        return self.paths.items.len;
    }
    pub fn at(self: *const Storage, index: usize) ir.StoreSlot {
        return self.view().at(index);
    }
    pub fn append(self: *Storage, allocator: std.mem.Allocator, value: ir.StoreSlot) std.mem.Allocator.Error!void {
        if (self.count() == std.math.maxInt(u32)) return error.OutOfMemory;

        try column_storage.reserve(self, allocator, 1);

        self.paths.appendAssumeCapacity(value.path);
        self.types.appendAssumeCapacity(@backingInt(value.type_id));
        self.handles.appendAssumeCapacity(value.handle);
        self.readable.appendAssumeCapacity(value.readable);
        self.writable.appendAssumeCapacity(value.writable);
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
