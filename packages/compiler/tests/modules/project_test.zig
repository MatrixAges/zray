const std = @import("std");
const frontend = @import("compiler");
const allocation_testing = @import("../support/allocation_testing.zig");
const project = frontend.project;

fn valid(sources: []const project.Source, entry: []const u8) !void {
    var result = try project.analyze(std.testing.allocator, sources, .{ .entry = entry, .root_dir = "/project" });

    defer result.deinit();

    if (result.value == .diagnostic) std.debug.print("{s}\n", .{result.value.diagnostic.message});
    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try frontend.validateIr(std.testing.allocator, result.value.ir) == null);
}

test "modules: imported pure types share the canonical type registry" {
    try valid(&.{
        .{ .path = "types.zx", .source = "export type Value = { amount: u64 }\n" },
        .{ .path = "main.zx", .source = "import type { Value } from \"./types\"\n export type Input = Value\n export type Output = Value\n export default function (in: Input): Output { return in }" },
    }, "main.zx");
}

test "modules: type imports reuse an executable module interface" {
    try valid(&.{
        .{ .path = "main.zx", .source = "import type { Input } from \"./dep\"\n export type Value = Input\n" },
        .{ .path = "dep.zx", .source = "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }" },
    }, "main.zx");
}

test "modules: default function imports compose with alias paths" {
    try valid(&.{
        .{ .path = "add.zx", .source = "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in + 1 }" },
        .{ .path = "nested/main.zx", .source = "import addOne from \"@/add\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return addOne(in) }" },
    }, "nested/main.zx");
}

test "modules: imported enums are static names" {
    try valid(&.{
        .{ .path = "types.zx", .source = "export enum Mode { On, Off }" },
        .{ .path = "main.zx", .source = "import { Mode } from \"./types\"\n export type Input = bool\n export type Output = Mode\n export default function (in: Input): Output { return in ? Mode.On : Mode.Off }" },
    }, "main.zx");
}

test "modules: unused cyclic imports are rejected" {
    var result = try project.analyze(std.testing.allocator, &.{
        .{ .path = "a.zx", .source = "import type { B } from \"./b\"\n export type A = u64\n" },
        .{ .path = "b.zx", .source = "import type { A } from \"./a\"\n export type B = u64\n" },
    }, .{ .entry = "a.zx" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqualStrings("module", @tagName(result.value.diagnostic.code));
}

test "modules: dependency diagnostics identify their source" {
    var result = try project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = "import type { Bad } from \"./bad\"\n export type Value = Bad\n" },
        .{ .path = "bad.zx", .source = "export type Bad = Missing\n" },
    }, .{ .entry = "main.zx" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(@as(?usize, 1), result.value.diagnostic.source_index);
}

test "modules: unregistered native capabilities are rejected" {
    var result = try project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = "import readFile from \"zig:fs.readFile\"\n export type Input = void\n export type Output = void\n export default function (in: Input): Output { return }" }}, .{ .entry = "main.zx" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqualStrings("capability", @tagName(result.value.diagnostic.code));
}

test "modules: void Input permits a call without arguments" {
    try valid(&.{
        .{ .path = "value.zx", .source = "export type Input = void\n export type Output = u64\n export default function (in: Input): Output { return 9 }" },
        .{ .path = "main.zx", .source = "import value from \"./value\"\n export type Input = void\n export type Output = u64\n export default function (in: Input): Output { return value() }" },
    }, "main.zx");
}

fn projectAllocationFailures(allocator: std.mem.Allocator) !void {
    var result = try project.analyze(allocator, &.{
        .{ .path = "value.zx", .source = "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in + 1 }" },
        .{ .path = "main.zx", .source = "import value from \"./value\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return value(in) }" },
    }, .{ .entry = "main.zx" });

    defer result.deinit();

    try std.testing.expect(result.value == .ir);
}

test "modules: allocation failures release parsed dependency arenas" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, projectAllocationFailures, .{});
}

test "modules: shared native interface preserves cache index after normalization" {
    const basic_decl = "export enum Mode {\n    First,\n    Second\n}\n\nexport declare function flip(input: Mode): Mode throws \n";
    const mixed_decl = "export enum Mode {\n    First,\n    Second\n}\n\nexport declare function flip(input: Mode): Mode throws { ZetaFailure, NativeFailure }\n";

    var first = try project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = "import { Mode } from \"zig:choice\"\nexport type S = { value: u64, enabled: bool, mode: Mode }\n" },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{ .specifier = "zig:choice", .path = "choice.d.zx", .source = basic_decl, .module = "choice" }},
    });

    defer first.deinit();

    try std.testing.expect(first.value == .ir);

    var second = try project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = "import native from \"zig:choice\"\nimport { Mode } from \"zig:choice\"\nexport type Input = Mode\nexport type Output = Mode\nexport default function (in: Input): Output { return native.flip(in) }\n" },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{ .specifier = "zig:choice", .path = "choice.d.zx", .source = mixed_decl, .module = "choice" }},
        .context = .{ .types = first.value.ir.types, .nominal_types = first.nominal_types },
    });

    defer second.deinit();

    try std.testing.expect(second.value == .ir);
}

