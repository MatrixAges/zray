const std = @import("std");
const ast = @import("native_sources/references/ast.zig");
const rule = @import("cli_source").native_bundle;
const watch = @import("watch_inputs");
const Inputs = watch.Inputs;
pub const File = struct { path: []const u8, kind: Kind, sha256: []const u8, referenced_from: ?[]const u8 };
pub const Include = struct { source: []const u8, destination: []const u8 };
const Kind = enum { zig, asset };

pub const Options = struct {
    name: []const u8,
    path: ?[]const u8,
    header: ?[]const u8,
    bundle_files: []const []const u8,
    include_paths: []const []const u8,
};

fn initEmptyStore(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "paths")) {
        return .{ .paths = &.{}, .sources = &.{}, .from_present = &.{}, .from_paths = &.{} };
    }

    return .{
        .relative_paths = &.{},
        .is_asset = &.{},
        .parsed = &.{},
        .contents = &.{},
        .from_present = &.{},
        .from_paths = &.{},
    };
}

pub const Result = struct {
    entry: ?[]const u8,
    include_paths: []const []const u8,
    include_relocations: []const Include,
    files: []const File,
    dynamic_resources: bool,
    c_imports: bool,
};

pub fn write(io: std.Io, allocator: std.mem.Allocator, directory: []const u8, project_root: []const u8, options: Options, inputs: ?*Inputs) !Result {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const execution = Inputs.executionAllocator(inputs, arena.allocator());
    var host = try Inputs.StoreHost(rule, initEmptyStore).init(execution, inputs);
    const Input = std.meta.Child(rule.Input);
    const Step = std.meta.Child(std.meta.Child(@FieldType(Input, "continuation")));
    const LoadedItem = std.meta.Child(std.meta.Child(@FieldType(Step, "loaded")));
    var continuation: Step = undefined;
    var loaded: LoadedItem = undefined;

    var input: Input = .{
        .continuation = null,
        .registration = if (inputs != null) &observation else null,
        .directory = directory,
        .project_root = project_root,
        .name = options.name,
        .entry_path = options.path,
        .bundle_files = options.bundle_files,
        .header = options.header != null,
        .header_absolute = if (options.header) |header| std.fs.path.isAbsolute(header) else false,
        .include_paths = options.include_paths,
        .separator = std.fs.path.sep,
        .windows = @import("builtin").os.tag == .windows,
    };

    const result = while (true) {
        const raw = try rule.executeIn(execution, &input, &host, io);
        const outcome = raw.*;

        if (outcome.status != .ReadSource) break outcome;

        continuation = outcome.continuation.?.*;
        const pending = continuation.request.?;
        const temporary = arena.allocator();
        const content = pending.cached orelse try std.Io.Dir.cwd().readFileAllocOptions(io, pending.item.path, temporary, .unlimited, .of(u8), 0);
        var parse_failed = false;

        const builtins = if (pending.action == .ReadAsset) &.{} else ast.scanBuiltins(temporary, content) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidNativeSource => invalid: {
                parse_failed = true;

                break :invalid &.{};
            },
        };

        loaded = .{ .request = pending, .content = content, .builtins = builtins, .parse_failed = parse_failed };
        continuation.loaded = &loaded;
        input.continuation = &continuation;
    };

    switch (result.status) {
        .Published => {},
        .ReadSource => unreachable,
        .AbsoluteHeader => return error.AbsoluteNativeHeaderCannotBeBundled,
        .OutputOverlap => return error.NativeBundleContainsOutput,
        .MissingBundle => return error.NativeBundleRequiresFiles,
        .IncompleteInclude => return error.IncompleteNativeIncludeBundle,
        .InvalidResource => return switch (result.issue.?) {
            .InvalidPath => error.InvalidNativeResourcePath,
            .OutsideModule => error.NativeResourceOutsideModule,
            .InvalidSource => error.InvalidNativeSource,
            .InvalidImport => error.InvalidNativeImport,
            .InvalidLiteral => error.InvalidLiteral,
            .UnsupportedResource => error.UnsupportedNativeResource,
        },
    }

    const files = try allocator.alloc(File, result.files.len);

    for (result.files, files) |entry, *file| {
        file.* = .{
            .path = try allocator.dupe(u8, entry.path),
            .kind = if (entry.asset) .asset else .zig,
            .sha256 = try allocator.dupe(u8, entry.sha256),
            .referenced_from = if (entry.referenced_from) |path| try allocator.dupe(u8, path) else null,
        };
    }

    const layout = result.includes.?;
    const include_paths = try allocator.alloc([]const u8, layout.paths.len);

    for (layout.paths, include_paths) |path, *owned| owned.* = try allocator.dupe(u8, path);

    const relocations = try allocator.alloc(Include, layout.relocations.len);

    for (layout.relocations, relocations) |row, *owned| {
        owned.* = .{
            .source = try allocator.dupe(u8, row.source),
            .destination = include_paths[@intCast(row.index)],
        };
    }

    return .{
        .entry = if (result.entry) |entry| try allocator.dupe(u8, entry) else null,
        .include_paths = include_paths,
        .include_relocations = relocations,
        .files = files,
        .dynamic_resources = result.dynamic_resources,
        .c_imports = result.c_imports,
    };
}
