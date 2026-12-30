const std = @import("std");
const allocation_testing = @import("allocation_testing");
const rx = @import("rx");
const analysis = @import("rx_analysis");
const compiler = @import("compiler");
const Mode = enum { success, setter, duplicate };

fn infer(allocator: std.mem.Allocator, mode: Mode) !analysis.module.Result {
    var inputs = std.heap.ArenaAllocator.init(allocator);

    defer inputs.deinit();

    const input = inputs.allocator();

    const source = try input.dupe(u8, if (mode == .setter)
        "<Module><State from='missing' as='jobs'/></Module>"
    else
        "<Module><State from='state' as='jobs'/><Call fn='write' in={1}/><Return value={$ctx.write}/></Module>");

    var main = try rx.parseXml(input, source);

    defer main.deinit();

    try std.testing.expect(main.value == .node);

    const state_src = try input.dupe(u8, @embedFile("fixtures/state.state.zx"));
    const write_src = try input.dupe(u8, @embedFile("fixtures/write.zx"));
    const extra_state = try input.dupe(u8, state_src);

    const sources = [_]compiler.project.Source{
        .{ .path = try input.dupe(u8, "write.zx"), .source = write_src },
        .{ .path = try input.dupe(u8, "state.state.zx"), .source = state_src },
        .{ .path = try input.dupe(u8, "sub/state.state.zx"), .source = extra_state },
    };

    const dup_xml = "<Module><State from='state'/><State from='sub/state'/></Module>";

    if (mode == .duplicate) {
        const next_main = try rx.parseXml(input, try input.dupe(u8, dup_xml));

        main.deinit();

        main = next_main;

        try std.testing.expect(main.value == .node);
    }

    return analysis.project.infer(allocator, .{
        .entry = try input.dupe(u8, "main.rx"),
        .modules = &.{.{ .path = try input.dupe(u8, "main.rx"), .node = main.value.node }},
        .stores = &.{},
        .sources = sources[0..if (mode == .duplicate) @as(usize, 3) else 2],
    });
}

fn check(allocator: std.mem.Allocator, mode: Mode) !void {
    var result = try infer(allocator, mode);

    defer result.deinit();

    if (mode != .success) {
        try std.testing.expect(result.value == .diagnostic);

        const issue = result.value.diagnostic;

        try std.testing.expectEqualStrings("capability", issue.code);
        try std.testing.expectEqualStrings("main.rx", issue.path);
        try std.testing.expect(issue.message.len != 0);
        try std.testing.expectEqual(@as(usize, 1), issue.location.line);

        return;
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    try std.testing.expectEqual(@as(usize, 1), contract.program.stores.count());
    try std.testing.expectEqualStrings("$store.state.state.zx:counter", contract.program.stores.at(0).path);
    try std.testing.expectEqual(@as(usize, 1), contract.store_definitions.len);
    try std.testing.expectEqual(@as(usize, 1), contract.store_definitions[0].objects.len);

    const slice = contract.store_definitions[0].objects[0];

    try std.testing.expectEqualStrings("counter", slice.name);

    const programs = [_]@TypeOf(contract.program){ contract.program };

    for (programs) |program| {
        try std.testing.expect(try compiler.validateIr(allocator, program) == null);

        const bundle = try compiler.zig.emitBundle(allocator, program);

        defer bundle.deinit(allocator);

        try std.testing.expect(bundle.source.len != 0);
        try std.testing.expect(bundle.types.len != 0);
    }
}

test "RX Store contract survives released input arenas" {
    try check(std.testing.allocator, .success);
}

test "RX Store setter diagnostic survives released input arenas" {
    try check(std.testing.allocator, .setter);
}

test "RX duplicate Store diagnostic survives released input arenas" {
    try check(std.testing.allocator, .duplicate);
}

test "RX Store detached contract allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Mode.success});
}

test "RX Store detached setter diagnostic allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Mode.setter});
}

test "RX Store detached duplicate diagnostic allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Mode.duplicate});
}
