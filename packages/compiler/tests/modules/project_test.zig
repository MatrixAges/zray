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
