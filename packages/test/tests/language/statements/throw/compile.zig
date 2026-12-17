const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const analysis = @import("rx_analysis");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    var parsed = try rx.parseXml(allocator, @embedFile("main.rx"));

    defer parsed.deinit();

    if (parsed.value != .node) return error.InvalidXml;

    var workflow = try analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = &.{
            .{ .path = "evaluate.zx", .source = @embedFile("evaluate.zx") },
            .{ .path = "helper.zx", .source = @embedFile("helper.zx") },
        },
    });

    defer workflow.deinit();

    if (workflow.value == .diagnostic) {
        const issue = workflow.value.diagnostic;

        std.debug.print("{s}: {s}\n", .{ issue.path, issue.message });

        return error.InvalidWorkflow;
    }

    try emit(init, workflow.value.contract.program, args[1..3]);

    var borrowed = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = @embedFile("borrowed.zx") },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer borrowed.deinit();

    if (borrowed.value == .diagnostic) {
        std.debug.print("borrowed.zx: {s}\n", .{borrowed.value.diagnostic.message});

        return error.InvalidBorrow;
    }

    try emit(init, borrowed.value.ir, args[3..5]);
}

fn emit(init: std.process.Init, program: compiler.ir.Program, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
