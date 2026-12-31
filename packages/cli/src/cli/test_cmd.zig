const std = @import("std");
const builtin = @import("builtin");
const rules = @import("cli_source");
const Compile = @import("compilation/state.zig");
const test_classify = @import("test_classify.zig");
const ReportIn = @import("zx").facade.DerefOne(@typeInfo(@TypeOf(rules.cli_exports.test_format_report)).@"fn".param_types[1].?);
const Entry = std.meta.Child(@FieldType(ReportIn, "selected"));

pub fn run(init: std.process.Init, arg0: []const u8, opts: anytype, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const allocator = init.arena.allocator();
    const exe = std.process.executablePathAlloc(init.io, allocator) catch arg0;
    const target = opts.target orelse try builtin.target.zigTriple(allocator);
    const plan = try rules.test_plan.executeIn(allocator, .{ .path = opts.path, .changed = opts.changed, .since = opts.since, .all_reaching = opts.all_reaching, .cache_dir = opts.cache_dir, .self_exe = exe }, init.io);

    if (!plan.ok) { try stderr.writeAll(plan.error_msg); return false; }

    var results: std.ArrayList(Entry) = .empty;

    for (plan.selected) |entry| {
        const cls = try test_classify.classify(init.io, allocator, init.gpa, entry, opts.project);
        const chk = try rules.test_cache_check.executeIn(allocator, .{ .entry = entry, .tier = cls.tier, .cacheable = cls.cacheable, .compiler_digest = plan.compiler_digest, .target_triple = target, .opt_mode = opts.optimize, .transitive_ir_digest = cls.ir_digest, .provider_bindings_digest = cls.pb_digest, .capabilities = cls.capabilities, .has_os = cls.has_os, .has_state = cls.has_state, .has_ffi = cls.has_ffi, .classify_ok = cls.ok, .diagnostic = cls.diagnostic, .cache_dir = plan.cache_dir, .no_test_cache = opts.no_test_cache, .classify_only = opts.classify_only }, init.io);

        if (chk.hit_result) |hit| { try results.append(allocator, hit); continue; }

        var args: std.ArrayList([]const u8) = .empty;

        try args.appendSlice(allocator, &.{ "build", entry, "--mode", "app", "--out", chk.bin_path, "--optimize", opts.optimize });
        if (opts.project) |p| try args.appendSlice(allocator, &.{ "--project", p });
        if (opts.target) |t| try args.appendSlice(allocator, &.{ "--target", t });

        const parsed = try rules.cli_exports.arguments(allocator, .{ .args = args.items, .maximum = std.math.maxInt(usize) });
        var diag: std.Io.Writer.Allocating = .init(allocator);
        var sink: std.Io.Writer.Allocating = .init(allocator);
        const built = if (parsed.options) |o| (try Compile.run(.{ .io = init.io, .allocator = allocator, .backing = init.gpa, .options = o, .environment = init.environ_map, .stdout = &sink.writer, .stderr = &diag.writer })) == .success else false;
        const bdiag = if (diag.written().len != 0) diag.written() else (parsed.diagnostic orelse "");
        const res = try rules.test_exec_and_cache.executeIn(allocator, .{ .entry = entry, .tier = cls.tier, .cacheable = cls.cacheable, .cache_key = chk.cache_key, .transitive_ir_digest = cls.ir_digest, .provider_bindings_digest = cls.pb_digest, .capabilities = cls.capabilities, .has_os = cls.has_os, .has_state = cls.has_state, .has_ffi = cls.has_ffi, .cache_dir = plan.cache_dir, .bin_path = chk.bin_path, .cwd = plan.root, .built = built, .build_diagnostic = bdiag, .no_test_cache = opts.no_test_cache }, init.io);

        try results.append(allocator, res);
    }

    const report = try rules.cli_exports.test_format_report(allocator, &.{ .root = plan.root, .compiler_digest = plan.compiler_digest, .target = target, .optimize = opts.optimize, .classify_only = opts.classify_only, .selected = results.items, .skipped = plan.skipped, .json_mode = opts.json_mode });

    try stdout.writeAll(report.text);

    return report.ok;
}