test "modules: unreferenced.scanZxExports collects non-Input/Output exports, skips re-exports/comments/strings, and marks self_used" {
    const src =
        \\// export const comment_ignored: u64 = 1
        \\import { keep } from "./dep"
        \\export { keep } from "./dep"
        \\export * from "./wild"
        \\const text = "export const string_ignored: u64 = 2"
        \\export const dead_const: u64 = 3
        \\export const self_const: u64 = 4
        \\export type Input = u64
        \\export type Output = u64
        \\export type UnusedType = { a: u64 }
        \\export enum UnusedMode { Fast, Slow }
        \\export default function (in: Input): Output {
        \\    return in + self_const
        \\}
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const found = try project.unreferenced.scanZxExports(arena.allocator(), std.testing.allocator, "a.zx", src);

    try std.testing.expectEqual(@as(usize, 4), found.len);
    try std.testing.expectEqualStrings("dead_const", found[0].name);
    try std.testing.expectEqual(project.unreferenced.ExportKind.constant, found[0].kind);
    try std.testing.expect(!found[0].self_used);
    try std.testing.expectEqualStrings("self_const", found[1].name);
    try std.testing.expect(found[1].self_used);
    try std.testing.expectEqualStrings("UnusedType", found[2].name);
    try std.testing.expectEqual(project.unreferenced.ExportKind.@"type", found[2].kind);
    try std.testing.expectEqualStrings("UnusedMode", found[3].name);
    try std.testing.expectEqual(project.unreferenced.ExportKind.enumeration, found[3].kind);
}

test "modules: semantic cache roundtrip preserves top-level constant arrays" {
    const allocator = std.testing.allocator;

    const sources = [_]project.Source{
        .{
            .path = "consts.zx",
            .source =
                \\export enum Color { Red, Green, Blue }
                \\export const bytes_table: u8[] = [0x00, 0x7f, 0xff]
                \\export const alias_table: u8[] = bytes_table
                \\export const empty_u8: u8[] = []
                \\export const names_table: string[] = ["alpha", "beta"]
                \\export const colors_table: Color[] = [Color.Red, Color.Blue]
            ,
        },
        .{
            .path = "main.zx",
            .source =
                \\import { Color, bytes_table, alias_table, empty_u8, names_table, colors_table } from "./consts"
                \\export type Input = u64
                \\export type Output = { b: u8, a: u8, empty_len: u64, name: string, same_color: bool }
                \\export default function (in: Input): Output {
                \\    return {
                \\        b: bytes_table[in & 1],
                \\        a: alias_table[2],
                \\        empty_len: empty_u8.length,
                \\        name: names_table[1],
                \\        same_color: colors_table[0] == Color.Red
                \\    }
                \\}
            ,
        },
    };

    const options = project.Options{ .entry = "main.zx", .root_dir = "/project" };
    // 1. Incremental SemanticCache roundtrip
    var cache = project.SemanticCache.init(allocator);

    defer cache.deinit();

    {
        var first = try project.analyzeIncremental(allocator, &sources, options, &cache);

        defer first.deinit();

        try std.testing.expect(first.value == .ir);
        try std.testing.expect(try frontend.validateIr(allocator, first.value.ir) == null);
    }

    {
        var second = try project.analyzeIncremental(allocator, &sources, options, &cache);

        defer second.deinit();

        try std.testing.expect(second.value == .ir);
        try std.testing.expect(cache.reused > 0);
        try std.testing.expect(try frontend.validateIr(allocator, second.value.ir) == null);
    }

    // 2. Binary semantic cache codec encode/decode + relink roundtrip
    var decoded: [2]project.SemanticCache.codec.Decoded = undefined;
    var count: usize = 0;

    defer for (decoded[0..count]) |*item| item.result.deinit();

    const context = try project.SemanticCache.contextDigest(allocator, .{});
    const identity = @as([32]u8, @splat(0x42));

    {
        var analysis = try project.analyze(allocator, &sources, options);

        defer analysis.deinit();

        try std.testing.expect(analysis.value == .ir);

        for (&decoded, 0..) |*slot, index| {
            var artifact = try project.artifact.extract(allocator, &analysis, index);

            defer artifact.deinit();

            const bytes = try project.SemanticCache.codec.encode(allocator, artifact.value, context, identity);

            defer allocator.free(bytes);

            slot.* = try project.SemanticCache.codec.decode(allocator, bytes, identity);
            count += 1;
        }
    }

    var modules: [2]project.artifact.Module = .{ decoded[0].result.value, decoded[1].result.value };
    var linked = try project.artifact.linker.link(allocator, &modules, "/project/main.zx");

    defer linked.deinit();

    try std.testing.expect(try frontend.validateIr(allocator, linked.program) == null);
}

