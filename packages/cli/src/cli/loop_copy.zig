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
    const entry = SourceLoc{ .path = entry_path, .source = entry_source };
    const idx = fn_index orelse return entry;

    if (idx >= program.functions.files.len) return entry;

    const base = std.mem.sliceTo(program.functions.files[idx], '#');

    if (std.mem.eql(u8, base, entry_path) or std.mem.eql(u8, base, resolved_entry)) return entry;

    for (source_list) |src| {
        if (std.mem.eql(u8, src.path, base)) return .{ .path = src.path, .source = src.original orelse src.source };
    }

    return .{ .path = base, .source = "" };
}

fn reportProgram(allocator: std.mem.Allocator, backing: std.mem.Allocator, entry_path: []const u8, resolved_entry: []const u8, entry_source: []const u8, source_list: []const compiler.project.Source, analyzed: compiler.AnalysisResult, emit_loop_copy: bool, emit_shortcuts: bool, fail_shortcuts: bool, emit_redundant_widen: bool, fail_redundant_widen: bool, check_ownership: bool, stderr: *std.Io.Writer) !bool {
    if (!emit_loop_copy and !emit_shortcuts and !fail_shortcuts and !emit_redundant_widen and !fail_redundant_widen and !check_ownership) return true;

    const program = analyzed.value.ir;
    var exported_ids: std.ArrayList(zx.ir.FunctionId) = .empty;

    for (analyzed.public_functions) |item| if (item.id) |fn_id| try exported_ids.append(allocator, fn_id);

    var ok = true;
    const Pass = enum { semantic, generator, widen };

    for ([_]Pass{ .semantic, .generator, .widen }) |pass| {
        const widen = pass == .widen;

        if (widen and !emit_redundant_widen and !fail_redundant_widen) continue;
        if (!widen and !emit_shortcuts and !fail_shortcuts) continue;

        var entry_spans: []const zx.Span = &.{};
        var count: usize = 0;

        if (!widen) {
            for (0..source_list.len + 1) |i| {
                const path = if (i == 0) entry_path else source_list[i - 1].path;

                if (i != 0 and (std.mem.eql(u8, path, entry_path) or std.mem.eql(u8, path, resolved_entry))) continue;

                const source = if (i == 0) entry_source else source_list[i - 1].original orelse source_list[i - 1].source;
                const spans = if (pass == .semantic) try shortcuts.reportFile(allocator, path, source, fail_shortcuts, stderr) else try shortcuts.reportGeneratorFile(allocator, path, source, stderr);

                if (i == 0) entry_spans = spans;
                if (pass == .semantic) count += spans.len;
            }
        }

        const functions = program.functions;

        for (0..functions.expressions.len + 1) |i| {
            const entry = i == 0;
            const exprs = if (entry) program.expressions else functions.expressions[i - 1];

            if (entry and pass != .semantic and exprs.count() == 0) continue;

            const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, if (entry) null else @intCast(i - 1));

            if (!entry and loc.source.len == 0) continue;

            const control = if (entry) program.body.control.* else functions.control[i - 1];
            const seen: []const zx.Span = if (std.mem.eql(u8, loc.path, entry_path)) entry_spans else &.{};

            switch (pass) {
                .semantic => count += try shortcuts.reportSemanticTable(allocator, loc.path, loc.source, exprs, control, functions, program.native_modules, program.types, seen, fail_shortcuts, stderr),
                .generator => {
                    const input_type: u32 = if (entry) @intCast(@backingInt(program.input_type)) else functions.input_types[i - 1];
                    const output_type: u32 = if (entry) @intCast(@backingInt(program.output_type)) else functions.output_types[i - 1];
                    _ = try shortcuts.reportGeneratorTable(allocator, loc.path, loc.source, exprs, control, if (entry) program.symbols else functions.symbols[i - 1], program.types, input_type, output_type, seen, stderr);
                },
                .widen => count += try shortcuts.reportRedundantWiden(allocator, loc.path, loc.source, exprs, control, if (entry) program.symbols else functions.symbols[i - 1], functions, program.native_modules, fail_redundant_widen, stderr),
            }
        }

        if (count != 0 and (if (widen) fail_redundant_widen else fail_shortcuts)) ok = false;
    }

    const copy = compiler.loop_copy;

    inline for (.{ false, true }) |ownership| {
        const enabled = if (ownership) check_ownership else emit_loop_copy;

        if (enabled) {
            const analyze = if (ownership) copy.analyzeOwnershipConflicts else copy.analyze;
            const format = if (ownership) copy.formatConflict else copy.formatWarning;
            const warnings = try analyze(allocator, backing, program, exported_ids.items);

            for (warnings) |w| {
                const loc = resolveSource(entry_path, resolved_entry, entry_source, source_list, program, w.function_index);

                try format(stderr, loc.path, loc.source, w);
            }

            if (ownership and warnings.len != 0) ok = false;
        }
    }

    return ok;
}

