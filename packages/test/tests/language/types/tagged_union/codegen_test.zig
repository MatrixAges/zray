const std = @import("std");
const compiler = @import("compiler");

const fixtures = [_]compiler.project.Source{
    .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
    .{ .path = "types.zx", .source = @embedFile("fixtures/types.zx") },
    .{ .path = "eval_expr.zx", .source = @embedFile("fixtures/eval_expr.zx") },
    .{ .path = "wildcard_score.zx", .source = @embedFile("fixtures/wildcard_score.zx") },
    .{ .path = "op_score.zx", .source = @embedFile("fixtures/op_score.zx") },
    .{ .path = "make_wrapped.zx", .source = @embedFile("fixtures/make_wrapped.zx") },
};

fn verifyEmittedUnion(types_src: []const u8, body_src: []const u8) !void {
    inline for (.{
        .{ types_src, "union(enum)" },
        .{ types_src, "Empty: void" },
        .{ types_src, "Literal: u64" },
        .{ types_src, "Binary:" },
        .{ types_src, "Diagnostic:" },
        .{ types_src, "enum {" },
        .{ body_src, "switch (" },
        .{ body_src, ".Empty =>" },
        .{ body_src, ".Literal => |" },
        .{ body_src, ".Binary => |" },
        .{ body_src, ".Diagnostic => |" },
        .{ body_src, "else =>" },
    }) |check| {
        if (std.mem.indexOf(u8, check[0], check[1]) == null) {
            std.debug.print("missing emitted fragment: {s}\n", .{check[1]});

            return error.MissingEmittedFragment;
        }
    }
}

test "tagged union emits Zig union(enum) and switch payload captures in bundle and standalone output" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try verifyEmittedUnion(bundle.types, bundle.source);

    var pure = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = "export enum Op { Add, Mul }\nexport type Issue = { line: u32, code: u32 }\nexport enum Expr { Empty, Literal(u64), Binary({ op: Op, left: u32, right: u32 }), Diagnostic(Issue) }\nexport type Input = Expr\nexport type Output = u64\nexport default function (in: Input): Output {\n    return match in {\n        Expr.Empty => 0,\n        Expr.Literal(v) => v,\n        Expr.Binary(node) => match node.op { Op.Add => 1, _ => 2 },\n        Expr.Diagnostic(issue) => 3,\n        _ => 4,\n    }\n}\n" },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer pure.deinit();

    try std.testing.expect(pure.value == .ir);

    const standalone = try compiler.zig.emit(std.testing.allocator, pure.value.ir);

    defer std.testing.allocator.free(standalone);

    try verifyEmittedUnion(standalone, standalone);
}

test "tagged union preserves union(enum) and switch emission across library roundtrip" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    var library = try compiler.library.link(std.testing.allocator, &.{.{ .name = "run", .analysis = &analysis }});

    defer library.deinit();

    const bytes = try compiler.library.codec.encode(std.testing.allocator, &library);

    defer std.testing.allocator.free(bytes);

    var decoded = try compiler.library.codec.decode(std.testing.allocator, bytes);

    defer decoded.deinit();

    const program = try decoded.module(0);

    try std.testing.expect(try compiler.validateIr(std.testing.allocator, program) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, program);

    defer bundle.deinit(std.testing.allocator);

    try verifyEmittedUnion(bundle.types, bundle.source);
}

test "non-visible List(TaggedUnion) emits flat ZxSlice without per-element pointer boxing" {
    const source =
        \\export enum Token { Empty, Num(u64), Pair({ a: u64, b: u64 }) }
        \\export type Input = { count: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base: Token[] = [Token.Empty, Token.Pair({ a: 3, b: 4 })]
        \\    const items = base.push(Token.Num(in.count))[0]
        \\    return loop({ index: 0, total: 0 }, {
        \\        while: s => s.index < items.length,
        \\        next: s => {
        \\            const part: u64 = match items[s.index] { Token.Empty => 1, Token.Num(v) => v, Token.Pair(p) => p.a + p.b }
        \\            s.total += part
        \\            s.index += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;
    var analysis = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "union(enum)") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "ZxSlice(*const ") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "ZxSlice(") != null);
}

test "ViewType omits zx_origin when StateType retains zx_origin" {
    const source =
        \\export type Row = { x: u64, y: u64 }
        \\export type Input = { row: Row, delta: u64 }
        \\export type Output = Row
        \\export default function (in: Input): Output { return { ...in.row, x: in.row.x + in.delta } }
    ;
    var analysis = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    if (std.mem.indexOf(u8, bundle.types, "pub const view_value_")) |start| {
        const end = std.mem.indexOfPos(u8, bundle.types, start, ";") orelse bundle.types.len;

        try std.testing.expect(std.mem.indexOf(u8, bundle.types[start..end], "zx_origin") == null);
    }
}

test "internal List(Object) and List(TaggedUnion) emit flat ZxSlice without per-element pointer boxing" {
    const source =
        \\export type Entry = { id: u64, value: u64 }
        \\export enum Token { Empty, Num(u64) }
        \\export type Input = { seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base_entries: Entry[] = [{ id: 1, value: in.seed }]
        \\    const entries = base_entries.push({ id: 2, value: in.seed + 1 })[0]
        \\    const base_tokens: Token[] = [Token.Empty]
        \\    const tokens = base_tokens.push(Token.Num(in.seed))[0]
        \\    const first_entry: u64 = entries.length > 0 ? entries[0].value : 0
        \\    const first_token: u64 = tokens.length > 0 ? match tokens[0] { Token.Empty => 1, Token.Num(v) => v } : 0
        \\    return first_entry + first_token
        \\}
    ;
    var analysis = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "ZxSlice(*const ") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "ZxSlice(") != null);
}

test "large built object with list field emits unboxed value struct without count cap" {
    const source =
        \\export type Record = { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, items: u64[] }
        \\export type Input = { n: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [in.n]
        \\    const items = base.push(in.n + 1)[0]
        \\    const r: Record = { a: in.n, b: 1, c: 2, d: 3, e: 4, f: 5, items: items }
        \\    return r.a + r.b + r.c + r.d + r.e + r.f + r.items.length
        \\}
    ;
    var analysis = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "pub const value_") != null);
}
