const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const paths = args[1..7];

    try emitZxFixture(init, "run.zx", @embedFile("fixtures/run.zx"), paths[0..2]);
    try emitRxPipeline(init, paths[2..4]);
    try emitZxFixture(init, "bench_entry.zx", @embedFile("fixtures/bench_entry.zx"), paths[4..6]);
}

fn emitZxFixture(
    init: std.process.Init,
    comptime name: []const u8,
    source: []const u8,
    paths: []const []const u8,
) !void {
    const allocator = init.arena.allocator();

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = name, .source = source },
    }, .{ .entry = name, .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print(name ++ " {d}..{d} {t}: {s}\n", .{ d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    try emit(init, analysis.value.ir, paths);
}

fn emitRxPipeline(init: std.process.Init, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();
    var parsed = try rx.parseXml(allocator, @embedFile("fixtures/dataflow_rx.rx"));

    defer parsed.deinit();

    if (parsed.value != .node) return error.InvalidRx;

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "dataflow_rx.rx",
        .modules = &.{.{ .path = "dataflow_rx.rx", .node = parsed.value.node }},
        .sources = &.{
            .{ .path = "build_cfg.zx", .source = @embedFile("fixtures/build_cfg.zx") },
            .{ .path = "liveness_pass.zx", .source = @embedFile("fixtures/liveness_pass.zx") },
            .{ .path = "optimize_sets.zx", .source = @embedFile("fixtures/optimize_sets.zx") },
            .{ .path = "interference.zx", .source = @embedFile("fixtures/interference.zx") },
        },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        const issue = inferred.value.diagnostic;

        std.debug.print("dataflow_rx.rx {s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.InvalidRxAnalysis;
    }

    try emit(init, inferred.value.contract.program, paths);
}

fn emit(init: std.process.Init, program: compiler.ir.Program, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
