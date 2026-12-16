const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const zx = @import("zx");
const project_loader = @import("project.zig");
const shortcuts = @import("shortcuts.zig");
const sources = @import("sources.zig");
const Libraries = @import("library/inputs.zig");
const cli_source = @import("cli_source");
const Arguments = @typeInfo(@TypeOf(cli_source.cli_exports.arguments)).@"fn".return_type.?;
const Options = std.meta.Child(@FieldType(@typeInfo(Arguments).error_union.payload, "options"));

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

    if (files.len == 0) {
        try stderr.flush();

        return false;
    }

    var all_ok = true;

    for (files) |file_path| {
        if (!try inspectFile(io, backing, file_path, options.project, options.warn_loop_copy, options.warn_shortcuts, false, options.warn_redundant_widen, true, options.report_unreferenced, options.fail_on_findings, true, true, stderr)) all_ok = false;
    }

    try stderr.flush();

    return all_ok;
}

/// Emits `--warn-loop-copy` / `--warn-redundant-widen` / `--check-ownership` diagnostics for all inputs processed by syntax linting.
pub fn reportForInputs(io: std.Io, backing: std.mem.Allocator, options: Options, stderr: *std.Io.Writer) !void {
    if (!options.warn_loop_copy and !options.warn_redundant_widen and !options.check_ownership) return;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const files = (try collectFiles(io, arena.allocator(), options, false, stderr)).?;

    for (files) |file_path| _ = try inspectFile(io, backing, file_path, options.project, options.warn_loop_copy, false, false, options.warn_redundant_widen, false, false, false, options.check_ownership, false, stderr);
    try stderr.flush();
}

/// Emits `--warn-loop-copy` / `--warn-shortcuts` / `--warn-redundant-widen` / `--check-ownership` diagnostics for a single source file after semantic checks succeed.
pub fn reportForSource(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, emit_loop_copy: bool, emit_shortcuts: bool, fail_shortcuts: bool, emit_redundant_widen: bool, fail_redundant_widen: bool, check_ownership: bool, stderr: *std.Io.Writer) !bool {
    if ((!std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".rx")) or std.mem.endsWith(u8, path, ".gateway.rx") or std.mem.endsWith(u8, path, ".store.rx") or std.mem.endsWith(u8, path, ".state.zx") or std.mem.endsWith(u8, path, ".listener.zx")) return true;

    const ok = try inspectFile(io, backing, path, project_path, emit_loop_copy, emit_shortcuts, fail_shortcuts, emit_redundant_widen, fail_redundant_widen, false, false, check_ownership, false, stderr);

    try stderr.flush();

    return ok;
}

const SourceLoc = struct { path: []const u8, source: []const u8 };

fn resolveSource(entry_path: []const u8, resolved_entry: []const u8, entry_source: []const u8, source_list: []const compiler.project.Source, program: zx.ir.Program, fn_index: ?u32) SourceLoc {
    const idx = fn_index orelse return .{ .path = entry_path, .source = entry_source };

    if (idx < program.functions.files.len) {
        const target = program.functions.files[idx];
        const base = if (std.mem.indexOfScalar(u8, target, '#')) |hash| target[0..hash] else target;

        if (std.mem.eql(u8, base, entry_path) or std.mem.eql(u8, base, resolved_entry)) return .{ .path = entry_path, .source = entry_source };

        for (source_list) |src| {
            if (std.mem.eql(u8, src.path, base)) return .{ .path = src.path, .source = src.original orelse src.source };
        }

        return .{ .path = base, .source = "" };
    }

    return .{ .path = entry_path, .source = entry_source };
}

