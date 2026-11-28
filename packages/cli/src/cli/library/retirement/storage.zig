const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const output = @import("../../watch/output.zig");
const source = @import("cli_source");
const rule = source.library_retirement_plan;
const constants = source.library_publication_constants.@"zx.constants";
const memory = @import("zx").memory;
const history = .{ .paths = "path", .digests = "sha256" };
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

const Inventory = struct {
    format_version: u32,
    bundled_files: []const File = &.{},
    managed_files: ?[]const File = null,
    const File = struct { path: []const u8, sha256: []const u8 };
};

pub fn retired(io: std.Io, allocator: std.mem.Allocator, backing: std.mem.Allocator, directory: []const u8, current: []const []const u8, inputs: *Inputs) ![]const []const u8 {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const scratch = arena.allocator();
    const inventory_path = try source.library_inventory_source.executeIn(scratch, directory);

    const bytes = std.Io.Dir.cwd().readFileAlloc(io, inventory_path, backing, .limited(constants.inventory_limit)) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };

    defer backing.free(bytes);

    const previous = try std.json.parseFromSliceLeaky(Inventory, scratch, bytes, .{ .ignore_unknown_fields = true });

    if (!try source.library_inventory_version.executeIn(scratch, previous.format_version)) return error.InvalidLibraryInventory;

    const physical_root = try std.Io.Dir.cwd().realPathFileAlloc(io, directory, scratch);
    const managed = previous.managed_files;
    const borrowed = memory.borrowReadFields(history, managed orelse previous.bundled_files);
    const observed = try output.collectPaths(scratch, inputs);
    var kept: StoreState = &.{ .paths = &.{} };
    var host: StoreHost = .{ .store_0 = &kept };

    const raw = try rule.execute(&arena, &.{
        .directory = directory,
        .physical_root = physical_root,
        .managed = current,
        .observed = &.{
            .cwd = inputs.cwd,
            .logical = observed.logical,
            .physical = observed.physical,
        },
        .previous = &.{
            .paths = @ptrCast(borrowed.column("paths")),
            .digests = @ptrCast(borrowed.column("digests")),
            .count = borrowed.count,
            .native_only = managed == null,
        },
        .separator = std.fs.path.sep,
    }, &host, io);

    const status = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    switch (status) {
        .Ready => {},
        .InvalidInventory => return error.InvalidLibraryInventory,
        .Modified => return error.LibraryResourceModified,
        .OutsideOutput => return error.LibraryResourceOutsideOutput,
        .Overlap => return error.OutputOverlapsInput,
        .MissingParent => return error.FileNotFound,
    }

    const paths = try allocator.alloc([]const u8, kept.paths.len);
    var copied: usize = 0;

    errdefer {
        for (paths[0..copied]) |path| allocator.free(path);

        allocator.free(paths);
    }

    for (kept.paths, 0..) |path, index| {
        paths[index] = try allocator.dupe(u8, path);
        copied += 1;
    }

    return paths;
}

pub fn digestPublishedFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = @import("builtin").os.tag != .windows });

    defer file.close(io);

    const hash = try @import("watch_inputs").observation.read.digestFile(io, file);
    const hex = std.fmt.bytesToHex(hash, .lower);

    return allocator.dupe(u8, &hex);
}
