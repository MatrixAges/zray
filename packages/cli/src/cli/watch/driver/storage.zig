const std = @import("std");
const Options = @import("../../compilation/state.zig").Options;
const Inputs = @import("watch_inputs").Inputs;
const Snapshot = @import("watch_inputs").Snapshot;
const Backend = if (@import("builtin").os.tag == .windows) @import("../process/windows.zig") else @import("../process/posix.zig");
const compiler = @import("compiler");
const ParseCache = compiler.project.ParseCache;
const SemanticCache = compiler.project.SemanticCache;
const GenerationCache = compiler.zig.GenerationCache;
const EventWatcher = @import("../events.zig").EventWatcher;
const abi = @import("cli_abi");
pub const SnapshotSlot = abi.native.@"zig:watch_host".SnapshotSlot;
const compiler_command = @import("../../compilation/state.zig");
const source = @import("cli_source");
const RuleInput = std.meta.Child(source.run.Input);
const Response = std.meta.Child(@FieldType(RuleInput, "response"));
const CompilationTurn = std.meta.Child(std.meta.Child(@FieldType(Response, "compilation")));
const ObservedEntry = std.meta.Elem(std.meta.Child(@FieldType(Response, "observed")));

const Application = struct {
    active: ?struct { path: []const u8, process: Backend } = null,
    pending: ?struct { path: []const u8, argv: []const []const u8 } = null,
};

pub const Attempt = struct {
    inputs: *Inputs,
    previous_backend: []const []const u8,
    backend_owner: *std.heap.ArenaAllocator,
    parse_cache: ?*ParseCache,
    semantic_cache: ?*SemanticCache = null,
    generation_cache: ?*?GenerationCache = null,
    backend_paths: ?[]const []const u8 = null,
};

pub const Turn = struct {
    arena: std.heap.ArenaAllocator,
    inputs: Inputs,
    next_backend: std.heap.ArenaAllocator,
    attempt: Attempt = undefined,
    diagnostics: std.Io.Writer.Allocating = undefined,
    pub fn deinit(self: *Turn) void {
        self.inputs.deinit();
        self.next_backend.deinit();
        self.arena.deinit();
    }
};

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    options: Options,
    environment: *const std.process.Environ.Map,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    application: Application = .{},
    backend_arena: std.heap.ArenaAllocator,
    diagnostic_arena: std.heap.ArenaAllocator,
    semantic_cache: SemanticCache,
    generation_cache: ?GenerationCache = null,
    watcher: EventWatcher,
    last_success: ?Snapshot = null,
    last_failure: ?Snapshot = null,
    turn: ?Turn = null,
    pub fn init(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map, stdout: *std.Io.Writer, stderr: *std.Io.Writer) State {
        var semantic = SemanticCache.init(allocator);

        semantic.parse_cache.keeps_replaced = true;

        return .{
            .io = io,
            .allocator = allocator,
            .options = options,
            .environment = environment,
            .stdout = stdout,
            .stderr = stderr,
            .backend_arena = .init(allocator),
            .diagnostic_arena = .init(allocator),
            .semantic_cache = semantic,
            .watcher = EventWatcher.init(allocator),
        };
    }

    pub fn deinit(self: *State) void {
        if (self.turn) |*turn| turn.deinit();

        self.watcher.deinit();
        self.diagnostic_arena.deinit();

        if (self.generation_cache) |*gc| gc.deinit();

        self.semantic_cache.deinit();
        self.backend_arena.deinit();
        self.replaceSnapshot(.Failure, null);
        self.replaceSnapshot(.Success, null);
        discardPending(self);

        _ = stop(self) catch null;
    }
    pub fn waitForChange(self: *State, timeout_ms: i64) !void {
        try self.watcher.wait(self.io, timeout_ms);
    }

    pub fn replaceSnapshot(self: *State, slot: SnapshotSlot, next: ?Snapshot) void {
        const target = self.snapshotSlot(slot);

        if (target.*) |*previous| previous.deinit();

        target.* = next;
    }

    pub fn snapshotSlot(self: *State, slot: SnapshotSlot) *?Snapshot {
        return switch (slot) {
            .Success => &self.last_success,
            .Failure => &self.last_failure,
        };
    }
};

pub fn flush(self: *State) !void {
    try self.stderr.flush();
    try self.stdout.flush();
}

pub fn writeWatchMessage(self: *State, message: []const u8, flush_now: bool, key: ?[]const u8) !?[]const u8 {
    const owned = if (key) |value| retained: {
        _ = self.diagnostic_arena.reset(.retain_capacity);

        break :retained try self.diagnostic_arena.allocator().dupe(u8, value);
    } else null;

    try self.stderr.writeAll(message);
    if (flush_now) try self.stderr.flush();

    return owned;
}

fn begin(self: *State, cache: bool, previous: ?SnapshotSlot, backend_paths: []const []const u8) !void {
    const inputs = try Inputs.init(self.io, self.allocator);
    self.turn = .{ .arena = .init(self.allocator), .next_backend = .init(self.allocator), .inputs = inputs };

    const turn = &self.turn.?;
    const temporary = turn.arena.allocator();

    turn.inputs.retain_versions = cache;

    if (previous) |slot| if (self.snapshotSlot(slot).*) |*snapshot| {
        turn.inputs.previous = snapshot;
    };

    if (cache) {
        self.semantic_cache.analyzed = 0;
        self.semantic_cache.reused = 0;
        self.semantic_cache.uncacheable = 0;
        self.semantic_cache.native.analyzed = 0;
        self.semantic_cache.native.reused = 0;

        if (self.generation_cache) |*gc| {
            gc.generated = 0;
            gc.reused = 0;
            gc.loaded = 0;
            gc.written = 0;
            gc.discarded = 0;
            gc.io_errors = 0;
            gc.last_io_error = null;
        }
    }

    turn.attempt = .{
        .inputs = &turn.inputs,
        .previous_backend = backend_paths,
        .backend_owner = &turn.next_backend,
        .parse_cache = if (cache) &self.semantic_cache.parse_cache else null,
        .semantic_cache = if (cache) &self.semantic_cache else null,
        .generation_cache = if (cache) &self.generation_cache else null,
    };

    turn.diagnostics = .init(temporary);
}

