const std = @import("std");
const Fact = @import("cli_abi").layouts.@"zig:snapshot_host".Fact;
const observation_read = @import("observation/read.zig");
const order = @import("cli_source").observation_capture;
const Self = @This();

pub const Observation = struct {
    fact: Fact,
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
    const facts = try owned.alloc(Fact, count);

    for (sorted, values, views, facts) |row, *value, *view, *fact| {
        const logical = paths[@intCast(row)];
        const observation = rows[@intCast(row)];
        const path = try owned.dupe(u8, logical);

        fact.* = try retainFact(owned, path, observation.fact);
        value.* = .{ .path = path, .directory_entries = observation.directory_entries, .fact = fact, .verified = null };
        view.* = value;
    }

    const versions = if (self.retain_versions) try owned.alloc(observation_read.VersionFields, count) else null;

    return .{ .arena = arena, .entries = views, .values = values, .versions = versions, .consistent = self.consistent };
}

pub fn takePublished(self: *Self) ?Snapshot {
    defer self.published = null;

    return self.published;
}

const ObservedPaths = struct {
    logical: []const []const u8,
    physical: []const []const u8,
};

pub fn collectPaths(allocator: std.mem.Allocator, inputs: *const Self) !ObservedPaths {
    const count = inputs.entries.count();
    const logical = try allocator.alloc([]const u8, count);

    errdefer allocator.free(logical);

    const facts = try allocator.alloc(*const Observation, count);

    defer allocator.free(facts);

    var index: usize = 0;
    var entries = inputs.entries.iterator();

    while (entries.next()) |entry| : (index += 1) {
        logical[index] = entry.key_ptr.*;
        facts[index] = entry.value_ptr;
    }

    const memory = @import("zx").memory;
    const column = memory.borrowReferencedTextPath(&.{ "fact", "physical_path" }, facts);

    const physical = try @import("cli_source").observation_output_paths.executeIn(allocator, &.{
        .logical = logical,
        .physical = @ptrCast(&column),
    });

    return .{ .logical = logical, .physical = physical };
}

pub fn retainFact(allocator: std.mem.Allocator, path: []const u8, fact: Fact) !Fact {
    return .{
        .kind = fact.kind,
        .tag = fact.tag,
        .digest = try allocator.dupe(u8, fact.digest),
        .physical_path = if (std.mem.eql(u8, path, fact.physical_path)) path else try allocator.dupe(u8, fact.physical_path),
    };
}

pub const Snapshot = struct {
    const rule = @import("cli_source").scan;
    const Request = std.meta.Child(rule.Input);
    pub const Row = std.meta.Child(std.meta.Elem(@FieldType(Request, "rows")));

    arena: std.heap.ArenaAllocator,
    entries: []const *const Row,
    values: []Row,
    versions: ?[]observation_read.VersionFields = null,
    consistent: bool,
    pub fn deinit(self: *Snapshot) void {
        self.arena.deinit();

        self.* = undefined;
    }
    pub fn find(self: Snapshot, allocator: std.mem.Allocator, path: []const u8) !?*const Row {
        return @import("cli_source").snapshot_index.executeIn(allocator, &.{
            .rows = self.entries,
            .path = path,
        });
    }

    pub fn prepareVersions(self: *Snapshot) !void {
        if (self.versions == null) self.versions = try self.arena.allocator().alloc(observation_read.VersionFields, self.values.len);
    }

    pub fn applyUpdates(self: *Snapshot, updates: anytype) void {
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
};
