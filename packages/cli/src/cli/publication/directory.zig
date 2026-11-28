const std = @import("std");
const watch = @import("watch_inputs");
const Inputs = watch.Inputs;
const Registration = watch.observation.registration.Context;
const abi = @import("publication_abi");
const effects = @import("effects.zig");
const ResourceEntry = abi.layouts.@"zig:publication_host".ResourceEntry;
const Kind = abi.native.@"zig:publication_host".ResourceKind;
const Resource = abi.native.@"zig:publication_host".ResourceEntry;
const Self = @This();

io: std.Io,
allocator: std.mem.Allocator,
failure: *effects.Failure,
source: []const u8,
opened: bool = false,
directory: std.Io.Dir = undefined,
walker: std.Io.Dir.Walker = undefined,
resource_view: ResourceEntry = undefined,
pub fn deinit(self: *Self) void {
    if (!self.opened) return;

    while (self.walker.inner.stack.items.len != 0) self.walker.leave(self.io);

    self.walker.deinit();
    self.directory.close(self.io);
}

pub fn relativePathFrom(allocator: std.mem.Allocator, base: []const u8, target: []const u8) std.mem.Allocator.Error![]const u8 {
    return std.fs.path.relativeAllocWindows(allocator, base, null, base, target);
}

pub fn copyPublishedFile(io: std.Io, source: []const u8, destination: []const u8) std.Io.Dir.CopyFileError!void {
    return std.Io.Dir.cwd().copyFile(source, .cwd(), destination, io, .{ .make_path = true });
}

pub fn listPublicationDirectory(allocator: std.mem.Allocator, io: std.Io, source: []const u8) ![]const Resource {
    const directory = try std.Io.Dir.cwd().openDir(io, source, .{ .iterate = true });

    defer directory.close(io);

    var walker = try directory.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var rows: std.ArrayList(Resource) = .empty;

    while (try nextWalkEntry(&walker, io)) |item| {
        const row = try allocator.create(ResourceEntry);

        row.* = .{ .kind = resourceKind(item.kind), .path = try allocator.dupe(u8, item.path) };

        try rows.append(allocator, row);
    }

    return rows.toOwnedSlice(allocator);
}

fn resourceKind(kind: std.Io.File.Kind) Kind {
    return switch (kind) {
        .file => .Regular,
        .directory => .Directory,
        .sym_link => .Symlink,
        else => .Other,
    };
}

pub fn openDirectory(handle: *const anyopaque, follow_symlinks: bool) effects.Error!void {
    const self = effects.state(Self, handle);

    self.directory = std.Io.Dir.cwd().openDir(self.io, self.source, .{ .iterate = true, .follow_symlinks = follow_symlinks }) catch |err| return self.failure.save(err);

    errdefer self.directory.close(self.io);

    self.walker = self.directory.walk(self.allocator) catch |err| return self.failure.save(err);
    self.opened = true;
}

fn nextWalkEntry(walker: *std.Io.Dir.Walker, io: std.Io) !?std.Io.Dir.Walker.Entry {
    // The macOS arm64 ReleaseSmall build can hoist the path-buffer pointer
    // across its initial allocation when the walker is inlined here.
    return @call(.never_inline, std.Io.Dir.Walker.next, .{ walker, io });
}

pub fn nextEntry(handle: *const anyopaque) effects.Error!*const ResourceEntry {
    const self = effects.state(Self, handle);
    const entry = nextWalkEntry(&self.walker, self.io) catch |err| return self.failure.save(err);

    self.resource_view = if (entry) |item|
        .{ .kind = resourceKind(item.kind), .path = item.path }

    else
        .{ .kind = .End, .path = "" };

    return &self.resource_view;
}

pub fn copyDirectoryFile(handle: *const anyopaque, relative: []const u8, target: []const u8) effects.Error!void {
    const self = effects.state(Self, handle);

    self.directory.copyFile(relative, .cwd(), target, self.io, .{ .make_path = true }) catch |err| return self.failure.save(err);
}

const rule = @import("cli_source").native_directory_files;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn files(io: std.Io, allocator: std.mem.Allocator, path: []const u8, inputs: ?*Inputs) ![]const []const u8 {
    var failure: effects.Failure = .{};
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var walk: Self = .{ .io = io, .allocator = arena.allocator(), .failure = &failure, .source = path };

    defer walk.deinit();

    var registration: Registration = if (inputs) |observed| .{ .inputs = observed } else undefined;
    const reference = &registration;
    const state = &walk;
    var discovered: StoreState = &.{ .paths = &.{} };
    var host: StoreHost = .{ .store_0 = &discovered };

    const outcome = rule.execute(&arena, &.{
        .walk = @ptrCast(&state),
        .root = path,
        .registration = if (inputs != null) @ptrCast(&reference) else null,
        .running = true,
    }, &host, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else failure.unwrap(err);

    if (!outcome.supported) return error.UnsupportedNativeResource;

    const result = try allocator.alloc([]const u8, outcome.paths.len);
    var initialized: usize = 0;

    errdefer {
        for (result[0..initialized]) |item| allocator.free(item);

        allocator.free(result);
    }

    for (outcome.paths, 0..) |item, index| {
        result[index] = try allocator.dupe(u8, item);
        initialized += 1;
    }

    return result;
}
