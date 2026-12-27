const std = @import("std");
const lint = @import("lint");

fn expectHas(warnings: []const lint.source.ShortcutWarning, needle: []const u8) !void {
    for (warnings) |item| {
        if (std.mem.indexOf(u8, item.message, needle) != null) return;
    }

    std.debug.print("expected barrel warning containing '{s}', got {d} warnings:\n", .{ needle, warnings.len });

    for (warnings) |item| {
        std.debug.print("  - {s}\n", .{item.message});
    }

    return error.TestExpectedBarrelWarning;
}

test "H-barrel-1: prefer-barrel-import positive and deduplication" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try lint.source.collectBarrelIssues(alloc,
        \\import a from "./sub/a"
        \\import b from "./sub/b"
        \\import c from "./sub/c"
        \\import d from "../sib/d"
        \\import e from "../sib/e"
        \\import f from "@/dir/f"
        \\import g from "@/dir/g"
        \\
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return a(b(c(d(e(f(g(in)))))))
        \\}
    , false);

    try std.testing.expectEqual(@as(usize, 3), positive.len);

    for (positive) |item| {
        try std.testing.expect(std.mem.indexOf(u8, item.message, "prefer-barrel-import") != null);
    }
}

test "H-barrel-1: prefer-barrel-import exemptions (self dir, pure ancestors, package root, natives, bare pkgs, same-target type+value)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const exempt = try lint.source.collectBarrelIssues(alloc,
        \\import bytes from "std:bytes"
        \\import str from "std:string"
        \\import host from "my_host"
        \\import other_host from "other_host"
        \\import a from "./a"
        \\import b from "./b"
        \\import p1 from "../p1"
        \\import p2 from "../p2"
        \\import gp1 from "../../gp1"
        \\import gp2 from "../../gp2"
        \\import r1 from "@/r1"
        \\import r2 from "@/r2"
        \\import subVal from "./sub/item"
        \\
        \\import type { ItemType } from "./sub/item.zx"
        \\
        \\export type Input = ItemType
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return a(b(p1(p2(gp1(gp2(r1(r2(subVal(in)))))))))
        \\}
    , false);

    try std.testing.expectEqual(@as(usize, 0), exempt.len);
}

test "H-barrel-1: explicit /index and self-import checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const explicit = try lint.source.collectBarrelIssues(alloc,
        \\import a from "../index"
        \\import b from "./sub/index"
        \\import c from "@/foo/index"
        \\import d from "./other/index.zx"
        \\import ok from "../core/bytes/index/model"
        \\
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return a(b(c(d(ok(in)))))
        \\}
    , false);

    try std.testing.expectEqual(@as(usize, 4), explicit.len);

    for (explicit) |item| {
        try std.testing.expect(std.mem.indexOf(u8, item.message, "barrel-explicit-index") != null);
    }

    const self_imports = try lint.source.collectBarrelIssues(alloc,
        \\import a from "."
        \\import b from "./"
        \\import c from "./index"
        \\import d from "./index.zx"
        \\
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return a(b(c(d(in))))
        \\}
    , false);

    try std.testing.expectEqual(@as(usize, 4), self_imports.len);

    for (self_imports) |item| {
        try std.testing.expect(std.mem.indexOf(u8, item.message, "barrel-self-import") != null);
    }
}

test "H-barrel-1: index.zx local-exports-only and min-sources rules" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const valid = try lint.source.collectBarrelIssues(alloc,
        \\export { default as alpha } from "./alpha"
        \\export { default as beta } from "./sub/beta"
        \\export type { AlphaModel } from "./alpha"
    , true);

    try std.testing.expectEqual(@as(usize, 0), valid.len);

    const external_bad = try lint.source.collectBarrelIssues(alloc,
        \\export { readFile } from "std:fs"
        \\export { hostFn } from "host_mod"
        \\export { parentFn } from "../parent"
        \\export { rootFn } from "@/root"
        \\export { escapeFn } from "./../escape"
    , true);

    try std.testing.expectEqual(@as(usize, 6), external_bad.len);
    try expectHas(external_bad, "barrel-local-exports-only");
    try expectHas(external_bad, "barrel-min-sources");

    const one_source = try lint.source.collectBarrelIssues(alloc,
        \\export { default as alpha } from "./alpha"
        \\export type { AlphaModel } from "./alpha.zx"
    , true);

    try std.testing.expectEqual(@as(usize, 1), one_source.len);
    try expectHas(one_source, "barrel-min-sources");

    const zero_sources = try lint.source.collectBarrelIssues(alloc, "export type Empty = u64", true);

    try std.testing.expectEqual(@as(usize, 1), zero_sources.len);
    try expectHas(zero_sources, "barrel-min-sources");

    const deep = try lint.source.collectDeepRelativeImports(alloc,
        \\import deep from "../../../root/helper"
        \\
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return deep(in)
        \\}
    );

    try std.testing.expectEqual(@as(usize, 1), deep.len);
    try expectHas(deep, "replace >=3-level relative path with ^<dir>/, ..N/, or @/");
}
