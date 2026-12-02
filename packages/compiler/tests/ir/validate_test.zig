const std = @import("std");
const frontend = @import("compiler");
const zx = @import("zx");
const helpers = @import("../helpers.zig");

fn expectInvalid(program: zx.ir.Program) !void {
    const issue = try frontend.validateIr(std.testing.allocator, program);

    try std.testing.expect(issue != null);
    try std.testing.expectEqualStrings("contract", @tagName(issue.?.code));
}

test "ir: rejects a callback capture supplied by a foreign frontend" {
    var parsed = try helpers.parseValid("export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output { const offset = 1\n return in.map((item) => item + 1)[0] }");

    defer parsed.deinit();

    var analyzed = try helpers.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var program = analyzed.value.ir;

    try std.testing.expect(try frontend.validateIr(std.testing.allocator, program) == null);

    const references = try std.testing.allocator.dupe(u32, program.expressions.lhs);

    defer std.testing.allocator.free(references);

    for (program.expressions.kinds, references) |kind, *reference| {
        if (kind == .Reference and reference.* == 2) reference.* = 1;
    }

    program.expressions.lhs = references;

    try expectInvalid(program);
}

test "ir: rejects forward edges and wrong versions" {
    var parsed = try helpers.parseValid("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in + 1 }");

    defer parsed.deinit();

    var analyzed = try helpers.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    var program = analyzed.value.ir;

    program.version = 1;

    try expectInvalid(program);

    program.version = zx.ir_version;

    const extra = try std.testing.allocator.dupe(u32, program.expressions.extra);

    defer std.testing.allocator.free(extra);

    const last = program.expressions.count() - 1;
    extra[program.expressions.lhs[last]] = @intCast(last);
    program.expressions.extra = extra;

    try expectInvalid(program);
}

test "ir: accepts pure type modules and rejects phantom executable bodies" {
    var parsed = try helpers.parseValid("export type Value = u64[]\n");

    defer parsed.deinit();

    var analyzed = try helpers.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    var program = analyzed.value.ir;

    try std.testing.expect(try frontend.validateIr(std.testing.allocator, program) == null);

    program.type_only = false;

    try expectInvalid(program);
}

test "ir: accepts same-function recursion supplied by a foreign frontend" {
    var parsed = try helpers.parseValid("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in + 1 }");

    defer parsed.deinit();

    var analyzed = try helpers.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    var program = analyzed.value.ir;
    var expressions = program.expressions;
    const kinds = try std.testing.allocator.dupe(@typeInfo(@TypeOf(expressions.kinds)).pointer.child, expressions.kinds);

    defer std.testing.allocator.free(kinds);

    const rhs = try std.testing.allocator.dupe(u32, expressions.rhs);

    defer std.testing.allocator.free(rhs);

    const extra = try std.testing.allocator.dupe(u32, expressions.extra);

    defer std.testing.allocator.free(extra);

    const last = kinds.len - 1;

    try std.testing.expectEqual(.Binary, kinds[last]);

    const first = expressions.lhs[last];
    kinds[last] = .Call;
    rhs[last] = 0;
    extra[first] = 0;
    extra[first + 1] = 0;
    expressions.kinds = kinds;
    expressions.rhs = rhs;
    expressions.extra = extra;

    const functions = [_]zx.ir.Function{.{ .file_name = "foreign.zx", .input_type = program.input_type, .output_type = program.output_type, .symbols = program.symbols, .expressions = expressions, .body = program.body }};

    program.functions = try zx.ir.FunctionTable.fromValues(analyzed.arena.allocator(), &functions);

    try std.testing.expect(try frontend.validateIr(std.testing.allocator, program) == null);
}

test "ir: a supplied Store slot cannot bypass its read permission" {
    var parsed = try helpers.parseValid("export type State = { count: u64 }\n export type Input = void\n export type Output = u64\n export default function (in: Input): Output { return $state.value.count }");

    defer parsed.deinit();

    var analyzed = try frontend.analyzeWithContext(std.testing.allocator, parsed.value.parsed, .{ .stores = &.{.{ .handle = "$state", .path = "$store.orders.state", .type_name = "State" }} });

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    var program = analyzed.value.ir;

    try std.testing.expect(try frontend.validateIr(std.testing.allocator, program) == null);

    const readable = [_]bool{false};

    program.stores.readable = &readable;

    try expectInvalid(program);
}
