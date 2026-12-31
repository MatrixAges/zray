const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const project_loader = @import("project.zig");
const shortcuts = @import("shortcuts.zig");
const sources = @import("sources.zig");
const Libraries = @import("library/inputs.zig");
const std_bundle = @import("std_bundle/root.zig");
const cli_source = @import("cli_source");
const api = cli_source.cli_exports;
const Arguments = @typeInfo(@TypeOf(api.arguments)).@"fn".return_type.?;
const Options = std.meta.Child(@FieldType(@typeInfo(Arguments).error_union.payload, "options"));
const Plan = @typeInfo(@typeInfo(@TypeOf(api.loop_check_plan)).@"fn".return_type.?).error_union.payload;
const MessageParam = @typeInfo(@TypeOf(api.loop_check_message)).@"fn".param_types[1].?;
const Message = zx.facade.DerefOne(MessageParam);
const SourceInput = std.meta.Child(@typeInfo(@TypeOf(api.loop_resolve_source)).@"fn".param_types[1].?);

pub fn runCheck(io: std.Io, backing: std.mem.Allocator, options: Options, env: ?*const std.process.Environ.Map, stderr: *std.Io.Writer) !bool {
    return inspectInputs(io, backing, options, env, true, stderr);
}

pub fn reportForInputs(io: std.Io, backing: std.mem.Allocator, options: Options, env: ?*const std.process.Environ.Map, stderr: *std.Io.Writer) !void {
    _ = try inspectInputs(io, backing, options, env, false, stderr);
}

fn inspectInputs(io: std.Io, backing: std.mem.Allocator, options: Options, env: ?*const std.process.Environ.Map, strict: bool, stderr: *std.Io.Writer) !bool {
    const profile = @import("profile_cmd.zig");
    const enabled = strict and (options.self_profile or options.self_profile_json);
    const start = if (enabled) profile.nowNs(io) else 0;
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();

    const plan = try api.loop_check_plan(allocator, &.{
        .mode = if (strict) .Check else .Inputs,
        .warn_loop_copy = options.warn_loop_copy,
        .warn_shortcuts = options.warn_shortcuts,
        .fail_shortcuts = false,
        .warn_redundant_widen = options.warn_redundant_widen,
        .fail_redundant_widen = false,
        .check_ownership = options.check_ownership,
        .report_unreferenced = options.report_unreferenced,
        .fail_on_findings = options.fail_on_findings,
    });

    if (!plan.inspect) return true;

    const collected = try cli_source.loop_copy_collect.executeIn(allocator, .{
        .input = options.input,
        .inputs = options.inputs,
        .strict = strict,
    }, io);

    if (collected.rejected_input) |path| _ = try failure(allocator, stderr, path, true, .Unsupported, "");

    var ok = collected.files.len != 0;
    const analyze = if (enabled) profile.nowNs(io) else 0;

    for (collected.files) |path| {
        if (!try inspectFile(io, backing, path, options.project, options.std_bundle, env, plan, stderr)) ok = false;
    }

    if (enabled) {
        const end = profile.nowNs(io);

        try profile.emitSelfProfile(allocator, stderr, "check", options.input, options.self_profile_json, profile.elapsedMs(start, end), 0, 0, &.{
            .{ .name = "load", .ms = profile.elapsedMs(start, analyze) },
            .{ .name = "analyze", .ms = profile.elapsedMs(analyze, end) },
        });
    }

    try stderr.flush();

    return ok;
}

