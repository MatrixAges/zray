const std = @import("std");
pub const Table = BorrowedTable;
pub const Storage = OwnedColumns;

pub fn copy(allocator: std.mem.Allocator, origin: Origin) std.mem.Allocator.Error!Origin {
    return switch (origin) {
        .source => |path| .{ .source = try allocator.dupe(u8, path) },
        .native => |specifier| .{ .native = try allocator.dupe(u8, specifier) },
        .external => |entry| external: {
            const module = try allocator.dupe(u8, entry.module);

            errdefer allocator.free(module);

            break :external .{ .external = .{
                .module = module,
                .member = try allocator.dupe(u8, entry.member),
            } };
        },
    };
}

const ir = @import("zx").ir;

pub const Origin = union(enum) {
    source: []const u8,
    native: []const u8,
    external: struct { module: []const u8, member: []const u8 },
};

pub const Item = struct { type_id: ir.TypeId, origin: Origin, name: []const u8 };

pub const BorrowedTable = struct {
    const model = @import("root.zig");
    const Self = @This();

    ids: []const u32 = &.{},
    kinds: []const u8 = &.{},
    owners: []const []const u8 = &.{},
    members: []const []const u8 = &.{},
    names: []const []const u8 = &.{},
    pub fn count(self: Self) usize {
        return self.ids.len;
    }

    pub fn hasValidShape(self: Self) bool {
        if (self.kinds.len != self.ids.len or self.owners.len != self.ids.len or
            self.members.len != self.ids.len or self.names.len != self.ids.len) return false;

        for (self.kinds, self.members) |kind, member| {
            if (kind > 2 or (kind != 2 and member.len != 0)) return false;
        }

        return true;
    }

    pub fn at(self: Self, index: usize) model.Item {
        return .{
            .type_id = @fromBackingInt(self.ids[index]),
            .origin = switch (self.kinds[index]) {
                0 => .{ .source = self.owners[index] },
                1 => .{ .native = self.owners[index] },
                2 => .{ .external = .{ .module = self.owners[index], .member = self.members[index] } },
                else => unreachable,
            },
            .name = self.names[index],
        };
    }

    pub fn borrow(comptime Bindings: type, self: Self) Bindings {
        return .{ .ids = self.ids, .kinds = self.kinds, .owners = self.owners, .members = self.members };
    }
};

pub const OwnedColumns = struct {
    const model = @import("root.zig");
    const Self = @This();

    ids: std.ArrayList(u32) = .empty,
    kinds: std.ArrayList(u8) = .empty,
    owners: std.ArrayList([]const u8) = .empty,
    members: std.ArrayList([]const u8) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    pub fn view(self: *const Self) Table {
        return .{
            .ids = self.ids.items,
            .kinds = self.kinds.items,
            .owners = self.owners.items,
            .members = self.members.items,
            .names = self.names.items,
        };
    }
    pub fn append(self: *Self, allocator: std.mem.Allocator, item: model.Item) std.mem.Allocator.Error!void {
        try self.ensureUnusedCapacity(allocator, 1);

        self.appendAssumeCapacity(item);
    }
    pub fn ensureUnusedCapacity(self: *Self, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!void {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            try @field(self, name).ensureUnusedCapacity(allocator, count);
        }
    }

    pub fn appendAssumeCapacity(self: *Self, item: model.Item) void {
        const kind: u8 = switch (item.origin) {
            .source => 0,
            .native => 1,
            .external => 2,
        };

        const owner = switch (item.origin) {
            .source, .native => |value| value,
            .external => |value| value.module,
        };

        self.ids.appendAssumeCapacity(@backingInt(item.type_id));
        self.kinds.appendAssumeCapacity(kind);
        self.owners.appendAssumeCapacity(owner);
        self.members.appendAssumeCapacity(if (item.origin == .external) item.origin.external.member else "");
        self.names.appendAssumeCapacity(item.name);
    }

    pub fn appendTable(self: *Self, allocator: std.mem.Allocator, table: Table) std.mem.Allocator.Error!void {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            try @field(self, name).ensureUnusedCapacity(allocator, table.count());
        }

        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            @field(self, name).appendSliceAssumeCapacity(@field(table, name));
        }
    }

    pub fn retainPrefix(self: *Self, len: usize) void {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            @field(self, name).items = @field(self, name).items[0..len];
        }
    }

    pub fn clearRetainingCapacity(self: *Self) void {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            @field(self, name).clearRetainingCapacity();
        }
    }
};