test "modules: .const.zx imports resolve without the .zx extension and reject explicit .zx" {
    try valid(&.{
        .{ .path = "lut.const.zx", .source = "export const table: u64[] = [0x1, 0x2, 0x3, 0x4]\n" },
        .{ .path = "main.zx", .source = "import { table } from \"./lut.const\"\nexport type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output {\n    return table[in & 3]\n}\n" },
    }, "main.zx");

    var rejected = try project.analyze(std.testing.allocator, &.{
        .{ .path = "lut.const.zx", .source = "export const table: u64[] = [0x1, 0x2, 0x3, 0x4]\n" },
        .{ .path = "main.zx", .source = "import { table } from \"./lut.const.zx\"\nexport type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output {\n    return table[in & 3]\n}\n" },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer rejected.deinit();

    try std.testing.expect(rejected.value == .diagnostic);
    try std.testing.expectEqualStrings("module", @tagName(rejected.value.diagnostic.code));
}

test "modules: cross-module ZX artifact preserves Map.values, Map.keys, and Set.values" {
    try valid(&.{
        .{
            .path = "helper.zx",
            .source =
                \\export type Input = { m: Map<string, u64>, s: Set<u32> }
                \\export type Output = { vals: u64[], keys: string[], svals: u32[] }
                \\export default function (in: Input): Output {
                \\    return { vals: in.m.values, keys: in.m.keys, svals: in.s.values }
                \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
                \\import helper from "./helper"
                \\export type Input = { m: Map<string, u64>, s: Set<u32> }
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    const out = helper(in)
                \\    return out.vals.length + out.keys.length + out.svals.length
                \\}
            ,
        },
    }, "main.zx");
}

test "modules: DX-142 multi-named export functions without default support named and namespace imports" {
    try valid(&.{
        .{
            .path = "lib.zx",
            .source =
                \\export function zero(): u64 {
                \\    return 0
                \\}
                \\export function inc(x: u64): u64 {
                \\    return x + 1
                \\}
                \\export function addDouble(a: u64, b: u64): u64 {
                \\    return inc(a) + double(b)
                \\}
                \\function double(x: u64): u64 {
                \\    return x * 2
                \\}
            ,
        },
        .{
            .path = "by_name.zx",
            .source =
                \\import { addDouble, inc, zero } from "./lib"
                \\export type Input = u64
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    return zero() + inc(in) + addDouble(in, 2)
                \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
                \\import byName from "./by_name"
                \\import lib from "./lib"
                \\export type Input = u64
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    return byName(in) + lib.zero() + lib.inc(in) + lib.addDouble(in, 3)
                \\}
            ,
        },
    }, "main.zx");
}

test "modules: DX-142 export default coexists with export functions before and after default" {
    try valid(&.{
        .{
            .path = "lib.zx",
            .source =
                \\export type Input = u64
                \\export type Output = u64
                \\export function beforeDefault(x: u64): u64 {
                \\    return x + 10
                \\}
                \\export default function (in: Input): Output {
                \\    return beforeDefault(in) + afterDefault(in)
                \\}
                \\export function afterDefault(x: u64): u64 {
                \\    return x + 20
                \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
                \\import compute from "./lib"
                \\import { afterDefault, beforeDefault } from "./lib"
                \\export type Input = u64
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    return compute(in) + beforeDefault(in) + afterDefault(in)
                \\}
            ,
        },
    }, "main.zx");
}

test "modules: DX-142 barrel index.zx supports named and wildcard re-exports of export functions" {
    try valid(&.{
        .{
            .path = "lib.zx",
            .source =
                \\export function add(a: u64, b: u64): u64 {
                \\    return a + b
                \\}
                \\export function mul(a: u64, b: u64): u64 {
                \\    return a * b
                \\}
            ,
        },
        .{
            .path = "named_barrel/index.zx",
            .source = "export { add, mul } from \"../lib\"\n",
        },
        .{
            .path = "star_barrel/index.zx",
            .source = "export * from \"../lib\"\n",
        },
        .{
            .path = "main.zx",
            .source =
                \\import { add, mul } from "./named_barrel"
                \\import star from "./star_barrel"
                \\export type Input = u64
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    return add(in, 1) + mul(in, 2) + star.add(in, 3) + star.mul(in, 4)
                \\}
            ,
        },
    }, "main.zx");
}

test "modules: DX-142 cross-module mut parameter, generic, and capability-using export functions" {
    try valid(&.{
        .{
            .path = "lib.zx",
            .source =
                \\import clock from "std:time"
                \\export function pushItem(mut items: u32[], v: u32): void {
                \\    items = items.push(v).value
                \\}
                \\export function pickFirst<T>(a: T, b: T): T {
                \\    return a
                \\}
                \\export function nowPlus(offset: u64): u64 {
                \\    return offset + clock.monotonicNs()
                \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
                \\import { nowPlus, pickFirst, pushItem } from "./lib"
                \\export type Input = { v: u32, a: u64, b: u64 }
                \\export type Output = u64
                \\export default function (in: Input): Output {
                \\    const seed: u32[] = []
                \\    mut items = seed
                \\    pushItem(mut items, in.v)
                \\    const chosen = pickFirst(in.a, in.b)
                \\    const label = pickFirst("ok", "no")
                \\    return items.length + chosen + label.length + nowPlus(1)
                \\}
            ,
        },
    }, "main.zx");
}
