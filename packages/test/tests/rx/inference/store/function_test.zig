const std = @import("std");
const rx = @import("rx");
const analysis = @import("rx_analysis");
const compiler = @import("compiler");
const state_zx = @embedFile("fixtures/state.state.zx");
const write_zx = @embedFile("fixtures/write.zx");

const legacy_store_xml =
    \\<Store name="counter_state" version={1}>
    \\    <Object name="counter">
    \\        <Field name="value" type={u64} value={3} />
    \\        <Field name="history" type={u64[]} value={[8]} />
    \\    </Object>
    \\</Store>
    \\
;

test "RX rejects legacy { $store } parameter syntax in ZX sources" {
    const allocator = std.testing.allocator;
    const legacy_zx = "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input, { $store }): Output {\n  return in\n}\n";
    var parsed = try compiler.parse(allocator, legacy_zx, "write.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .diagnostic);
    try std.testing.expectEqual(.syntax, parsed.value.diagnostic.code);
}

test "RX rejects legacy .store.rx files in project inference" {
    const allocator = std.testing.allocator;
    var main = try rx.parseXml(allocator, "<Module><Call fn='write' in={1}/><Return value={$ctx.write}/></Module>");

    defer main.deinit();

    var store = try rx.parseXml(allocator, legacy_store_xml);

    defer store.deinit();

    try std.testing.expect(main.value == .node and store.value == .node);

    var result = try analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = main.value.node }},
        .stores = &.{.{ .path = "state.store.rx", .node = store.value.node }},
        .sources = &.{ .{ .path = "state.state.zx", .source = state_zx }, .{ .path = "write.zx", .source = write_zx } },
    });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqualStrings("module", result.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, ".store.rx has been removed") != null);
}

test "RX State useState function compiles and validates IR cleanly" {
    const allocator = std.testing.allocator;
    var main = try rx.parseXml(allocator, "<Module><State from='state' as='jobs'/><Call fn='write' in={1}/><Return value={$ctx.write}/></Module>");

    defer main.deinit();

    try std.testing.expect(main.value == .node);

    var result = try analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = main.value.node }},
        .stores = &.{},
        .sources = &.{ .{ .path = "state.state.zx", .source = state_zx }, .{ .path = "write.zx", .source = write_zx } },
    });

    defer result.deinit();

    try std.testing.expect(result.value == .contract);
    try std.testing.expectEqual(@as(usize, 1), result.value.contract.program.stores.count());
    try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);
}
