const std = @import("std");
const read = @import("observation/read.zig");
const rule = @import("cli_source").scan;
const Request = std.meta.Child(rule.Input);
pub const Row = std.meta.Child(std.meta.Elem(@FieldType(Request, "rows")));
const Self = @This();

arena: std.heap.ArenaAllocator,
entries: []const *const Row,
values: []Row,

versions: ?[]read.VersionFields = null,
consistent: bool,
pub fn deinit(self: *Self) void {
    self.arena.deinit();

    self.* = undefined;
}

pub fn find(self: Self, allocator: std.mem.Allocator, path: []const u8) !?*const Row {
    const rule_lookup = @import("cli_source").snapshot_index;

    const index = try rule_lookup.executeValue(allocator, &.{
        .rows = self.entries,
        .path = path,
    });

    return if (index) |row| self.entries[@intCast(row)] else null;
}

pub fn prepareVersions(self: *Self) !void {
    if (self.versions == null) self.versions = try self.arena.allocator().alloc(read.VersionFields, self.values.len);
}

pub fn applyUpdates(self: *Self, updates: anytype) void {
    if (updates.len == 0) return;

    const versions = self.versions.?;

    for (updates) |update| {
        const index: usize = @intCast(update.row);
        const row = &self.values[index];

        row.verified = if (update.verified) |version| verified: {
            versions[index].set(version);

            break :verified &versions[index].view;
        } else null;
    }
}
