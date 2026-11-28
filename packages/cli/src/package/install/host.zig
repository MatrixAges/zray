const std = @import("std");
const workspace = @import("../workspace.zig");
const Options = @import("../install.zig").Options;
const pkgs = @import("pkgs");
const Inputs = @import("watch_inputs").Inputs;
pub const maximum_bytes = 32 * 1024 * 1024;
pub const LoadedLock = struct { lock: pkgs.Lock, source: []const u8 };

const SessionLock = struct {
    lock: pkgs.Lock,
    source: ?[]const u8 = null,
};

pub const Error = error{InstallHostFailure};

pub const Context = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    options: Options,
    root: []const u8,
    cache: []const u8,
    members: []const workspace.Package,
    failure: *?anyerror,
    lock: ?SessionLock = null,
    pub fn init(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map, failure: *?anyerror) !Context {
        const root = try std.Io.Dir.cwd().realPathFileAlloc(io, std.fs.path.dirname(options.path) orelse ".", allocator);
        const discovered = try workspace.load(io, allocator, options.path);

        if (discovered.diagnostic != null) return error.InvalidWorkspace;

        const cache = try @import("toolchain_cache").root(allocator, environment);

        return .{
            .io = io,
            .allocator = allocator,
            .options = options,
            .root = root,
            .cache = cache,
            .members = discovered.packages,
            .failure = failure,
        };
    }

    pub fn get(handle: *const anyopaque) *Context {
        return @import("../../cli/sources/effects.zig").state(Context, handle);
    }

    pub fn fail(self: *const Context, err: anyerror) Error {
        self.failure.* = err;

        return error.InstallHostFailure;
    }
    pub fn physicalPath(self: *const Context, path: []const u8) ![]const u8 {
        return std.Io.Dir.cwd().realPathFileAlloc(self.io, path, self.allocator);
    }
};

pub fn currentWorkspaceMatches(handle: *const anyopaque) Error!bool {
    const self = Context.get(handle);
    const current = workspace.load(self.io, self.allocator, self.options.path) catch |err| return self.fail(err);

    return current.diagnostic == null and pkgs.workspace.manifest.matchesWorkspace(self.lock.?.lock, current.packages);
}

pub fn renderLock(handle: *const anyopaque) Error![]const u8 {
    const self = Context.get(handle);
    const input = self.lock.?;

    return input.source orelse (std.json.Stringify.valueAlloc(self.allocator, input.lock, .{ .whitespace = .indent_2 }) catch |err| return self.fail(err));
}

pub fn loadLock(io: std.Io, allocator: std.mem.Allocator, root: []const u8, inputs: ?*Inputs) !?LoadedLock {
    const path = try std.fs.path.join(allocator, &.{ root, "pkg.lock.json" });
    const source = (try readLockFile(io, allocator, path, inputs)) orelse return null;
    const parsed = try pkgs.Lock.parse(allocator, source);

    return .{ .lock = parsed.value, .source = source };
}

pub fn readLockFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, inputs: ?*Inputs) !?[]const u8 {
    if (inputs) |observed| try observed.add(io, path);

    const source = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(maximum_bytes)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    if (inputs) |observed| try observed.record(io, path, source);

    return source;
}
