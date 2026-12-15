const std = @import("std");
const rx = @import("rx");
const analysis = @import("rx_analysis");
const compiler = @import("compiler");

const legacy_store_xml =
    \\<Store name="counter_state" version={1}>
    \\    <Object name="counter">
    \\        <Field name="value" type={u64} value={3} />
    \\        <Field name="history" type={u64[]} value={[8]} />
    \\    </Object>
    \\</Store>
;
pub const Case = struct {
    source: []const u8,
    code: ?[]const u8 = null,
    marker: []const u8 = "",
    last: bool = false,
    other_store: bool = false,
    other_state_path: []const u8 = "other.state.zx",
    reject_store_file: bool = false,
    slots: usize = 0,
};

pub fn run(case: Case) !void {
    const allocator = std.testing.allocator;
    var main = try rx.parseXml(allocator, case.source);

    defer main.deinit();

    var state = try rx.parseXml(allocator, legacy_store_xml);

    defer state.deinit();

    try std.testing.expect(main.value == .node and state.value == .node);

    const stores = [_]rx.ModuleSource{
        .{ .path = "state.store.rx", .node = state.value.node },
        .{ .path = "other.store.rx", .node = state.value.node },
    };

    const sources = [_]compiler.project.Source{
        .{ .path = "list.zx", .source = @embedFile("fixtures/list.zx") },
        .{ .path = "pair.zx", .source = @embedFile("fixtures/pair.zx") },
        .{ .path = "read.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "read_other.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "store.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "store.jobs.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "store.jobs.counter.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "storehouse_value.zx", .source = @embedFile("fixtures/read.zx") },
        .{ .path = "write.zx", .source = @embedFile("fixtures/write.zx") },
        .{ .path = "state.state.zx", .source = @embedFile("fixtures/state.state.zx") },
        .{ .path = case.other_state_path, .source = @embedFile("fixtures/state.state.zx") },
    };

    const active_sources = sources[0 .. sources.len - (if (case.other_store) @as(usize, 0) else @as(usize, 1))];
    const active_stores = if (case.reject_store_file) stores[0..1] else &.{};

    var result = try analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = main.value.node }},
        .stores = active_stores,
        .sources = active_sources,
    });

    defer result.deinit();

    if (case.code) |code| {
        try std.testing.expect(result.value == .diagnostic);

        const issue = result.value.diagnostic;

        try std.testing.expectEqualStrings(code, issue.code);

        if (case.reject_store_file) {
            try std.testing.expect(std.mem.indexOf(u8, issue.message, ".store.rx has been removed") != null);
        } else {
            const offset = if (case.last) std.mem.lastIndexOf(u8, case.source, case.marker).? else std.mem.indexOf(u8, case.source, case.marker).?;

            try std.testing.expectEqualStrings("main.rx", issue.path);
            try std.testing.expectEqual(offset, issue.location.offset);
            try std.testing.expectEqual(@as(usize, 1), issue.location.line);
            try std.testing.expectEqual(offset + 1, issue.location.column);
        }
    } else {
        try std.testing.expect(result.value == .contract);
        try std.testing.expectEqual(case.slots, result.value.contract.program.stores.count());
        try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);

        if (case.slots == 2) {
            const slots = result.value.contract.program.stores;

            try std.testing.expect(!std.mem.eql(u8, slots.paths[0], slots.paths[1]));
        }
    }
}
