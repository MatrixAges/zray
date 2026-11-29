const std = @import("std");
const Inputs = @import("../inputs.zig");
const reader = @import("read.zig");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";
const Error = error{ObservationFailure};
const source = @import("cli_source");

const Target = struct {
    path: []const u8,
    value: ?*Inputs.Observation,
};

pub const Context = struct {
    inputs: *Inputs,
    slot: layouts.Slot = undefined,
    version_request: layouts.VersionRequest = undefined,
    reusable: layouts.Prior = undefined,
    failure: ?anyerror = null,
    fn get(handle: *const anyopaque) *Context {
        return @as(*const *Context, @ptrCast(@alignCast(handle))).*;
    }
    fn fail(self: *Context, err: anyerror) Error {
        self.failure = err;

        return error.ObservationFailure;
    }
};

pub const Addition = struct { entry: *Inputs.Observation, inserted: bool };

pub fn add(inputs: *Inputs, io: std.Io, path: []const u8, directory_entries: bool) !Addition {
    return addObservation(inputs, io, path, directory_entries, false);
}

pub fn preload(inputs: *Inputs, io: std.Io, path: []const u8) !void {
    _ = addObservation(inputs, io, path, false, true) catch |err| {
        if (err == error.OutOfMemory) return err;

        const entry = inputs.entries.getPtr(path) orelse return;

        entry.backend_preloaded = true;

        return;
    };
}

fn addObservation(inputs: *Inputs, io: std.Io, path: []const u8, directory_entries: bool, mark_preloaded: bool) !Addition {
    var context: Context = .{ .inputs = inputs };
    var arena = std.heap.ArenaAllocator.init(inputs.arena.child_allocator);
    var space: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&space, arena.allocator());

    defer arena.deinit();

    const allocator = scratch.allocator();
    var target = try lookup(inputs, path);
    const slot = try openRegistration(allocator, &context, target, directory_entries);

    const decision = try source.plan_observation_admission.executeIn(allocator, &.{
        .slot = slot,
        .directory_entries = directory_entries,
        .backend_input = false,
        .preload = mark_preloaded,
    }, io);

    if (decision.publication) |next| try publish(inputs, &target, next);

    return .{ .entry = target.value.?, .inserted = decision.admission == .New };
}

pub fn record(inputs: *Inputs, io: std.Io, path: []const u8, bytes: []const u8) !void {
    var target = try lookup(inputs, path);
    var arena = std.heap.ArenaAllocator.init(inputs.arena.child_allocator);
    var space: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&space, arena.allocator());

    defer arena.deinit();

    const allocator = scratch.allocator();
    var failure: u32 = 0;

    const physical = reader.physicalPath(io, allocator, target.path) catch |err| no_path: {
        failure = @intFromError(err);

        break :no_path null;
    };

    const existing = target.value;
    const prior = if (existing != null and existing.?.consumed) &existing.?.fact else null;

    const next = try source.record.executeIn(allocator, &.{
        .bytes = bytes,
        .physical_path = physical,
        .failure = failure,
        .backend_preloaded = existing != null and existing.?.backend_preloaded,
        .prior = prior,
    });

    try publish(inputs, &target, next);
}

fn lookup(inputs: *Inputs, path: []const u8) !Target {
    if (inputs.entries.getEntry(path)) |entry| {
        return .{ .path = entry.key_ptr.*, .value = entry.value_ptr };
    }

    const allocator = inputs.arena.allocator();
    const normalized = try std.fs.path.resolve(allocator, &.{ inputs.cwd, path });

    if (inputs.entries.getEntry(normalized)) |entry| {
        allocator.free(normalized);

        return .{ .path = entry.key_ptr.*, .value = entry.value_ptr };
    }

    return .{ .path = normalized, .value = null };
}

