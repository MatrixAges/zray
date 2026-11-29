const std = @import("std");
const ast = @import("native_sources/references/ast.zig");
const rule = @import("cli_source").native_bundle;
const watch = @import("watch_inputs");
const Inputs = watch.Inputs;
const owned = @import("cli_source").native_bundle_output;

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

pub fn write(io: std.Io, allocator: std.mem.Allocator, directory: []const u8, project_root: []const u8, options: Options, inputs: ?*Inputs) !owned.Output {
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

        if (outcome.status != .ReadSource) break raw;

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

    return owned.executeIn(allocator, @import("zx").columns.pointer(owned.Input, result));
}
