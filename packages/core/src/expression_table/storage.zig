const std = @import("std");
const column_storage = @import("../columns.zig").storage;
const model = @import("model.zig");
const Self = @This();

kinds: column_storage.List(model.Table, "kinds") = .empty,
types: column_storage.List(model.Table, "types") = .empty,
lhs: column_storage.List(model.Table, "lhs") = .empty,
rhs: column_storage.List(model.Table, "rhs") = .empty,
extra: column_storage.List(model.Table, "extra") = .empty,
spans: column_storage.List(model.Table, "spans") = .empty,
strings: column_storage.List(model.Table, "strings") = .empty,
pub fn count(self: *const Self) usize {
    return self.kinds.items.len;
}

pub fn at(self: *const Self, index: usize) @import("row.zig").Expression {
    return self.view().at(index);
}

pub const append = @import("append.zig").expression;
pub const appendHeader = @import("append.zig").header;
pub const reserveHeaders = @import("storage.zig").Capacity.headers;
pub const reserveColumns = @import("storage.zig").Capacity.prepare;
pub const reserveObject = @import("storage.zig").Capacity.object;

pub fn view(self: *const Self) model.Table {
    return column_storage.items(model.Table, self);
}

pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!model.Table {
    return column_storage.finish(model.Table, self, allocator);
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    column_storage.deinit(self, allocator);
}

pub const Capacity = struct {
    const Storage = @import("storage.zig");

    pub fn expression(self: *Storage, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!void {
        try headers(self, allocator, 1);
        try payload(self, allocator, source);
    }
    pub fn payload(self: *Storage, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!void {
        const words: u64 = switch (source.value) {
            .string => return prepare(self, allocator, &.{"strings"}, 1),
            .binary, .conditional, .list_update => 2,
            .iteration => 6,
            .list, .tuple, .template => |items| items.len,
            .map => |entries| 2 * @as(u64, entries.len),
            .task => |value| 1 + @as(u64, value.captures.len),
            .parallel => |items| 2 * @as(u64, items.len),
            .list_operation => |value| 2 + @as(u64, value.arguments.len),
            .system_op => |value| 2 + @as(u64, value.arguments.len),
            .transform => |value| 4 + @as(u64, value.parameters.len),
            .scope => |value| 1 + 3 * @as(u64, value.bindings.len),
            .call => |value| 2 + @as(u64, value.stores.len),
            .match_expr => |value| 2 + 2 * @as(u64, value.arms.len),
            .object => |value| return objectPayload(self, allocator, value.fields.len, value.evaluation.len),
            .union_match => |value| 2 + 3 * @as(u64, value.arms.len),
            .mut_project => |value| if (value.key != null) 3 else 1,
            else => return,
        };

        try extra(self, allocator, words);
    }
    pub fn object(self: *Storage, allocator: std.mem.Allocator, fields: usize, evaluation: usize) std.mem.Allocator.Error!void {
        try headers(self, allocator, 1);
        try objectPayload(self, allocator, fields, evaluation);
    }
    pub fn headers(self: *Storage, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
        try prepare(self, allocator, &.{ "kinds", "types", "lhs", "rhs" }, additional);

        const spans = std.math.mul(usize, additional, 2) catch return error.OutOfMemory;

        try self.spans.ensureUnusedCapacity(allocator, spans);
    }
    fn objectPayload(self: *Storage, allocator: std.mem.Allocator, fields: usize, evaluation: usize) std.mem.Allocator.Error!void {
        try extra(self, allocator, 1 + 2 * @as(u64, fields) + evaluation);
    }
    fn extra(self: *Storage, allocator: std.mem.Allocator, words: u64) std.mem.Allocator.Error!void {
        if (words > std.math.maxInt(u32)) return error.OutOfMemory;

        try prepare(self, allocator, &.{"extra"}, @intCast(words));
    }
    pub fn prepare(self: *Storage, allocator: std.mem.Allocator, comptime names: []const []const u8, additional: usize) std.mem.Allocator.Error!void {
        inline for (names) |name| {
            const length = @field(self, name).items.len;
            const limit = if (comptime std.mem.eql(u8, name, "spans")) std.math.maxInt(usize) else std.math.maxInt(u32);

            if (length > limit or additional > limit - length) return error.OutOfMemory;
        }

        inline for (names) |name| try @field(self, name).ensureUnusedCapacity(allocator, additional);
    }
};
