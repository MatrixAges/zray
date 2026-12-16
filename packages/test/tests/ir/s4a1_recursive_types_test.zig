const std = @import("std");
const compiler = @import("compiler");
const ir = compiler.ir;

fn scalar(value: ir.Scalar) ir.TypeId {
    return @fromBackingInt(@intCast(@backingInt(value)));
}

fn id(value: usize) ir.TypeId {
    return @fromBackingInt(@intCast(value));
}

fn validateTable(table: ir.TypeTable, expected_valid: bool) !void {
    try std.testing.expect(table.validStructure());

    const program: ir.Program = .{
        .file_name = "s4a1_validation.zx",
        .types = table,
        .symbols = .{},
        .expressions = .{},
        .input_type = scalar(.void),
        .output_type = scalar(.void),
        .body = .{},
        .type_only = true,
    };

    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const issue = try compiler.validateIr(failing.allocator(), program);

    try std.testing.expectEqual(expected_valid, issue == null);
    try std.testing.expect(!failing.has_induced_failure);
}

fn addScalars(storage: *ir.TypeStorage) !void {
    for (std.enums.values(ir.Scalar)) |value| _ = try storage.append(std.testing.allocator, .{ .scalar = value });
}

fn expectAnalyzeFailure(sources: []const compiler.project.Source, expected_substr: []const u8) !void {
    var result = try compiler.project.analyze(std.testing.allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.type_mismatch, result.value.diagnostic.code);

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print("unexpected diagnostic message: {s} (wanted substring {s})\n", .{ result.value.diagnostic.message, expected_substr });

        return error.TestUnexpectedDiagnostic;
    }
}