pub fn compileTurn(allocator: std.mem.Allocator, self: *State, cache: bool, previous: ?SnapshotSlot, backend_paths: []const []const u8) !*const CompilationTurn {
    const compilation = try allocator.create(CompilationTurn);

    try begin(self, cache, previous, backend_paths);

    const turn = &self.turn.?;
    var failure: ?[]const u8 = null;

    const status = compiler_command.run(.{
        .io = self.io,
        .allocator = turn.arena.allocator(),
        .backing = self.allocator,
        .options = self.options,
        .environment = self.environment,
        .stdout = self.stdout,
        .stderr = &turn.diagnostics.writer,
        .watch = &turn.attempt,
    }) catch |err| failed: {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        failure = @errorName(err);

        break :failed .failed;
    };

    if (turn.attempt.parse_cache) |parsed| {
        parsed.release();
        parsed.retainPaths(&turn.inputs);
    }

    compilation.* = .{
        .status = status,
        .diagnostic = turn.diagnostics.written(),
        .failure = failure,
        .backend_paths = adoptBackend(self, turn),
        .has_published_snapshot = turn.inputs.published != null,
    };

    return compilation;
}

fn adoptBackend(self: *State, turn: *Turn) ?[]const []const u8 {
    const paths = turn.attempt.backend_paths orelse return null;

    self.backend_arena.deinit();

    self.backend_arena = turn.next_backend;
    turn.next_backend = .init(self.allocator);

    return paths;
}

pub fn reobservePath(self: *State, path: []const u8, directory: bool) !void {
    const inputs = &self.turn.?.inputs;
    const result = if (directory) inputs.addDirectory(self.io, path) else inputs.add(self.io, path);

    result catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        return;
    };
}

pub fn captureSnapshot(self: *State, slot: SnapshotSlot, published: bool) ![]const ObservedEntry {
    const inputs = &self.turn.?.inputs;
    var next = if (published) inputs.takePublished().? else try inputs.observed(self.allocator);

    next.prepareVersions() catch |err| {
        next.deinit();

        return err;
    };

    self.replaceSnapshot(slot, next);

    if (slot == .Failure) {
        self.watcher.syncFromSnapshots(self.last_success, self.last_failure);

        return &.{};
    }

    self.replaceSnapshot(.Failure, null);
    self.watcher.syncFromSnapshots(self.last_success, self.last_failure);

    const snapshot = &self.last_success.?;

    return source.watch_snapshot_paths.executeIn(snapshot.arena.allocator(), snapshot.entries);
}

pub fn releaseTurn(self: *State) void {
    self.turn.?.deinit();

    self.turn = null;
}

pub fn prepareApplication(self: *State, launch_path: []const u8, argv: []const []const u8) !?[]const u8 {
    const path = try self.allocator.dupe(u8, launch_path);

    std.Io.Dir.cwd().copyFile(self.options.output.?, .cwd(), path, self.io, .{ .replace = false }) catch |err| {
        self.allocator.free(path);

        return recoverStart(self, err);
    };

    self.application.pending = .{ .path = path, .argv = argv };

    return null;
}

pub fn startApplication(self: *State) !?[]const u8 {
    const launch = self.application.pending.?;
    const child = Backend.start(self.io, launch.argv, self.environment) catch |err| return recoverStart(self, err);

    self.application.active = .{ .path = launch.path, .process = child };
    self.application.pending = null;

    return null;
}

pub fn applicationFinished(self: *State) !bool {
    const running = if (self.application.active) |*application| application else return false;

    return running.process.finished();
}

pub fn stopApplication(allocator: std.mem.Allocator, self: *State, report_exit: bool) !?[]const u8 {
    const term = stop(self) catch |err| {
        if (report_exit) return err;

        return recoverStart(self, err);
    };

    if (!report_exit or term == null) return null;

    return try std.fmt.allocPrint(allocator, "{f}", .{term.?});
}

fn stop(self: *State) !?std.process.Child.Term {
    const running = if (self.application.active) |*application| application else return null;
    const protection = self.io.swapCancelProtection(.blocked);
    defer _ = self.io.swapCancelProtection(protection);
    const path = running.path;
    const termination = try running.process.stop(self.io);

    self.application.active = null;

    try removeCopy(self, path);

    return termination;
}

fn recoverStart(self: *State, err: anyerror) !?[]const u8 {
    discardPending(self);

    if (err == error.OutOfMemory or err == error.Canceled) return err;

    return @errorName(err);
}

fn discardPending(self: *State) void {
    const launch = self.application.pending orelse return;
    const protection = self.io.swapCancelProtection(.blocked);
    defer _ = self.io.swapCancelProtection(protection);

    self.application.pending = null;

    removeCopy(self, launch.path) catch {};
}

fn removeCopy(self: *State, path: []const u8) !void {
    defer self.allocator.free(path);

    std.Io.Dir.cwd().deleteFile(self.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}
