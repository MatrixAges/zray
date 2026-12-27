const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const f = @import("fixture.zig");

fn expectSpacing(source: []const u8, message: []const u8) !void {
    var result = try compiler.parse(std.testing.allocator, source, "imports.zx");

    defer result.deinit();

    try std.testing.expect(result.value == .parsed);

    const input = result.value.parsed;

    const diagnostic = try lint.source.check(std.testing.allocator, .{
        .source = input.source,
        .comments = input.lexed.comments,
        .program = input.ast,
    }) orelse return error.MissingDiagnostic;

    try std.testing.expectEqual(.spacing, diagnostic.code);
    try std.testing.expectEqualStrings(message, diagnostic.message);
    try std.testing.expect(diagnostic.span.start < diagnostic.span.end);
    try std.testing.expect(diagnostic.span.end <= source.len);
}

test "spacing identifies an out-of-order import block" {
    try expectSpacing(
        "import zeta from \"./zeta\"\nimport alpha from \"./alpha\"\n\n" ++ f.body,
        "import order or grouping does not match built-in rules; run zxc format",
    );
}

test "spacing distinguishes missing and extra blank lines between top-level declarations" {
    const input = "export type Input = u64";
    const rest = "export type Output = u64\n\nexport default function (in: Input): Output {\n    return in\n}\n";

    try expectSpacing(
        input ++ "\n" ++ rest,
        "missing blank line between top-level declarations; run zxc format",
    );

    try expectSpacing(
        input ++ "\n\n\n" ++ rest,
        "unexpected blank line between top-level declarations; run zxc format",
    );
}

test "spacing distinguishes missing and extra blank lines in a block body" {
    try expectSpacing(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.is_zero) {
        \\        return 1
        \\    }
        \\    return in
        \\}
    , "missing blank line in block body; run zxc format");

    try expectSpacing(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\
        \\    return in
        \\}
    , "unexpected blank line in block body; run zxc format");
}

test "every permutation of seven representative import categories has one canonical output" {
    const selected = [_]usize{ 0, 1, 2, 3, 4, 5, 11 };
    const expected = "import stdFn from \"std:zeta\"\nimport zigFn from \"zig:zeta\"\nimport cFn from \"c:zeta\"\nimport packageFn from \"zeta\"\n\nimport { Mode } from \"@/mode\"\n\nimport localFn from \"./zeta\"\n\nimport type { LocalType } from \"./zeta\"\n\n" ++ f.body;
    var order = [_]usize{ 0, 1, 2, 3, 4, 5, 6 };
    var count: usize = 0;

    while (true) {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

        defer arena.deinit();

        const allocator = arena.allocator();
        var source: std.ArrayList(u8) = .empty;

        for (order) |index| {
            try source.appendSlice(allocator, f.declarations[selected[index]].text);
            try source.append(allocator, '\n');
        }

        try source.append(allocator, '\n');
        try source.appendSlice(allocator, f.body);
        try f.check(std.testing.allocator, source.items, expected);

        count += 1;

        if (!nextPermutation(&order)) break;
    }

    try std.testing.expectEqual(@as(usize, 5040), count);
}

test "all ordered category pairs omit empty groups and keep type subcategories" {
    var count: usize = 0;

    for (f.declarations, 0..) |left, left_index| {
        for (f.declarations, 0..) |right, right_index| {
            if (left_index == right_index) continue;

            const first = f.declarations[@min(left_index, right_index)];
            const second = f.declarations[@max(left_index, right_index)];
            const separator: []const u8 = if (first.group == second.group) "\n" else "\n\n";
            const source = try std.fmt.allocPrint(std.testing.allocator, "{s}\n{s}\n\n{s}", .{ left.text, right.text, f.body });

            defer std.testing.allocator.free(source);

            const expected = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}{s}\n\n{s}", .{ first.text, separator, second.text, f.body });

            defer std.testing.allocator.free(expected);

            try f.check(std.testing.allocator, source, expected);

            count += 1;
        }
    }

    try std.testing.expectEqual(@as(usize, 132), count);
}

test "same paths preserve declaration order and named binding order without merging" {
    const source = "import second from \"./same\"\nimport first from \"./same\"\nimport { Zebra, Alpha } from \"./same\"\nimport type { OtherType } from \"./same\"\nimport type { InputType } from \"./same\"\n\n" ++ f.body;
    const expected = "import second from \"./same\"\nimport first from \"./same\"\nimport { Zebra, Alpha } from \"./same\"\n\nimport type { OtherType } from \"./same\"\nimport type { InputType } from \"./same\"\n\n" ++ f.body;

    try f.check(std.testing.allocator, source, expected);
}

