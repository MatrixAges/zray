const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const project_loader = @import("project.zig");
const sources = @import("sources.zig");
const Libraries = @import("library/inputs.zig");
const Options = std.meta.Child(@import("cli_source").arguments.Output);

fn collectFiles(io: std.Io, allocator: std.mem.Allocator, options: Options, strict: bool, stderr: *std.Io.Writer) !?[]const []const u8 {
    const raw_inputs: []const []const u8 = if (options.inputs.len != 0) options.inputs else &.{options.input};
    const collected = try @import("cli_source").loop_copy_collect.executeIn(allocator, .{ .inputs = raw_inputs, .strict = strict }, io);

    if (collected.rejected_input) |bad| {
        try stderr.print("{s}: unsupported input for check; expected .zx or .rx source or directory\n", .{bad});
        try stderr.flush();

        return null;
    }

    return collected.files;
}

/// Executes `zxc check` across one or more `.zx`/`.rx` files or directories, running semantic checking
/// and emitting `warning[perf-loop-copy]` / `error[ownership-conflict]` diagnostics when enabled.
pub fn runCheck(io: std.Io, backing: std.mem.Allocator, options: Options, stderr: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const files = (try collectFiles(io, arena.allocator(), options, true, stderr)) orelse return false;

    if (files.len == 0) { try stderr.flush(); return false; }

    var all_ok = true;

    for (files) |file_path| { if (!try inspectFile(io, backing, file_path, options.project, options.warn_loop_copy, options.check_ownership, true, stderr)) all_ok = false; }
    try stderr.flush();

    return all_ok;
}

/// Emits `--warn-loop-copy` / `--check-ownership` diagnostics for all inputs processed by syntax linting.
pub fn reportForInputs(io: std.Io, backing: std.mem.Allocator, options: Options, stderr: *std.Io.Writer) !void {
    if (!options.warn_loop_copy and !options.check_ownership) return;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const files = (try collectFiles(io, arena.allocator(), options, false, stderr)).?;

    for (files) |file_path| _ = try inspectFile(io, backing, file_path, options.project, options.warn_loop_copy, options.check_ownership, false, stderr);
    try stderr.flush();
}

/// Emits `--warn-loop-copy` / `--check-ownership` diagnostics for a single source file after semantic checks succeed.
pub fn reportForSource(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, emit_loop_copy: bool, check_ownership: bool, stderr: *std.Io.Writer) !void {
    if (!std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".rx")) return;

    _ = try inspectFile(io, backing, path, project_path, emit_loop_copy, check_ownership, false, stderr);

    try stderr.flush();
}

fn inspectFile(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, emit_loop_copy: bool, check_ownership: bool, report_errors: bool, stderr: *std.Io.Writer) !bool {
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

    if (std.mem.endsWith(u8, path, ".zx") or std.mem.endsWith(u8, path, ".rx")) project_opts.entry = resolved_entry;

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

    if (!detected.has_rx) project_opts.compiled_libraries = libs.libraries.items;

    var analyzed = try compiler.analyzeProjectWithCache(allocator, detected.sources, project_opts, &parse_cache);

    defer analyzed.deinit();

    switch (analyzed.value) {
        .diagnostic => |issue| {
            if (report_errors) {
                const src = if (issue.source_index) |i| if (i < detected.sources.len) detected.sources[i] else null else null;

                try stderr.writeAll(try @import("cli_source").cli_diagnostic.executeIn(allocator, .{ .path = if (src) |s| s.path else path, .code = @tagName(issue.code), .message = issue.message, .position = null, .source = .{ .bytes = if (src) |s| s.original orelse s.source else entry_read.source, .offset = issue.span.start } }));
            }

            return false;
        },
        .ir => |program| {
            if (!emit_loop_copy and !check_ownership) return true;

            var exported_ids: std.ArrayList(zx.ir.FunctionId) = .empty;

            for (analyzed.public_functions) |item| if (item.id) |fn_id| try exported_ids.append(allocator, fn_id);

            if (emit_loop_copy) {
                const warnings = try compiler.loop_copy.analyze(allocator, backing, program, exported_ids.items);

                for (warnings) |warning| try compiler.loop_copy.formatWarning(stderr, path, entry_read.source, warning);
            }

            if (check_ownership) {
                const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, backing, program, exported_ids.items);

                for (conflicts) |conflict| try compiler.loop_copy.formatConflict(stderr, path, entry_read.source, conflict);

                return conflicts.len == 0;
            }

            return true;
        },
    }
}
