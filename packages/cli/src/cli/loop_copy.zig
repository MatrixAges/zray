const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const project_loader = @import("project.zig");
const sources = @import("sources.zig");
const Libraries = @import("library/inputs.zig");
const Options = std.meta.Child(@import("cli_source").arguments.Output);

const skipped_dirs = [_][]const u8{
    ".git",
    ".zig-cache",
    ".zxc",
    "zig-out",
    "node_modules",
    "docs",
};

/// Executes `zxc check` across one or more `.zx` files or directories, running semantic checking
/// and emitting `warning[perf-loop-copy]` diagnostics when `options.warn_loop_copy` is set.
pub fn runCheck(io: std.Io, backing: std.mem.Allocator, options: Options, stderr: *std.Io.Writer) !bool {
    const raw_inputs: []const []const u8 = if (options.inputs.len != 0) options.inputs else &.{options.input};
    const files = try collectZxFiles(io, backing, raw_inputs, true, stderr);

    defer {
        for (files) |path| backing.free(path);

        backing.free(files);
    }

    if (files.len == 0) {
        try stderr.flush();

        return false;
    }

    var all_ok = true;

    for (files) |file_path| {
        const ok = try inspectFile(io, backing, file_path, options.project, options.warn_loop_copy, true, stderr);

        if (!ok) all_ok = false;
    }

    try stderr.flush();

    return all_ok;
}

/// Emits `--warn-loop-copy` diagnostics for all `.zx` inputs processed by syntax linting.
pub fn reportForInputs(io: std.Io, backing: std.mem.Allocator, options: Options, stderr: *std.Io.Writer) !void {
    if (!options.warn_loop_copy) return;

    const raw_inputs: []const []const u8 = if (options.inputs.len != 0) options.inputs else &.{options.input};
    const files = try collectZxFiles(io, backing, raw_inputs, false, stderr);

    defer {
        for (files) |path| backing.free(path);

        backing.free(files);
    }

    for (files) |file_path| {
        _ = try inspectFile(io, backing, file_path, options.project, true, false, stderr);
    }

    try stderr.flush();
}

/// Emits `--warn-loop-copy` diagnostics for a single `.zx` source file after semantic checks succeed.
pub fn reportForSource(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, stderr: *std.Io.Writer) !void {
    if (!std.mem.endsWith(u8, path, ".zx")) return;

    _ = try inspectFile(io, backing, path, project_path, true, false, stderr);

    try stderr.flush();
}