fn reportProgram(allocator: std.mem.Allocator, backing: std.mem.Allocator, entry_path: []const u8, resolved_entry: []const u8, entry_source: []const u8, source_list: []const compiler.project.Source, analyzed: compiler.AnalysisResult, emit_loop_copy: bool, emit_shortcuts: bool, fail_shortcuts: bool, emit_redundant_widen: bool, fail_redundant_widen: bool, check_ownership: bool, stderr: *std.Io.Writer) !bool {
    if (!emit_loop_copy and !emit_shortcuts and !fail_shortcuts and !emit_redundant_widen and !fail_redundant_widen and !check_ownership) return true;

    const program = analyzed.value.ir;
    var exported_ids: std.ArrayList(zx.ir.FunctionId) = .empty;

    for (analyzed.public_functions) |item| if (item.id) |fn_id| try exported_ids.append(allocator, fn_id);

    var ok = true;

    if (emit_shortcuts or fail_shortcuts) {
        var shortcut_count: usize = 0;
        const entry_spans = try shortcuts.reportFile(allocator, entry_path, entry_source, fail_shortcuts, stderr);
        shortcut_count += entry_spans.len;

        for (source_list) |src| {
            if (!std.mem.eql(u8, src.path, entry_path) and !std.mem.eql(u8, src.path, resolved_entry)) {
                const src_spans = try shortcuts.reportFile(allocator, src.path, src.original orelse src.source, fail_shortcuts, stderr);
                shortcut_count += src_spans.len;
            }
        }

        shortcut_count += try shortcuts.reportSemanticTable(allocator, entry_path, entry_source, program.expressions, program.body.control.*, program.functions, program.native_modules, program.types, entry_spans, fail_shortcuts, stderr);

        for (program.functions.expressions, 0..) |exprs, idx| {
            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, @intCast(idx));

            if (loc.source.len == 0) continue;

            const seen: []const zx.Span = if (std.mem.eql(u8, loc.path, entry_path)) entry_spans else &.{};
            shortcut_count += try shortcuts.reportSemanticTable(allocator, loc.path, loc.source, exprs, program.functions.control[idx], program.functions, program.native_modules, program.types, seen, fail_shortcuts, stderr);
        }

        if (fail_shortcuts and shortcut_count > 0) ok = false;

        const gen_entry_spans = try shortcuts.reportGeneratorFile(allocator, entry_path, entry_source, stderr);

        for (source_list) |src| {
            if (!std.mem.eql(u8, src.path, entry_path) and !std.mem.eql(u8, src.path, resolved_entry)) {
                _ = try shortcuts.reportGeneratorFile(allocator, src.path, src.original orelse src.source, stderr);
            }
        }

        if (program.expressions.count() != 0) _ = try shortcuts.reportGeneratorTable(allocator, entry_path, entry_source, program.expressions, program.body.control.*, program.symbols, program.types, @intCast(@backingInt(program.input_type)), @intCast(@backingInt(program.output_type)), gen_entry_spans, stderr);

        for (program.functions.expressions, 0..) |exprs, idx| {
            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, @intCast(idx));

            if (loc.source.len == 0) continue;

            const seen: []const zx.Span = if (std.mem.eql(u8, loc.path, entry_path)) gen_entry_spans else &.{};
            _ = try shortcuts.reportGeneratorTable(allocator, loc.path, loc.source, exprs, program.functions.control[idx], program.functions.symbols[idx], program.types, program.functions.input_types[idx], program.functions.output_types[idx], seen, stderr);
        }
    }

    if (emit_redundant_widen or fail_redundant_widen) {
        var widen_count: usize = 0;

        if (program.expressions.count() != 0) widen_count += try shortcuts.reportRedundantWiden(allocator, entry_path, entry_source, program.expressions, program.body.control.*, program.symbols, program.functions, program.native_modules, fail_redundant_widen, stderr);

        for (program.functions.expressions, 0..) |exprs, idx| {
            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, @intCast(idx));

            if (loc.source.len != 0) widen_count += try shortcuts.reportRedundantWiden(allocator, loc.path, loc.source, exprs, program.functions.control[idx], program.functions.symbols[idx], program.functions, program.native_modules, fail_redundant_widen, stderr);
        }

        if (fail_redundant_widen and widen_count > 0) ok = false;
    }

    if (emit_loop_copy) {
        const warnings = try compiler.loop_copy.analyze(allocator, backing, program, exported_ids.items);

        for (warnings) |w| {
            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, w.function_index);

            try compiler.loop_copy.formatWarning(stderr, loc.path, loc.source, w);
        }
    }

    if (check_ownership) {
        const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, backing, program, exported_ids.items);

        for (conflicts) |c| {
            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, c.function_index);

            try compiler.loop_copy.formatConflict(stderr, loc.path, loc.source, c);
        }

        if (conflicts.len != 0) ok = false;
    }

    return ok;
}

pub fn isIgnoredProjectSubpath(subpath: []const u8) bool {
    var iter = std.mem.splitAny(u8, subpath, "/\\");

    while (iter.next()) |seg| {
        if (std.mem.eql(u8, seg, ".git") or
            std.mem.eql(u8, seg, ".zig-cache") or
            std.mem.eql(u8, seg, ".zxc") or
            std.mem.eql(u8, seg, "zig-out") or
            std.mem.eql(u8, seg, "node_modules"))
        {
            return true;
        }
    }

    return false;
}

