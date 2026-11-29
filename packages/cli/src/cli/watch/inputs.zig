const std = @import("std");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";
const Fact = layouts.Fact;
const observation_read = @import("observation/read.zig");
const source = @import("cli_source");
const Self = @This();
pub const Inputs = Self;

pub const observation = struct {
    pub const read = observation_read;
};

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{observation_read}).resolve;
const Registry = std.meta.Child(@FieldType(source.add.zx_pending, "store_0"));

const empty_registry: std.meta.Child(Registry) = .{
    .observation_index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} },
    .entries = &.{},
    .consistent = true,
};

arena: std.heap.ArenaAllocator,
cwd: []const u8,
registry: Registry = &empty_registry,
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

pub fn context(self: *const Self) layouts.ObservationContext {
    return .{
        .cwd = self.cwd,
        .windows = @import("builtin").os.tag == .windows,
        .previous = if (self.previous) |snapshot| snapshot.entries else &.{},
    };
}

pub fn executionAllocator(self: ?*Self, fallback: std.mem.Allocator) std.mem.Allocator {
    return if (self) |inputs| inputs.arena.allocator() else fallback;
}

pub fn add(self: *Self, io: std.Io, path: []const u8) !void {
    return self.register(io, path, false);
}

pub fn addDirectory(self: *Self, io: std.Io, path: []const u8) !void {
    return self.register(io, path, true);
}

fn register(self: *Self, io: std.Io, path: []const u8, directory: bool) !void {
    const allocator = self.arena.allocator();
    var host = try StoreHost(source.add, null).init(allocator, self);

    _ = try source.add.executeIn(allocator, &.{
        .registration = &self.context(),
        .path = path,
        .directory_entries = directory,
        .backend_input = false,
        .preload = null,
    }, &host, io);
}

pub fn record(self: *Self, io: std.Io, path: []const u8, bytes: []const u8) !void {
    const entry = source.register_observed_file;
    const allocator = self.arena.allocator();
    var host = try StoreHost(entry, null).init(allocator, self);

    try entry.executeIn(allocator, &.{
        .registration = &self.context(),
        .path = path,
        .bytes = bytes,
    }, &host, io);
}

pub fn contains(self: *const Self, path: []const u8) bool {
    const row = source.registered_observation_index.executeIn(.failing, &.{
        .observation_index = self.registry.observation_index,
        .path = path,
    }) catch unreachable;

    return if (row) |index| self.registry.entries[@intCast(index)] != null else false;
}

pub fn paths(self: *const Self, allocator: std.mem.Allocator) ![]const []const u8 {
    return source.registered_observation_paths.executeValue(allocator, self.registry.entries);
}

pub fn StoreHost(comptime Entry: type, comptime initial: anytype) type {
    const Pending = Entry.zx_pending;

    return struct {
        const Host = @This();

        store_0: Slot("store_0"),
        store_1: Slot("store_1"),
        store_2: Slot("store_2"),
        store_3: Slot("store_3"),
        store_4: Slot("store_4"),
        store_5: Slot("store_5"),
        store_6: Slot("store_6"),
        fn Slot(comptime name: []const u8) type {
            return if (@hasField(Pending, name)) *std.meta.Child(@FieldType(Pending, name)) else void;
        }
        pub fn init(allocator: std.mem.Allocator, inputs: ?*Self) !Host {
            var host: Host = undefined;

            inline for (@typeInfo(Pending).@"struct".field_names) |name| {
                const State = std.meta.Child(Slot(name));

                const state: ?*State = if (comptime State == Registry)
                    if (inputs) |tracking| &tracking.registry else null
                else
                    null;

                @field(host, name) = state orelse local: {
                    const slot = try allocator.create(State);

                    slot.* = if (comptime State == Registry) &empty_registry else &(comptime initial(State));

                    break :local slot;
                };
            }

            return host;
        }
        pub fn commit(self: *Host, pending: Pending) error{}!void {
            inline for (@typeInfo(Pending).@"struct".field_names) |name| {
                if (@field(pending, name)) |next| @field(self, name).* = next;
            }
        }
    };
}

pub fn observed(self: *const Self, allocator: std.mem.Allocator) !Snapshot {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const owned = arena.allocator();
    const logical = try self.paths(temporary);
    const count = logical.len;
    const rows = try temporary.alloc(@TypeOf(self.registry.entries[0].?), count);
    var index: usize = 0;

    for (self.registry.entries) |row| {
        if (row) |value| {
            rows[index] = value;
            index += 1;
        }
    }

    const sorted = try source.observation_capture.executeValue(temporary, logical);
    const values = try owned.alloc(Snapshot.Row, count);
    const views = try owned.alloc(*const Snapshot.Row, count);
    const facts = try owned.alloc(Fact, count);

    for (sorted, values, views, facts) |row, *value, *view, *fact| {
        const path = try owned.dupe(u8, logical[@intCast(row)]);
        const entry = rows[@intCast(row)];

        fact.* = try retainFact(owned, path, entry.fact.*);
        value.* = .{ .path = path, .directory_entries = entry.directory_entries, .fact = fact, .verified = null };
        view.* = value;
    }

    const versions = if (self.retain_versions) try owned.alloc(observation_read.VersionFields, count) else null;

    return .{ .arena = arena, .entries = views, .values = values, .versions = versions, .consistent = self.registry.consistent };
}

pub fn takePublished(self: *Self) ?Snapshot {
    defer self.published = null;

    return self.published;
}

pub fn collectPaths(allocator: std.mem.Allocator, inputs: *const Self) !std.meta.Child(source.observation_output_paths.Output) {
    return (try source.observation_output_paths.executeIn(allocator, inputs.registry.entries)).*;
}

fn retainFact(allocator: std.mem.Allocator, path: []const u8, fact: Fact) !Fact {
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
