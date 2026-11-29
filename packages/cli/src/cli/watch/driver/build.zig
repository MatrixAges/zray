const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("../../compilation/state.zig");
const storage = @import("storage.zig");
const State = storage.State;
const Error = storage.Error;
const CompilationTurn = @import("cli_abi").layouts.@"zig:watch_host".CompilationTurn;
const ObservedEntryLayout = @import("cli_abi").layouts.@"zig:watch_host".ObservedEntry;
const ObservedEntry = @import("cli_abi").native.@"zig:watch_host".ObservedEntry;

fn begin(self: *State, cache: bool, previous: ?storage.SnapshotSlot, backend_paths: []const []const u8) Error!void {
    const inputs = Inputs.init(self.io, self.allocator) catch |err| return self.fail(err);
    self.turn = .{ .arena = .init(self.allocator), .next_backend = .init(self.allocator), .inputs = inputs };

    const turn = &self.turn.?;
    const temporary = turn.arena.allocator();

    turn.inputs.retain_versions = cache;

    if (previous) |slot| if (self.snapshotSlot(slot).*) |*snapshot| {
        turn.inputs.previous = snapshot;
    };

    turn.attempt = .{
        .inputs = &turn.inputs,
        .previous_backend = backend_paths,
        .backend_owner = &turn.next_backend,
        .parse_cache = if (cache) &self.parse_cache else null,
    };

    turn.diagnostics = .init(temporary);
}

pub fn compileTurn(allocator: std.mem.Allocator, handle: *const anyopaque, cache: bool, previous: ?storage.SnapshotSlot, backend_paths: []const []const u8) (Error || std.mem.Allocator.Error)!*const CompilationTurn {
    const self = State.get(handle);
    const compilation = try allocator.create(CompilationTurn);

    try begin(self, cache, previous, backend_paths);

    const turn = &self.turn.?;

    const status = compiler.run(.{
        .io = self.io,
        .allocator = turn.arena.allocator(),
        .backing = self.allocator,
        .options = self.options,
        .environment = self.environment,
        .stdout = self.stdout,
        .stderr = &turn.diagnostics.writer,
        .watch = &turn.attempt,
    }) catch |err| failed: {
        if (err == error.OutOfMemory or err == error.Canceled) return self.fail(err);

        turn.diagnostics.writer.print("{s}: {s}\n", .{ self.options.input, @errorName(err) }) catch |failure| return self.fail(failure);

        break :failed .failed;
    };

    refreshParseCache(turn);

    compilation.* = .{
        .status = switch (status) {
            .success => .Success,
            .failed => .Failed,
            .retry => .Retry,
            .backend_failed => .BackendFailed,
        },
        .diagnostic = turn.diagnostics.written(),
        .backend_paths = adoptBackend(self, turn),
        .has_published_snapshot = turn.inputs.published != null,
    };

    return compilation;
}

fn refreshParseCache(turn: *storage.Turn) void {
    if (turn.attempt.parse_cache) |cache| {
        cache.release();
        cache.retainPaths(&turn.inputs.entries);
    }
}

fn adoptBackend(self: *State, turn: *storage.Turn) ?[]const []const u8 {
    const paths = turn.attempt.backend_paths orelse return null;

    self.backend_arena.deinit();

    self.backend_arena = turn.next_backend;
    turn.next_backend = .init(self.allocator);

    return paths;
}

fn observeEntries(snapshot: *@import("watch_inputs").Snapshot) ![]const ObservedEntry {
    const allocator = snapshot.arena.allocator();
    const values = try allocator.alloc(ObservedEntryLayout, snapshot.entries.len);
    const ptrs = try allocator.alloc(ObservedEntry, snapshot.entries.len);

    for (snapshot.entries, values, ptrs) |entry, *value, *ptr| {
        value.* = .{
            .path = entry.path,
            .directory = entry.directory_entries,
        };

        ptr.* = value;
    }

    return ptrs;
}

pub fn reobservePath(handle: *const anyopaque, path: []const u8, directory: bool) Error!void {
    const self = State.get(handle);
    const inputs = &self.turn.?.inputs;

    (if (directory) inputs.addDirectory(self.io, path) else inputs.add(self.io, path)) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return self.fail(err);
    };
}

pub fn captureSnapshot(handle: *const anyopaque, slot: storage.SnapshotSlot, published: bool) Error![]const ObservedEntry {
    const self = State.get(handle);
    const inputs = &self.turn.?.inputs;
    var next = if (published) inputs.takePublished().? else inputs.observed(self.allocator) catch |err| return self.fail(err);

    next.prepareVersions() catch |err| {
        next.deinit();

        return self.fail(err);
    };

    self.replaceSnapshot(slot, next);

    if (slot == .Failure) return &.{};

    self.replaceSnapshot(.Failure, null);

    return observeEntries(&self.last_success.?) catch |err| self.fail(err);
}

pub fn releaseTurn(handle: *const anyopaque) void {
    const self = State.get(handle);

    self.turn.?.deinit();

    self.turn = null;
}