/// Emits `--warn-loop-copy` / `--warn-shortcuts` / `--warn-redundant-widen` / `--check-ownership` diagnostics for a single source file after semantic checks succeed.
pub fn reportForSource(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, std_bundle_enabled: bool, env: ?*const std.process.Environ.Map, emit_loop_copy: bool, emit_shortcuts: bool, fail_shortcuts: bool, emit_redundant_widen: bool, fail_redundant_widen: bool, check_ownership: bool, stderr: *std.Io.Writer) !bool {
    if (!(try api.loop_source_path(.failing, path)).report) return true;

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const plan = try api.loop_check_plan(arena.allocator(), &.{
        .mode = .Source,
        .warn_loop_copy = emit_loop_copy,
        .warn_shortcuts = emit_shortcuts,
        .fail_shortcuts = fail_shortcuts,
        .warn_redundant_widen = emit_redundant_widen,
        .fail_redundant_widen = fail_redundant_widen,
        .check_ownership = check_ownership,
        .report_unreferenced = false,
        .fail_on_findings = false,
    });

    const ok = try inspectFile(io, backing, path, project_path, std_bundle_enabled, env, plan, stderr);

    try stderr.flush();

    return ok;
}

fn reportProgram(allocator: std.mem.Allocator, backing: std.mem.Allocator, input: SourceInput, analyzed: compiler.AnalysisResult, plan: Plan, unreferenced: usize, stderr: *std.Io.Writer) !bool {
    const program = analyzed.value.ir;
    const functions = program.functions;

    const batches = try api.loop_report_sources(allocator, &.{
        .context = input,
        .passes = plan.passes,
        .tables = functions.expressions.len,
        .entry_expressions = program.expressions.count() != 0,
    });

    var semantic: usize = 0;
    var widen: usize = 0;
    var conflicts: usize = 0;

    for (batches) |batch| {
        const pass = batch.pass;
        var entry_spans: []const zx.Span = &.{};

        for (batch.files) |file| {
            const spans = if (pass == .Semantic)
                try shortcuts.reportFile(allocator, file.path, file.source, plan.fail_shortcuts, stderr)
            else
                try shortcuts.reportGeneratorFile(allocator, file.path, file.source, stderr);

            if (pass == .Generator) _ = try shortcuts.reportPitfallFile(allocator, file.path, file.source, stderr);
            if (file.entry) entry_spans = spans;
            if (pass == .Semantic) semantic += spans.len;
        }

        for (batch.tables) |table| {
            const i: usize = @intCast(table.index);
            const entry = i == 0;
            const loc = table.location;
            const exprs = if (entry) program.expressions else functions.expressions[i - 1];
            const control = if (entry) program.body.control.* else functions.control[i - 1];
            const seen: []const zx.Span = if (loc.entry) entry_spans else &.{};

            if (pass == .Semantic) {
                _ = try shortcuts.reportPitfallTable(allocator, loc.path, loc.source, exprs, control, functions, program.native_modules, program.types, &.{}, stderr);
            }

            switch (pass) {
                .Semantic => semantic += try shortcuts.reportSemanticTable(allocator, loc.path, loc.source, exprs, control, functions, program.native_modules, program.types, seen, plan.fail_shortcuts, stderr),
                .Generator => {
                    const input_type: u32 = if (entry) @intCast(@backingInt(program.input_type)) else functions.input_types[i - 1];
                    const output_type: u32 = if (entry) @intCast(@backingInt(program.output_type)) else functions.output_types[i - 1];
                    _ = try shortcuts.reportGeneratorTable(allocator, loc.path, loc.source, exprs, control, if (entry) program.symbols else functions.symbols[i - 1], program.types, input_type, output_type, seen, stderr);
                },
                .Widen => widen += try shortcuts.reportRedundantWiden(allocator, loc.path, loc.source, exprs, control, if (entry) program.symbols else functions.symbols[i - 1], functions, program.native_modules, plan.fail_widen, stderr),
            }
        }
    }

    var exported_ids: std.ArrayList(zx.ir.FunctionId) = .empty;

    if (plan.loop_copy or plan.ownership) {
        for (analyzed.public_functions) |item| if (item.id) |id| try exported_ids.append(allocator, id);
    }

    const copy = compiler.loop_copy;
    var lines: copy.LineCache = .empty;

    inline for (.{ false, true }) |ownership| {
        const enabled = if (ownership) plan.ownership else plan.loop_copy;

        if (enabled) {
            const analyze = if (ownership) copy.analyzeOwnershipConflicts else copy.analyze;
            const format = if (ownership) copy.formatConflictWithLines else copy.formatWarningWithLines;
            const warnings = try analyze(allocator, backing, program, exported_ids.items);
            var lookup = input;

            for (warnings) |w| {
                lookup.function_index = if (w.function_index) |fi| @as(u64, fi) else null;
                const loc = try api.loop_resolve_source(allocator, &lookup);
                const offsets = try copy.cachedLines(&lines, allocator, loc.path, loc.source);

                try format(stderr, loc.path, loc.source, w, offsets);
            }

            if (ownership) conflicts = warnings.len;
        }
    }

    return api.loop_check_result(allocator, &.{
        .shortcuts = semantic,
        .widen = widen,
        .conflicts = conflicts,
        .unreferenced = unreferenced,
        .fail_shortcuts = plan.fail_shortcuts,
        .fail_widen = plan.fail_widen,
        .fail_unreferenced = plan.fail_unreferenced,
    });
}