pub fn collectProjectSourceFiles(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8, resolve_root: bool) ![]const []const u8 {
    var directory = try std.Io.Dir.cwd().openDir(io, root_dir, .{ .iterate = true });

    defer directory.close(io);

    var walker = try directory.walk(allocator);

    defer walker.deinit();

    var paths: std.ArrayList([]const u8) = .empty;

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (isIgnoredProjectSubpath(entry.path)) continue;
        if (std.mem.endsWith(u8, entry.path, ".d.zx")) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zx") and !std.mem.endsWith(u8, entry.path, ".rx")) continue;

        if (resolve_root) {
            try paths.append(allocator, try std.fs.path.resolve(allocator, &.{ root_dir, entry.path }));
        } else {
            const copy = try allocator.dupe(u8, entry.path);

            std.mem.replaceScalar(u8, copy, '\\', '/');

            try paths.append(allocator, copy);
        }
    }

    return paths.toOwnedSlice(allocator);
}

fn inspectFile(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, emit_loop_copy: bool, emit_shortcuts: bool, fail_shortcuts: bool, emit_redundant_widen: bool, fail_redundant_widen: bool, report_unreferenced: bool, fail_on_findings: bool, check_ownership: bool, report_errors: bool, stderr: *std.Io.Writer) !bool {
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

    const detected: sources.Detected = if (std.mem.endsWith(u8, path, ".rx")) .{ .sources = &.{}, .has_rx = true } else sources.readDetectingRx(io, allocator, entry_read.source, project_opts, &parse_cache, null, &libs) catch |err| {
        if (report_errors) try stderr.print("{s}: import resolution failed ({s})\n", .{ path, @errorName(err) });

        return false;
    };

    if (detected.has_rx) {
        var unref_collector: ?compiler.unreferenced.Collector = if (report_unreferenced) compiler.unreferenced.Collector.init(allocator) else null;

        defer if (unref_collector) |*u| u.deinit();

        var prepared = (@import("rx/preparation/project.zig").run(allocator, .{ .io = io, .project = project_opts, .writer = stderr, .parse_cache = &parse_cache, .unreferenced_sink = if (unref_collector) |*u| u else null }) catch |err| {
            if (report_errors) try stderr.print("{s}: check failed ({s})\n", .{ path, @errorName(err) });

            return false;
        }) orelse return false;

        defer prepared.analysis.deinit();

        var unref_failed = false;

        if (unref_collector) |*u| {
            const all_project = if (project_path != null) try collectProjectSourceFiles(io, allocator, project_opts.root_dir, false) else &.{};
            var report = try u.buildReport(allocator, all_project);

            defer report.deinit();

            for (report.findings) |finding| try compiler.unreferenced.formatFinding(stderr, finding);
            if (fail_on_findings and report.findings.len != 0) unref_failed = true;
        }

        const prog_ok = try reportProgram(allocator, backing, path, resolved_entry, entry_read.source, prepared.sources, prepared.analysis, emit_loop_copy, emit_shortcuts, fail_shortcuts, emit_redundant_widen, fail_redundant_widen, check_ownership, stderr);

        return prog_ok and !unref_failed;
    }

    project_opts.compiled_libraries = libs.libraries.items;

    var analyzed = try compiler.analyzeProjectWithCache(allocator, detected.sources, project_opts, &parse_cache);

    defer analyzed.deinit();

    switch (analyzed.value) {
        .diagnostic => |issue| {
            if (report_errors) {
                const src = if (issue.source_index) |i| if (i < detected.sources.len) detected.sources[i] else null else null;

                try stderr.writeAll(try cli_source.rx_exports.cli_diagnostic(allocator, &.{ .path = if (src) |s| s.path else path, .code = @tagName(issue.code), .message = issue.message, .position = null, .source = .{ .bytes = if (src) |s| s.original orelse s.source else entry_read.source, .offset = issue.span.start } }));
            }

            return false;
        },
        .ir => {
            var unref_failed = false;

            if (report_unreferenced) {
                const all_project = if (project_path != null) try collectProjectSourceFiles(io, allocator, project_opts.root_dir, true) else &.{};
                var report = try compiler.unreferenced.analyzeZxProject(allocator, analyzed, detected.sources, resolved_entry, all_project);

                defer report.deinit();

                for (report.findings) |finding| try compiler.unreferenced.formatFinding(stderr, finding);
                if (fail_on_findings and report.findings.len != 0) unref_failed = true;
            }

            const prog_ok = try reportProgram(allocator, backing, path, resolved_entry, entry_read.source, detected.sources, analyzed, emit_loop_copy, emit_shortcuts, fail_shortcuts, emit_redundant_widen, fail_redundant_widen, check_ownership, stderr);

            return prog_ok and !unref_failed;
        },
    }
}
