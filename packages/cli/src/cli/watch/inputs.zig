const std = @import("std");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";
const observation_read = @import("observation/read.zig");
const source = @import("cli_source");
const Self = @This();
pub const Inputs = Self;

pub const observation = struct {
    pub const read = observation_read;
};

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{observation_read}).resolve;
const Registry = std.meta.Child(@FieldType(source.add.zx_pending, "store_0"));
const RegistryValue = @import("zx").facade.DerefOne(Registry);

const empty_registry_value: RegistryValue = .{
    .observation_index = .{ .keys = &.{}, .values = &.{}, .buckets = &.{} },
    .entries = &.{},
    .consistent = true,
};

const empty_registry: Registry = if (@typeInfo(Registry) == .pointer) &empty_registry_value else empty_registry_value;

arena: std.heap.ArenaAllocator,
cwd: []const u8,
registry: Registry = empty_registry,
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

    _ = try source.add.executeIn(allocator, .{
        .registration = self.context(),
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

    try entry.executeIn(allocator, .{
        .registration = self.context(),
        .path = path,
        .bytes = bytes,
    }, &host, io);
}

pub fn contains(self: *const Self, path: []const u8) bool {
    return source.registered_observation_contains.executeIn(.failing, .{
        .observation_index = self.registry.observation_index,
        .entries = self.registry.entries,
        .path = path,
    }) catch unreachable;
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

                    slot.* = if (comptime State == Registry) empty_registry else blk: {
                        const value = comptime initial(@import("zx").facade.DerefOne(State));

                        break :blk if (comptime @typeInfo(State) == .pointer) &value else value;
                    };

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

    const owned = arena.allocator();
    const ordered = try source.observation_capture.executeValue(scratch.allocator(), self.registry.entries);
    const rows = try source.retain_observation_capture.executeIn(owned, .{ .entries = ordered.entries, .order = ordered.order });
    const count = rows.len;
    const values = try owned.dupe(Snapshot.Row, rows);
    const versions = if (self.retain_versions) try owned.alloc(observation_read.VersionFields, count) else null;

    return .{ .arena = arena, .entries = values, .values = values, .versions = versions, .consistent = self.registry.consistent };
}

pub fn retainPublished(self: *Self, snapshot: *Snapshot, updates: anytype) void {
    std.debug.assert(self.published == null);
    snapshot.applyUpdates(updates);

    self.published = snapshot.*;
}

pub fn takePublished(self: *Self) ?Snapshot {
    defer self.published = null;

    return self.published;
}

pub fn collectPaths(allocator: std.mem.Allocator, inputs: *const Self) !source.observation_output_paths.Output {
    return source.observation_output_paths.executeIn(allocator, inputs.registry.entries);
}

pub const Snapshot = struct {
    const rule = @import("cli_source").scan;
    const Request = rule.Input;
    pub const Row = std.meta.Elem(@FieldType(Request, "rows"));

    arena: std.heap.ArenaAllocator,
    entries: []const Row,
    values: []Row,
    versions: ?[]observation_read.VersionFields = null,
    consistent: bool,
    pub fn deinit(self: *Snapshot) void {
        self.arena.deinit();

        self.* = undefined;
    }
    pub fn find(self: Snapshot, allocator: std.mem.Allocator, path: []const u8) !?Row {
        return @import("cli_source").snapshot_index.executeIn(allocator, .{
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

                break :verified versions[index].view;
            } else null;
        }
    }
};