fn expectCompileValidZig(sources: []const compiler.project.Source) !void {
    const allocator = std.testing.allocator;
    var analysis = try compiler.project.analyze(allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected diagnostic: {t}: {s}\n", .{ analysis.value.diagnostic.code, analysis.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    const zsrc = try allocator.allocSentinel(u8, bundle.source.len, 0);

    @memcpy(zsrc, bundle.source);
    defer allocator.free(zsrc);

    var ast = try std.zig.Ast.parse(allocator, zsrc, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig source:\n{s}\n", .{zsrc});

        return error.TestInvalidEmittedZig;
    }

    const standalone = try compiler.zig.emit(allocator, analysis.value.ir);

    defer allocator.free(standalone);

    const standalone_zsrc = try allocator.allocSentinel(u8, standalone.len, 0);

    @memcpy(standalone_zsrc, standalone);
    defer allocator.free(standalone_zsrc);

    var standalone_ast = try std.zig.Ast.parse(allocator, standalone_zsrc, .{ .mode = .zig });

    defer standalone_ast.deinit(allocator);

    if (standalone_ast.errors.len != 0) {
        std.debug.print("emitted invalid standalone zig source:\n{s}\n", .{standalone_zsrc});

        return error.TestInvalidEmittedZig;
    }

    var library = try compiler.library.link(allocator, &.{.{ .name = "test_pkg", .analysis = &analysis }});

    defer library.deinit();

    const encoded = try compiler.library.codec.encode(allocator, &library);

    defer allocator.free(encoded);

    var decoded = try compiler.library.codec.decode(allocator, encoded);

    defer decoded.deinit();

    const linked_ir = try decoded.module(0);

    try std.testing.expect(try compiler.validateIr(allocator, linked_ir) == null);
}

test "S4-A1 IR validation accepts slice-guarded recursive TaggedUnion and Object" {
    var storage: ir.TypeStorage = .{};

    defer storage.deinit(std.testing.allocator);

    try addScalars(&storage);

    const tree_id = storage.count();
    const tree_list_id = tree_id + 1;
    _ = try storage.append(std.testing.allocator, .{ .object = .{ .names = &.{ "children", "value" }, .types = &.{ @intCast(tree_list_id), @intCast(@backingInt(ir.Scalar.i64)) }, .len = 2 } });
    _ = try storage.append(std.testing.allocator, .{ .list = id(tree_id) });

    try validateTable(storage.view(), true);

    const union_id = storage.count();
    const union_list_id = union_id + 1;
    _ = try storage.append(std.testing.allocator, .{ .tagged_union = .{ .name = "Node", .variants = .{ .names = &.{ "Empty", "Items" }, .types = &.{ @intCast(@backingInt(ir.Scalar.void)), @intCast(union_list_id) }, .len = 2 } } });
    _ = try storage.append(std.testing.allocator, .{ .list = id(union_id) });

    try validateTable(storage.view(), true);
}

test "S4-A1 IR validation rejects direct and optional-wrapped value cycles" {
    {
        var storage: ir.TypeStorage = .{};

        defer storage.deinit(std.testing.allocator);

        try addScalars(&storage);

        const obj = storage.count();
        _ = try storage.append(std.testing.allocator, .{ .object = .{ .names = &.{"next"}, .types = &.{@intCast(obj)}, .len = 1 } });

        try validateTable(storage.view(), false);
    }

    {
        var storage: ir.TypeStorage = .{};

        defer storage.deinit(std.testing.allocator);

        try addScalars(&storage);

        const u = storage.count();
        _ = try storage.append(std.testing.allocator, .{ .tagged_union = .{ .name = "Bad", .variants = .{ .names = &.{ "Unit", "Self" }, .types = &.{ 0, @intCast(u) }, .len = 2 } } });

        try validateTable(storage.view(), false);
    }

    {
        var storage: ir.TypeStorage = .{};

        defer storage.deinit(std.testing.allocator);

        try addScalars(&storage);

        const obj = storage.count();
        const opt = obj + 1;
        _ = try storage.append(std.testing.allocator, .{ .object = .{ .names = &.{"next"}, .types = &.{@intCast(opt)}, .len = 1 } });
        _ = try storage.append(std.testing.allocator, .{ .optional = id(obj) });

        try validateTable(storage.view(), false);
    }

    {
        var storage: ir.TypeStorage = .{};

        defer storage.deinit(std.testing.allocator);

        try addScalars(&storage);

        const a = storage.count();
        const b = a + 1;
        _ = try storage.append(std.testing.allocator, .{ .object = .{ .names = &.{"b"}, .types = &.{@intCast(b)}, .len = 1 } });
        _ = try storage.append(std.testing.allocator, .{ .object = .{ .names = &.{"a"}, .types = &.{@intCast(a)}, .len = 1 } });

        try validateTable(storage.view(), false);
    }
}

test "S4-A1 diagnostics reject infinite-size nominal value cycles and non-nominal recursive aliases" {
    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type Bad = { next: Bad }
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type has infinite size");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export enum Bad { Leaf, Node(Bad) }
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type has infinite size");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type BadOpt = { next: BadOpt? }
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type has infinite size");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type A = { b: B }
        \\export type B = { a: A }
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type has infinite size");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export enum E { Empty, Next(T) }
        \\export type T = E
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type has infinite size");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type Loop = Loop
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type aliases are not supported");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type ListAlias = ListAlias[]
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type aliases are not supported");

    try expectAnalyzeFailure(&.{.{
        .path = "main.zx",
        .source =
        \\export type A = B
        \\export type B = A
        \\export type Input = u32
        \\export type Output = u32
        \\export default function (in: Input): Output { return in }
        ,
    }}, "recursive type aliases are not supported");
}

test "S4-A1 compiles reverse-order JsonValue/JsonEntry, Tree, mutual recursion, and multi-module merge" {
    try expectCompileValidZig(&.{.{
        .path = "main.zx",
        .source =
        \\export type JsonEntry = { key: string, value: JsonValue }
        \\export enum JsonValue {
        \\    Null,
        \\    Bool(bool),
        \\    Number(i64),
        \\    String(string),
        \\    Array(JsonValue[]),
        \\    Object(JsonEntry[]),
        \\}
        \\export type Input = JsonValue
        \\export type Output = i64
        \\export default function eval(in: Input): Output {
        \\    return match in {
        \\        JsonValue.Null => 0,
        \\        JsonValue.Bool(b) => b ? 1 : 0,
        \\        JsonValue.Number(n) => n,
        \\        JsonValue.String(_) => 2,
        \\        JsonValue.Array(items) => items.reduce((acc, x) => acc + eval(x), 0)[1],
        \\        JsonValue.Object(entries) => entries.reduce((acc, e) => acc + eval(e.value), 0)[1],
        \\    }
        \\}
        ,
    }});

    try expectCompileValidZig(&.{
        .{
            .path = "types.zx",
            .source =
            \\export type JsonEntry = { key: string, value: JsonValue }
            \\export enum JsonValue {
            \\    Null,
            \\    Number(i64),
            \\    Array(JsonValue[]),
            \\    Object(JsonEntry[]),
            \\}
            \\export type Tree = { value: i64, children: Tree[] }
            ,
        },
        .{
            .path = "eval_a.zx",
            .source =
            \\import { JsonValue } from "./types"
            \\import type { JsonEntry } from "./types"
            \\export type Input = JsonValue
            \\export type Output = i64
            \\export default function sumJson(in: Input): Output {
            \\    return match in {
            \\        JsonValue.Null => 0,
            \\        JsonValue.Number(n) => n,
            \\        JsonValue.Array(items) => items.reduce((acc, x) => acc + sumJson(x), 0)[1],
            \\        JsonValue.Object(entries) => entries.reduce((acc, e) => acc + sumJson(e.value), 0)[1],
            \\    }
            \\}
            ,
        },
        .{
            .path = "eval_b.zx",
            .source =
            \\import type { Tree } from "./types"
            \\export type Input = Tree
            \\export type Output = i64
            \\export default function sumTree(in: Input): Output {
            \\    return in.children.reduce((acc, c) => acc + sumTree(c), in.value)[1]
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import evalA from "./eval_a"
            \\import evalB from "./eval_b"
            \\import { JsonValue } from "./types"
            \\import type { JsonEntry, Tree } from "./types"
            \\export type Input = i64
            \\export type Output = i64
            \\export default function (in: Input): Output {
            \\    const entry: JsonEntry = { key: "k", value: JsonValue.Number(in) }
            \\    const j = JsonValue.Object([entry])
            \\    const leaf: Tree = { value: in, children: [] }
            \\    const root: Tree = { value: 10, children: [leaf] }
            \\    return evalA(j) + evalB(root)
            \\}
            ,
        },
    });
}
