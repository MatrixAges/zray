const std = @import("std");
const Snapshot = @import("snapshot.zig");
const storage = @import("observation/storage.zig");
const order = @import("cli_source").observation_capture;
const Self = @This();

pub const Observation = struct {
    fact: storage.Fact,
    consumed: bool = false,
    directory_entries: bool = false,
    backend_preloaded: bool = false,
};

pub const Observations = std.StringHashMapUnmanaged(Observation);
const registration = @import("observation/registration.zig");

arena: std.heap.ArenaAllocator,
cwd: []const u8,

entries: Observations = .empty,
consistent: bool = true,
retain_versions: bool = false,
previous: ?*const Snapshot = null,
published: ?Snapshot = null,
pub fn init(io: std.Io, allocator: std.mem.Allocator) !Self {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", arena.allocator());

    return .{ .arena = arena, .cwd = cwd };
}

pub fn deinit(self: *Self) void {
    if (self.published) |*snapshot| snapshot.deinit();

    self.arena.deinit();

    self.* = undefined;
}

pub fn add(self: *Self, io: std.Io, path: []const u8) !void {
    _ = try registration.add(self, io, path, false);
}

pub fn addDirectory(self: *Self, io: std.Io, path: []const u8) !void {
    _ = try registration.add(self, io, path, true);
}

pub fn record(self: *Self, io: std.Io, path: []const u8, source: []const u8) !void {
    return registration.record(self, io, path, source);
}

pub fn observed(self: *const Self, allocator: std.mem.Allocator) !Snapshot {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const owned = arena.allocator();
    const count = self.entries.count();
    const paths = try temporary.alloc([]const u8, count);
    const rows = try temporary.alloc(*const Observation, count);
    var iterator = self.entries.iterator();
    var index: usize = 0;

    while (iterator.next()) |entry| : (index += 1) {
        paths[index] = entry.key_ptr.*;
        rows[index] = entry.value_ptr;
    }

    const sorted = try order.executeValue(temporary, paths);
    const values = try owned.alloc(Snapshot.Row, count);
    const views = try owned.alloc(*const Snapshot.Row, count);
    const facts = try owned.alloc(storage.Fact, count);

    for (sorted, values, views, facts) |row, *value, *view, *fact| {
        const logical = paths[@intCast(row)];
        const observation = rows[@intCast(row)];
        const path = try owned.dupe(u8, logical);

        fact.* = try storage.retainFact(owned, path, observation.fact);
        value.* = .{ .path = path, .directory_entries = observation.directory_entries, .fact = fact, .verified = null };
        view.* = value;
    }

    const versions = if (self.retain_versions) try owned.alloc(storage.read.VersionFields, count) else null;

    return .{ .arena = arena, .entries = views, .values = values, .versions = versions, .consistent = self.consistent };
}

pub fn takePublished(self: *Self) ?Snapshot {
    defer self.published = null;

    return self.published;
}
