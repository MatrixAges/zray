const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const paths = args[1..5];

    const shared_sources = [_]compiler.project.Source{
        .{ .path = "kernel_scalar.zx", .source = @embedFile("fixtures/kernel_scalar.zx") },
        .{ .path = "kernel_neon.zx", .source = @embedFile("fixtures/kernel_neon.zx") },
        .{ .path = "kernel_neon_aes.zx", .source = @embedFile("fixtures/kernel_neon_aes.zx") },
        .{ .path = "kernel_sse42.zx", .source = @embedFile("fixtures/kernel_sse42.zx") },
        .{ .path = "kernel_avx2.zx", .source = @embedFile("fixtures/kernel_avx2.zx") },
        .{ .path = "kernel_avx512.zx", .source = @embedFile("fixtures/kernel_avx512.zx") },
    };

    var analysis = try compiler.project.analyze(allocator, &(shared_sources ++ [_]compiler.project.Source{
        .{ .path = "fmv_zx.zx", .source = @embedFile("fixtures/fmv_zx.zx") },
        .{ .path = "run.zx", .source = @embedFile("fixtures/run.zx") },
    }), .{ .entry = "run.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("run.zx {d}..{d} {t}: {s}\n", .{ d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    try emit(init, analysis.value.ir, paths[0..2]);

    var parsed = try rx.parseXml(allocator, @embedFile("fixtures/fmv_rx.rx"));

    defer parsed.deinit();

    if (parsed.value != .node) return error.InvalidRx;

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "fmv_rx.rx",
        .modules = &.{.{ .path = "fmv_rx.rx", .node = parsed.value.node }},
        .sources = &(shared_sources ++ [_]compiler.project.Source{
            .{ .path = "get_tier.zx", .source = @embedFile("fixtures/get_tier.zx") },
        }),
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        const issue = inferred.value.diagnostic;

        std.debug.print("fmv_rx.rx {s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.InvalidRxAnalysis;
    }

    try emit(init, inferred.value.contract.program, paths[2..4]);
}

fn emit(init: std.process.Init, program: compiler.ir.Program, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