fn inspectFile(
    io: std.Io,
    backing: std.mem.Allocator,
    path: []const u8,
    project_path: ?[]const u8,
    emit_loop_copy: bool,
    report_errors: bool,
    stderr: *std.Io.Writer,
) !bool {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();

    const loaded = project_loader.load(io, allocator, path, project_path) catch |err| {
        if (report_errors) try stderr.print("{s}: check failed ({s})\n", .{ path, @errorName(err) });

        return false;
    };

    if (loaded.diagnostic) |message| {
        if (report_errors) try stderr.print("{s}: {s}\n", .{ path, message });

        return false;
    }

    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const resolved_entry = try std.fs.path.resolve(allocator, &.{ cwd, path });
    var project_opts = loaded.project;

    if (std.mem.endsWith(u8, path, ".zx")) {
        project_opts.entry = resolved_entry;
    }

    const entry_read = sources.readText(io, allocator, project_opts.entry, null) catch |err| {
        if (report_errors) try stderr.print("{s}: read failed ({s})\n", .{ path, @errorName(err) });

        return false;
    };

    var parse_cache = compiler.project.ParseCache{ .allocator = allocator };

    defer parse_cache.deinit();

    var libs: Libraries = .{ .allocator = allocator };

    defer libs.deinit();

    const detected = sources.readDetectingRx(io, allocator, entry_read.source, project_opts, &parse_cache, null, &libs) catch |err| {
        if (report_errors) try stderr.print("{s}: import resolution failed ({s})\n", .{ path, @errorName(err) });

        return false;
    };

    if (!detected.has_rx) {
        project_opts.compiled_libraries = libs.libraries.items;
    }

    var analyzed = try compiler.analyzeProjectWithCache(allocator, detected.sources, project_opts, &parse_cache);

    defer analyzed.deinit();

    switch (analyzed.value) {
        .diagnostic => |issue| {
            if (report_errors) {
                const src_info = if (issue.source_index) |idx| if (idx < detected.sources.len) detected.sources[idx] else null else null;
                const diag_path = if (src_info) |s| s.path else path;
                const diag_text = if (src_info) |s| s.original orelse s.source else entry_read.source;
                const offset: usize = @min(@as(usize, @intCast(issue.span.start)), diag_text.len);
                const loc = zx.source.locate(diag_text, offset);

                try stderr.print("{s}:{d}:{d}: {t}: {s}\n", .{ diag_path, loc.line, loc.column, issue.code, issue.message });
            }

            return false;
        },
        .ir => |program| {
            if (!emit_loop_copy) return true;

            var exported_ids: std.ArrayList(zx.ir.FunctionId) = .empty;

            for (analyzed.public_functions) |item| {
                if (item.id) |fn_id| try exported_ids.append(allocator, fn_id);
            }

            const warnings = try compiler.loop_copy.analyze(allocator, backing, program, exported_ids.items);

            for (warnings) |warning| {
                try compiler.loop_copy.formatWarning(stderr, path, entry_read.source, warning);
            }

            return true;
        },
    }
}

fn collectZxFiles(
    io: std.Io,
    allocator: std.mem.Allocator,
    inputs: []const []const u8,
    strict: bool,
    stderr: *std.Io.Writer,
) ![]const []u8 {
    var files: std.ArrayList([]u8) = .empty;

    errdefer {
        for (files.items) |path| allocator.free(path);

        files.deinit(allocator);
    }

    for (inputs) |input| {
        if (isDirectory(io, input)) {
            try walkDirectory(io, allocator, input, &files);
        } else if (std.mem.endsWith(u8, input, ".zx")) {
            try files.append(allocator, try allocator.dupe(u8, input));
        } else if (strict) {
            try stderr.print("{s}: unsupported input for check; expected .zx source or directory\n", .{input});

            return try allocator.alloc([]u8, 0);
        }
    }

    std.mem.sort([]u8, files.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);

    return files.toOwnedSlice(allocator);
}

fn walkDirectory(io: std.Io, allocator: std.mem.Allocator, dir_path: []const u8, out: *std.ArrayList([]u8)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;

    defer dir.close(io);

    var subdirs: std.ArrayList([]u8) = .empty;

    defer {
        for (subdirs.items) |sub| allocator.free(sub);

        subdirs.deinit(allocator);
    }

    var it = dir.iterate();

    while (try it.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (isSkippedDir(entry.name)) continue;
            try subdirs.append(allocator, try joinPath(allocator, dir_path, entry.name));
        } else if (entry.kind == .file or entry.kind == .sym_link) {
            if (!std.mem.endsWith(u8, entry.name, ".zx")) continue;
            try out.append(allocator, try joinPath(allocator, dir_path, entry.name));
        }
    }

    for (subdirs.items) |sub| {
        try walkDirectory(io, allocator, sub, out);
    }
}

fn isDirectory(io: std.Io, path: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch return false;

    return stat.kind == .directory;
}

fn isSkippedDir(name: []const u8) bool {
    for (skipped_dirs) |skip| {
        if (std.mem.eql(u8, name, skip)) return true;
    }

    return false;
}

fn joinPath(allocator: std.mem.Allocator, base: []const u8, name: []const u8) ![]u8 {
    if (std.mem.eql(u8, base, ".")) return allocator.dupe(u8, name);

    return std.fs.path.join(allocator, &.{ base, name });
}