pub fn isIgnoredProjectSubpath(subpath: []const u8) bool {
    return api.ignored_project_subpath(.failing, subpath) catch unreachable;
}

pub fn collectProjectSourceFiles(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8, resolve_root: bool) ![]const []const u8 {
    return cli_source.loop_copy_project_sources.executeIn(allocator, .{
        .root_dir = root_dir,
        .resolve_root = resolve_root,
    }, io);
}

fn failure(allocator: std.mem.Allocator, stderr: *std.Io.Writer, path: []const u8, enabled: bool, kind: @FieldType(Message, "kind"), detail: []const u8) !bool {
    const message = Message{ .path = path, .enabled = enabled, .kind = kind, .detail = detail };

    try stderr.writeAll(try api.loop_check_message(allocator, zx.facade.ref(MessageParam, &message)));

    return false;
}

fn inspectFile(io: std.Io, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8, std_bundle_enabled: bool, env: ?*const std.process.Environ.Map, plan: Plan, stderr: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();

    const loaded = project_loader.load(io, allocator, path, project_path) catch |err|
        return failure(allocator, stderr, path, plan.report_errors, .Check, @errorName(err));

    if (loaded.diagnostic) |message| return failure(allocator, stderr, path, plan.report_errors, .Project, message);

    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const resolved_entry = try std.fs.path.resolve(allocator, &.{ cwd, path });
    const kind = try api.loop_source_path(allocator, path);
    var project_opts = loaded.project;

    if (kind.source) project_opts.entry = resolved_entry;

    _ = try std_bundle.apply(io, allocator, &project_opts, std_bundle_enabled, env);

    const entry_read = sources.readText(io, allocator, project_opts.entry, null) catch |err|
        return failure(allocator, stderr, path, plan.report_errors, .Read, @errorName(err));

    var parse_cache = compiler.project.ParseCache{ .allocator = allocator };

    defer parse_cache.deinit();

    var libs: Libraries = .{ .allocator = allocator };

    defer libs.deinit();

    const detected: sources.Detected = if (kind.rx) .{ .sources = &.{}, .has_rx = true } else sources.readDetectingRx(io, allocator, entry_read.source, project_opts, &parse_cache, null, &libs) catch |err|
        return failure(allocator, stderr, path, plan.report_errors, .Import, @errorName(err));

    var unref_collector: ?compiler.unreferenced.Collector = if (detected.has_rx and plan.unreferenced) compiler.unreferenced.Collector.init(allocator) else null;

    defer if (unref_collector) |*u| u.deinit();

    var source_list = detected.sources;
    var analyzed: compiler.AnalysisResult = undefined;

    if (detected.has_rx) {
        const prepared = (@import("rx/preparation/project.zig").run(allocator, .{ .io = io, .project = project_opts, .writer = stderr, .parse_cache = &parse_cache, .unreferenced_sink = if (unref_collector) |*u| u else null }) catch |err| {
            return failure(allocator, stderr, path, plan.report_errors, .Check, @errorName(err));
        }) orelse return false;

        source_list = prepared.sources;
        analyzed = prepared.analysis;
    } else {
        try std_bundle.ensureLoaded(io, &libs, project_opts, source_list, &.{});

        project_opts.compiled_libraries = libs.libraries.items;
        analyzed = try compiler.analyzeProjectWithCache(allocator, source_list, project_opts, &parse_cache);
    }

    defer analyzed.deinit();

    const diagnostic = analyzed.value == .diagnostic;

    if (diagnostic and !plan.report_errors) return false;

    const imports = try allocator.alloc(std.meta.Child(@FieldType(SourceInput, "imports")), source_list.len);

    for (imports, source_list) |*row, src| {
        row.* = .{ .path = src.path, .source = src.source, .original = src.original };
    }

    const input = SourceInput{
        .path = path,
        .resolved = resolved_entry,
        .source = entry_read.source,
        .imports = imports,
        .function_index = null,
        .source_index = if (diagnostic) analyzed.value.diagnostic.source_index else null,
        .files = if (diagnostic) &.{} else analyzed.value.ir.functions.files,
    };

    if (diagnostic) {
        const issue = analyzed.value.diagnostic;
        const loc = try api.loop_resolve_source(allocator, &input);

        try stderr.writeAll(try cli_source.rx_exports.cli_diagnostic(allocator, &.{
            .path = loc.path,
            .code = @tagName(issue.code),
            .message = issue.message,
            .position = null,
            .source = .{ .bytes = loc.source, .offset = issue.span.start },
        }));

        return false;
    }

    var unreferenced: usize = 0;

    if (plan.unreferenced) {
        const all_project = if (project_path != null) try collectProjectSourceFiles(io, allocator, project_opts.root_dir, !detected.has_rx) else &.{};

        var report = if (unref_collector) |*u|
            try u.buildReport(allocator, all_project)
        else
            try compiler.unreferenced.analyzeZxProject(allocator, analyzed, source_list, resolved_entry, all_project);

        defer report.deinit();

        for (report.findings) |finding| try compiler.unreferenced.formatFinding(stderr, finding);

        unreferenced = report.findings.len;
    }

    return reportProgram(allocator, backing, input, analyzed, plan, unreferenced, stderr);
}