pub fn isIgnoredProjectSubpath(subpath: []const u8) bool {
    return cli_source.cli_exports.ignored_project_subpath(.failing, subpath) catch unreachable;
}

pub fn collectProjectSourceFiles(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8, resolve_root: bool) ![]const []const u8 {
    return cli_source.loop_copy_project_sources.executeIn(allocator, .{
        .root_dir = root_dir,
        .resolve_root = resolve_root,
    }, io);
}

fn reportUnreferencedFindings(report: *const compiler.unreferenced.Report, fail_on_findings: bool, stderr: *std.Io.Writer) !bool {
    for (report.findings) |finding| try compiler.unreferenced.formatFinding(stderr, finding);

    return fail_on_findings and report.findings.len != 0;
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

    var unref_collector: ?compiler.unreferenced.Collector = if (detected.has_rx and report_unreferenced) compiler.unreferenced.Collector.init(allocator) else null;

    defer if (unref_collector) |*u| u.deinit();

    var source_list = detected.sources;
    var analyzed: compiler.AnalysisResult = undefined;

    if (detected.has_rx) {
        const prepared = (@import("rx/preparation/project.zig").run(allocator, .{ .io = io, .project = project_opts, .writer = stderr, .parse_cache = &parse_cache, .unreferenced_sink = if (unref_collector) |*u| u else null }) catch |err| {
            if (report_errors) try stderr.print("{s}: check failed ({s})\n", .{ path, @errorName(err) });

            return false;
        }) orelse return false;

        source_list = prepared.sources;
        analyzed = prepared.analysis;
    } else {
        project_opts.compiled_libraries = libs.libraries.items;
        analyzed = try compiler.analyzeProjectWithCache(allocator, source_list, project_opts, &parse_cache);
    }

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) {
        const issue = analyzed.value.diagnostic;

        if (report_errors) {
            const src = if (issue.source_index) |i| if (i < source_list.len) source_list[i] else null else null;

            try stderr.writeAll(try cli_source.rx_exports.cli_diagnostic(allocator, &.{ .path = if (src) |s| s.path else path, .code = @tagName(issue.code), .message = issue.message, .position = null, .source = .{ .bytes = if (src) |s| s.original orelse s.source else entry_read.source, .offset = issue.span.start } }));
        }

        return false;
    }

    var unref_failed = false;

    if (report_unreferenced) {
        const all_project = if (project_path != null) try collectProjectSourceFiles(io, allocator, project_opts.root_dir, !detected.has_rx) else &.{};

        var report = if (unref_collector) |*u|
            try u.buildReport(allocator, all_project)
        else
            try compiler.unreferenced.analyzeZxProject(allocator, analyzed, source_list, resolved_entry, all_project);

        defer report.deinit();

        unref_failed = try reportUnreferencedFindings(&report, fail_on_findings, stderr);
    }

    const prog_ok = try reportProgram(allocator, backing, path, resolved_entry, entry_read.source, source_list, analyzed, emit_loop_copy, emit_shortcuts, fail_shortcuts, emit_redundant_widen, fail_redundant_widen, check_ownership, stderr);

    return prog_ok and !unref_failed;
}