test "paths sort by case sensitive UTF8 bytes and scoped packages stay external" {
    const source = "import greek from \"./α\"\nimport accented from \"./É\"\nimport lower from \"./z\"\nimport upper from \"./Z\"\nimport parent from \"../parent\"\nimport root from \"@/root\"\nimport ordinary from \"alpha\"\nimport scoped from \"~scope/zeta\"\n\n" ++ f.body;
    const expected = "import ordinary from \"alpha\"\nimport scoped from \"~scope/zeta\"\n\nimport root from \"@/root\"\n\nimport parent from \"../parent\"\nimport upper from \"./Z\"\nimport lower from \"./z\"\nimport accented from \"./É\"\nimport greek from \"./α\"\n\n" ++ f.body;

    try f.check(std.testing.allocator, source, expected);
}

test "compiler and project entry points reject import order before module analysis" {
    const source = "import zeta from \"./zeta\"\nimport alpha from \"./alpha\"\n\n" ++ f.body;
    const expected = "import alpha from \"./alpha\"\nimport zeta from \"./zeta\"\n\n" ++ f.body;
    const compiled = try compiler.compile(std.testing.allocator, source, "main.zx");

    defer compiled.deinit(std.testing.allocator);

    try std.testing.expect(compiled == .diagnostic);
    try std.testing.expectEqual(.spacing, compiled.diagnostic.code);
    try std.testing.expectEqual(@as(usize, 0), compiled.diagnostic.span.start);
    try std.testing.expectEqual(@as(usize, 53), compiled.diagnostic.span.end);

    var rejected = try compiler.analyzeProject(std.testing.allocator, &.{
        .{ .path = "alpha.zx", .source = f.body },
        .{ .path = "zeta.zx", .source = f.body },
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer rejected.deinit();

    try std.testing.expect(rejected.value == .diagnostic);
    try std.testing.expectEqual(.spacing, rejected.value.diagnostic.code);
    try std.testing.expectEqual(@as(usize, 2), rejected.value.diagnostic.source_index);

    var accepted = try compiler.analyzeProject(std.testing.allocator, &.{
        .{ .path = "alpha.zx", .source = f.body },
        .{ .path = "zeta.zx", .source = f.body },
        .{ .path = "main.zx", .source = expected },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer accepted.deinit();

    try std.testing.expect(accepted.value == .ir);
    try std.testing.expectEqual(@as(usize, 3), accepted.modules.len);
}

test "import prefix declarations hoist to top sorted by name while compat default import stays in value section" {
    const source =
        \\import localFn from "./zeta"
        \\import prefix zebra from "^anc/zeta"
        \\import compatPrefix from "./compat"
        \\import prefix from "./prefix"
        \\import prefix alpha from "./alpha"
        \\import alphaFn from "@alpha/one"
        \\import prefix mid from "pkg/mid"
        \\import stdFn from "std:zeta"
        \\
        \\
    ++ f.body;

    const expected =
        \\import prefix alpha from "./alpha"
        \\import prefix mid from "pkg/mid"
        \\import prefix zebra from "^anc/zeta"
        \\
        \\import stdFn from "std:zeta"
        \\
        \\import alphaFn from "@alpha/one"
        \\
        \\import compatPrefix from "./compat"
        \\import prefix from "./prefix"
        \\import localFn from "./zeta"
        \\
        \\
    ++ f.body;

    try f.check(std.testing.allocator, source, expected);
}

test "new group and subcategory ordering handles ~scope/pkg, @name/, ^dir/, descending ..N/, and type imports" {
    const source =
        \\import type { LocalType } from "./local"
        \\import type { Parent1Type } from "../parent1"
        \\import type { Parent2Type } from "../../parent2"
        \\import type { Up3Type } from "..3/up3"
        \\import type { Up4Type } from "..4/up4"
        \\import type { Up12Type } from "..12/up12"
        \\import type { CaretZetaType } from "^zeta/types"
        \\import type { CaretAncType } from "^anc/types"
        \\import type { PrefixBetaType } from "@beta/types"
        \\import type { PrefixAlphaType } from "@alpha/types"
        \\import type { RootType } from "@/types"
        \\import type { ScopedType } from "~scope/pkg"
        \\import type { PkgType } from "alpha/types"
        \\import type { CType } from "c:zeta"
        \\import type { ZigType } from "zig:zeta"
        \\import type { StdType } from "std:zeta"
        \\import localFn from "./local"
        \\import parent1Fn from "../parent1"
        \\import parent2Fn from "../../parent2"
        \\import up3Fn from "..3/up3"
        \\import up4Fn from "..4/up4"
        \\import up12Fn from "..12/up12"
        \\import caretZetaFn from "^zeta/fn"
        \\import caretAncFn from "^anc/fn"
        \\import prefixBetaFn from "@beta/fn"
        \\import prefixAlphaFn from "@alpha/fn"
        \\import rootFn from "@/fn"
        \\import scopedFn from "~scope/pkg"
        \\import pkgFn from "alpha/fn"
        \\import cFn from "c:zeta"
        \\import zigFn from "zig:zeta"
        \\import stdFn from "std:zeta"
        \\import prefix beta from "./sub_b"
        \\import prefix alpha from "./sub_a"
        \\
        \\
    ++ f.body;

    const expected =
        \\import prefix alpha from "./sub_a"
        \\import prefix beta from "./sub_b"
        \\
        \\import stdFn from "std:zeta"
        \\import zigFn from "zig:zeta"
        \\import cFn from "c:zeta"
        \\import pkgFn from "alpha/fn"
        \\import scopedFn from "~scope/pkg"
        \\
        \\import rootFn from "@/fn"
        \\import prefixAlphaFn from "@alpha/fn"
        \\import prefixBetaFn from "@beta/fn"
        \\import caretAncFn from "^anc/fn"
        \\import caretZetaFn from "^zeta/fn"
        \\
        \\import up12Fn from "..12/up12"
        \\import up4Fn from "..4/up4"
        \\import up3Fn from "..3/up3"
        \\import parent2Fn from "../../parent2"
        \\import parent1Fn from "../parent1"
        \\import localFn from "./local"
        \\
        \\import type { StdType } from "std:zeta"
        \\import type { ZigType } from "zig:zeta"
        \\import type { CType } from "c:zeta"
        \\import type { PkgType } from "alpha/types"
        \\import type { ScopedType } from "~scope/pkg"
        \\import type { RootType } from "@/types"
        \\import type { PrefixAlphaType } from "@alpha/types"
        \\import type { PrefixBetaType } from "@beta/types"
        \\import type { CaretAncType } from "^anc/types"
        \\import type { CaretZetaType } from "^zeta/types"
        \\import type { Up12Type } from "..12/up12"
        \\import type { Up4Type } from "..4/up4"
        \\import type { Up3Type } from "..3/up3"
        \\import type { Parent2Type } from "../../parent2"
        \\import type { Parent1Type } from "../parent1"
        \\import type { LocalType } from "./local"
        \\
        \\
    ++ f.body;

    try f.check(std.testing.allocator, source, expected);
}

test "..1/ and ..2/ paths normalize to ../ and ../../ in single and multi-import sections" {
    try f.check(
        std.testing.allocator,
        "import foo from \"..1/foo\"\n\n" ++ f.body,
        "import foo from \"../foo\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import bar from \"..2/bar\"\n\n" ++ f.body,
        "import bar from \"../../bar\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import prefix p from \"..1/sub\"\n\n" ++ f.body,
        "import prefix p from \"../sub\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import type { T } from \"..2/types\"\n\n" ++ f.body,
        "import type { T } from \"../../types\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import foo from \"..1/foo\"\nimport bar from \"..2/bar\"\nimport alpha2 from \"../../alpha\"\nimport alpha1 from \"../alpha\"\nimport baz from \"..3/baz\"\nimport local from \"./local\"\n\n" ++ f.body,
        "import baz from \"..3/baz\"\nimport alpha2 from \"../../alpha\"\nimport bar from \"../../bar\"\nimport alpha1 from \"../alpha\"\nimport foo from \"../foo\"\nimport local from \"./local\"\n\n" ++ f.body,
    );
}

test ">=3-level relative paths fold to ..N/ and sort ..4/ before ..3/ before ../../ before ../ before ./" {
    try f.check(
        std.testing.allocator,
        "import helper from \"../../../a/b\"\n\n" ++ f.body,
        "import helper from \"..3/a/b\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import base from \"../../../../c\"\n\n" ++ f.body,
        "import base from \"..4/c\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import prefix p from \"../../../sub\"\n\n" ++ f.body,
        "import prefix p from \"..3/sub\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import type { T } from \"../../../../types\"\n\n" ++ f.body,
        "import type { T } from \"..4/types\"\n\n" ++ f.body,
    );

    try f.check(
        std.testing.allocator,
        "import local from \"./local\"\nimport one from \"../one\"\nimport two from \"../../two\"\nimport up3 from \"../../../a/b\"\nimport up4 from \"../../../../c\"\n\n" ++ f.body,
        "import up4 from \"..4/c\"\nimport up3 from \"..3/a/b\"\nimport two from \"../../two\"\nimport one from \"../one\"\nimport local from \"./local\"\n\n" ++ f.body,
    );
}

fn nextPermutation(values: []usize) bool {
    var pivot = values.len - 1;

    while (pivot > 0 and values[pivot - 1] >= values[pivot]) pivot -= 1;
    if (pivot == 0) return false;

    var successor = values.len - 1;

    while (values[successor] <= values[pivot - 1]) successor -= 1;

    std.mem.swap(usize, &values[pivot - 1], &values[successor]);
    std.mem.reverse(usize, values[pivot..]);

    return true;
}