pub fn emitForProfile(io: std.Io, allocator: std.mem.Allocator, backing: std.mem.Allocator, opts: anytype, env: ?*const std.process.Environ.Map, stderr: *std.Io.Writer) !?[]const u8 {
    const loaded = try project_loader.load(io, allocator, opts.entry, opts.project);

    if (loaded.diagnostic) |message| {
        try stderr.print("{s}\n", .{message});

        return null;
    }

    var project = loaded.project;
    _ = try std_bundle.apply(io, allocator, &project, opts.std_bundle, env);
    var cache = compiler.project.ParseCache{ .allocator = allocator };
    var libs: Libraries = .{ .allocator = allocator };

    defer cache.deinit();
    defer libs.deinit();

    const kind = try api.loop_source_path(allocator, project.entry);
    const detected: sources.Detected = if (kind.rx) .{ .sources = &.{}, .has_rx = true } else try sources.readDetectingRx(io, allocator, (try sources.readText(io, allocator, project.entry, null)).source, project, &cache, null, &libs);

    if (!detected.has_rx) try std_bundle.ensureLoaded(io, &libs, project, detected.sources, &.{});

    var types: std.Io.Writer.Allocating = .init(allocator);
    var config = compiler.CompileOptions{ .io = io, .sources = detected.sources, .project = project, .writer = stderr, .verification_allocator = backing, .parse_cache = &cache, .type_output = &types.writer };

    config.project.compiled_libraries = libs.libraries.items;

    const result = if (detected.has_rx)
        try @import("rx/compile.zig").emitForProfile(allocator, config) orelse return null
    else
        try compiler.compileProjectVerified(allocator, config);

    if (result == .source) return result.source;
    try stderr.print("{s}\n", .{result.diagnostic.message});

    return null;
}