pub fn registrationSlot(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, request: *const layouts.RegistrationRequest) Error!?*const layouts.Slot {
    const self = Context.get(handle);

    if (request.backend) |operation| {
        switch (operation) {
            .Preload => preload(self.inputs, io, request.path) catch |err| return self.fail(err),
            .Expire => {
                const entries = &self.inputs.entries;

                if (entries.getPtr(request.path)) |entry| {
                    if (entry.backend_preloaded) _ = entries.remove(request.path);
                }
            },
        }

        return null;
    }

    if (request.publication) |next| {
        var target: Target = .{ .path = request.path, .value = self.inputs.entries.getPtr(request.path) };

        publish(self.inputs, &target, next) catch |err| return self.fail(err);

        return null;
    }

    const target = lookup(self.inputs, request.path) catch |err| return self.fail(err);

    return openRegistration(allocator, self, target, request.directory_entries orelse false) catch |err| self.fail(err);
}

fn openRegistration(allocator: std.mem.Allocator, self: *Context, target: Target, directory_entries: bool) !*const layouts.Slot {
    const value = target.value;
    const existing = value != null;

    self.slot = .{
        .path = target.path,
        .consumed = existing and value.?.consumed,
        .directory_entries = existing and value.?.directory_entries,
        .backend_preloaded = existing and value.?.backend_preloaded,
        .consistent = self.inputs.consistent,
        .prior = if (value) |entry| &entry.fact else null,
        .reusable = if (!existing and !directory_entries) try previous(self, allocator, target.path) else null,
    };

    return &self.slot;
}

fn previous(self: *Context, allocator: std.mem.Allocator, path: []const u8) !?*const layouts.Prior {
    const snapshot = self.inputs.previous orelse return null;
    const entry = (try snapshot.find(allocator, path)) orelse return null;
    const verified = entry.verified orelse return null;
    self.version_request = .{ .previous = verified, .physical_path = entry.fact.physical_path };
    self.reusable = .{ .request = &self.version_request, .fact = entry.fact };

    return &self.reusable;
}

fn publish(inputs: *Inputs, target: *Target, next: *const layouts.Publication) !void {
    if (next.failure) |failure| return reader.failure(failure);

    const fact = next.fact orelse {
        target.value.?.backend_preloaded = next.backend_preloaded;

        return;
    };

    const allocator = inputs.arena.allocator();
    const retained = try Inputs.retainFact(allocator, target.path, fact.*);
    const value = target.value orelse (try inputs.entries.getOrPut(allocator, target.path)).value_ptr;

    value.* = .{
        .fact = retained,
        .directory_entries = next.directory_entries,
        .consumed = next.consumed,
        .backend_preloaded = next.backend_preloaded,
    };

    target.value = value;
    inputs.consistent = inputs.consistent and next.consistent;

    if (retained.kind == .Failed) return reader.failure(retained.tag);
}

pub fn recordObservedFile(io: std.Io, handle: *const anyopaque, path: []const u8, content: []const u8) !void {
    try record(Context.get(handle).inputs, io, path, content);
}

pub fn validatePackageSource(io: std.Io, allocator: std.mem.Allocator, registration: ?*const anyopaque, path: []const u8, root: ?[]const u8) !void {
    const status = source.workspace_source.executeIn(allocator, &.{
        .registration = if (registration) |handle| @ptrCast(handle) else null,
        .path = path,
        .root = root,
    }, io) catch |err| return if (err == error.ObservationFailure) Context.get(registration.?).failure.? else err;

    switch (status) {
        .Valid => {},
        .Outside => return error.UndeclaredPackageSource,
        .Alias => return error.PackageSourceMustUsePhysicalPath,
        .Undeclared => return error.SourceBelongsToUndeclaredPackage,
    }
}

pub fn readTemplateFile(allocator: std.mem.Allocator, io: std.Io, registration: ?*const anyopaque, path: []const u8, scope_root: ?[]const u8) !?[]const u8 {
    const inputs = if (registration) |handle| Context.get(handle).inputs else null;

    if (inputs) |observed| try observed.add(io, path);

    if (scope_root != null) validatePackageSource(io, allocator, registration, path, scope_root) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    if (inputs) |observed| try observed.record(io, path, content);

    return content;
}
