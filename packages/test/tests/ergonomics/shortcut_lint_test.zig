const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn collectZxSyntax(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    return lint.source.collectSourceShortcuts(allocator, source);
}

fn collectZxSemantic(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    var result = try compiler.analyzeProject(allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("analyzeProject diagnostic ({s}): {s}\n", .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message });
    }

    try std.testing.expect(result.value == .ir);

    const program = result.value.ir;
    var out: std.ArrayList(lint.source.ShortcutWarning) = .empty;

    for (try lint.source.collectSemanticShortcuts(allocator, source, program.expressions, program.body.control.*, program.functions, program.native_modules, program.types)) |item| {
        try out.append(allocator, item);
    }

    for (program.functions.expressions, 0..) |exprs, idx| {
        const file = program.functions.files[idx];
        const base = if (std.mem.indexOfScalar(u8, file, '#')) |hash| file[0..hash] else file;

        if (!std.mem.eql(u8, base, "main.zx")) continue;

        for (try lint.source.collectSemanticShortcuts(allocator, source, exprs, program.functions.control[idx], program.functions, program.native_modules, program.types)) |item| {
            try out.append(allocator, item);
        }
    }

    return out.toOwnedSlice(allocator);
}

fn expectHasMessage(warnings: anytype, needle: []const u8) !void {
    for (warnings) |item| {
        const msg = if (@hasField(@TypeOf(item), "issue")) item.issue.message else item.message;

        if (std.mem.indexOf(u8, msg, needle) != null) return;
    }

    std.debug.print("expected shortcut warning containing '{s}', got {d} warnings:\n", .{ needle, warnings.len });

    for (warnings) |item| {
        const msg = if (@hasField(@TypeOf(item), "issue")) item.issue.message else item.message;

        std.debug.print("  - {s}\n", .{msg});
    }

    return error.TestExpectedShortcutWarning;
}

test "E6 Layer 1: ZX syntax shortcut rules cover all patterns and private functions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const src =
        \\import bytes from "std:bytes"
        \\import floats from "std:float"
        \\import math from "std:math"
        \\import strings from "std:string"
        \\import utils from "std:utils"
        \\
        \\export type Input = {
        \\    xs: u64[],
        \\    m: Map<string, u64>,
        \\    s: string,
        \\    n: u64,
        \\    k: i64,
        \\    f: f64,
        \\    opt: u64?,
        \\    opt_s: string?,
        \\    opt_xs: u64[]?,
        \\    opt_b: bool?,
        \\    opt_t: bool?
        \\}
        \\
        \\export type Output = bool
        \\
        \\function helperCheck(opt: u64?): bool {
        \\    return null != opt
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const a = in.xs.push(10)[0]
        \\    const b = in.xs.pop()[1]
        \\    const c = in.xs.splice(0, 1, [])[0]
        \\    const d = in.xs.append(9)[1]
        \\    const n0 = in.opt == null
        \\    const z0 = in.opt ?? 0
        \\    const e0 = in.opt_s ?? ""
        \\    const e1 = in.opt_xs ?? []
        \\    const b0 = in.opt_b ?? false
        \\    const b1 = in.opt_t ?? true
        \\    const emp0 = in.xs.length == 0
        \\    const emp1 = 0 < in.xs.length
        \\    const emp2 = in.m.size == 0
        \\    const emp3 = in.m.size != 0
        \\    const emp4 = in.s == ""
        \\    const emp5 = in.s != ""
        \\    const sgl = in.xs.length == 1
        \\    const ord0 = in.xs.length > 0 ? in.xs[0] : null
        \\    const ord2 = in.xs.length > 2 ? in.xs[2] : null
        \\    const lst = in.xs.length > 0 ? in.xs[in.xs.length - 1] : null
        \\    const lst_n = in.xs.length >= in.n ? in.xs[in.xs.length - in.n] : null
        \\    const li = in.xs.length > 0 ? in.xs.length - 1 : null
        \\    const tl = in.xs.length > 0 ? in.xs.slice(1, in.xs.length) : []
        \\    const ini = in.xs.length > 0 ? in.xs.slice(0, in.xs.length - 1) : []
        \\    const ev = in.n % 2 == 0
        \\    const od0 = in.n % 2 != 0
        \\    const od1 = in.n % 2 == 1
        \\    const nz0 = in.n == 0
        \\    const nz1 = in.n != 0
        \\    const pos = in.n > 0
        \\    const neg = in.k < 0
        \\    const u0 = utils.isNil(in.opt)
        \\    const u1 = utils.head(in.xs)
        \\    const u2 = utils.drop(in.xs, 1)
        \\    const f0 = floats.isFinite(in.f)
        \\    const f1 = floats.bits(in.f)
        \\    const f2 = math.abs(in.f)
        \\    const f3 = math.sqrt(in.f)
        \\    const s0 = strings.trim(in.s)
        \\    const s1 = bytes.fromText(in.s)
        \\    const ok = a.length > 0 && b != null && c.length > 0 && d < 100
        \\    const ok2 = n0 && z0 == z0 && e0 == e0 && e1 == e1 && b0 == b1
        \\    const ok3 = emp0 && emp1 && emp2 && emp3 && emp4 && emp5 && sgl
        \\    const ok4 = ord0 != ord0 && ord2 != ord2 && lst != lst && lst_n != lst_n
        \\    const ok5 = li != li && tl == ini && ev && od0 && od1 && nz0 && nz1
        \\    const ok6 = pos && neg && u0 && u1 == u1 && u2.length == f1
        \\    const ok7 = f0 && f2 == f3 && s0 == s0 && s1.length > 0
        \\
        \\    return ok && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && helperCheck(in.opt)
        \\}
    ;

    const warnings = try collectZxSyntax(alloc, src);

    try expectHasMessage(warnings, "use .value instead of [0]");
    try expectHasMessage(warnings, "use .part instead of [1]");
    try expectHasMessage(warnings, "use .is_null instead of == null");
    try expectHasMessage(warnings, "use .is_not_null instead of != null");
    try expectHasMessage(warnings, "use .or_zero");
    try expectHasMessage(warnings, "use .or_empty");
    try expectHasMessage(warnings, "use .or_false");
    try expectHasMessage(warnings, "use .or_true");
    try expectHasMessage(warnings, "use .is_empty");
    try expectHasMessage(warnings, "use .is_not_empty");
    try expectHasMessage(warnings, "use .is_single");
    try expectHasMessage(warnings, "use .first");
    try expectHasMessage(warnings, "use .third");
    try expectHasMessage(warnings, "use .last ");
    try expectHasMessage(warnings, "use .last(n)");
    try expectHasMessage(warnings, "use .last_index");
    try expectHasMessage(warnings, "use .tail");
    try expectHasMessage(warnings, "use .init");
    try expectHasMessage(warnings, "use .is_even");
    try expectHasMessage(warnings, "use .is_odd");
    try expectHasMessage(warnings, "use .is_zero");
    try expectHasMessage(warnings, "use .is_not_zero");
    try expectHasMessage(warnings, "use .is_positive");
    try expectHasMessage(warnings, "use .is_negative");
    try expectHasMessage(warnings, "utils.isNil");
    try expectHasMessage(warnings, "utils.head");
    try expectHasMessage(warnings, "utils.drop");
    try expectHasMessage(warnings, "floats.isFinite");
    try expectHasMessage(warnings, "floats.bits");
    try expectHasMessage(warnings, "math.abs");
    try expectHasMessage(warnings, "math.sqrt");
    try expectHasMessage(warnings, "strings.trim");
    try expectHasMessage(warnings, "bytes.fromText");
}

test "E6 Layer 1: RX attribute expressions cover fast_path and compound patterns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const rx_src =
        \\<Module>
        \\    <Args in={{ user: u64?, items: u64[], a: u64?, count: u64 }} out={u64} />
        \\
        \\    <If on={$in.user != null}>
        \\        <Return value={$in.items.length == 0 ? ($in.a ?? 0) : 1} />
        \\    </If>
        \\
        \\    <Return value={$in.count == 0 ? 1 : 2} />
        \\</Module>
    ;

    var parsed = try rx.parseXml(alloc, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    const warnings = try rx_analysis.expression.collectShortcuts(alloc, parsed.value.node, "main.rx");

    try expectHasMessage(warnings, "use .is_not_null instead of != null");
    try expectHasMessage(warnings, "use .is_empty");
    try expectHasMessage(warnings, "use .or_zero");
    try expectHasMessage(warnings, "use .is_zero");
}

test "E6 Layer 2: semantic shortcut rules catch arbitrary tuple indexing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const src =
        \\export type Input = {
        \\    pair: [u64, bool],
        \\    tup: [u64, string, bool]
        \\}
        \\
        \\export type Output = { a: u64, b: bool, c: u64, d: bool }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: in.pair[0],
        \\        b: in.pair[1],
        \\        c: in.tup[0],
        \\        d: in.tup[2]
        \\    }
        \\}
    ;

    const warnings = try collectZxSemantic(alloc, src);

    try expectHasMessage(warnings, "use .value instead of [0] on 2-tuple");
    try expectHasMessage(warnings, "use .part instead of [1] on 2-tuple");
    try expectHasMessage(warnings, "use .first instead of tuple index");
    try expectHasMessage(warnings, "use .third or .last instead of tuple index");
}

test "E6 zero-false-positive and deduplication boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    // Non-nullable array indexing, migrated shortcuts, short !flag, tuple destructuring, non-1 slice, push(v)[1]
    const clean_src =
        \\export type Input = {
        \\    xs: u64[],
        \\    pair: [u64, u64],
        \\    tup: [u64, string, bool],
        \\    flag: bool,
        \\    opt: u64?,
        \\    opt2: u64?,
        \\    s: string,
        \\    n: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [p0, p1] = in.pair
        \\
        \\    const head = in.xs.is_not_empty ? in.xs[0] : 0
        \\    const sliced = in.xs.slice(1, 2)
        \\
        \\    const [next, _] = in.xs.push(1)
        \\
        \\    const t0 = in.tup.first
        \\    const t2 = in.tup.last
        \\    const ok = !in.flag && in.opt.is_not_null
        \\    const txt = in.s.trimmed.bytes
        \\    const chk0 = in.n.is_zero || in.n.is_even || in.opt2.is_null
        \\    const chk1 = in.xs.is_single || in.xs.is_empty
        \\    const chk = chk0 || chk1
        \\    const ready = ok && chk
        \\    const t2_val = t2 ? 1 : 0
        \\    const extra = head + sliced.length + next.length + txt.length
        \\
        \\    if (in.xs.is_not_empty && ready) {
        \\        return in.xs[0] + in.pair.value + in.pair.part + p0 + p1 + t0 + t2_val + extra
        \\    }
        \\
        \\    return in.opt.or_zero
        \\}
    ;

    const clean_syntax = try collectZxSyntax(alloc, clean_src);

    try std.testing.expectEqual(@as(usize, 0), clean_syntax.len);

    const utils_non_one = try collectZxSyntax(alloc,
        \\import utils from "std:utils"
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\export default function (in: Input): Output { return utils.drop(in, 2) }
    );

    try std.testing.expectEqual(@as(usize, 0), utils_non_one.len);

    const clean_semantic = try collectZxSemantic(alloc, clean_src);

    try std.testing.expectEqual(@as(usize, 0), clean_semantic.len);

    // Deduplication: x.length == 0 -> only is_empty (1); n % 2 == 0 -> only is_even (1); bounds-checked last -> only .last (1)
    const dup1 = try collectZxSyntax(alloc,
        \\export type Input = u64[]
        \\export type Output = bool
        \\export default function (in: Input): Output { return in.length == 0 }
    );

    try std.testing.expectEqual(@as(usize, 1), dup1.len);
    try expectHasMessage(dup1, "use .is_empty");

    const dup2 = try collectZxSyntax(alloc,
        \\export type Input = u64
        \\export type Output = bool
        \\export default function (in: Input): Output { return in % 2 == 0 }
    );

    try std.testing.expectEqual(@as(usize, 1), dup2.len);
    try expectHasMessage(dup2, "use .is_even");

    const dup3 = try collectZxSyntax(alloc,
        \\export type Input = u64[]
        \\export type Output = u64?
        \\export default function (in: Input): Output { return in.length > 0 ? in[in.length - 1] : null }
    );

    try std.testing.expectEqual(@as(usize, 1), dup3.len);
    try expectHasMessage(dup3, "use .last");
}

test "deep-relative-import lint flags >=3-level relative imports and ignores shallow or literal strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const dirty = try lint.source.collectDeepRelativeImports(alloc,
        \\import bytes from "std:bytes"
        \\import helper from "../../../a/b"
        \\import two from "../../ok"
        \\import root from "@/c/d"
        \\
        \\export type { Foo } from "../../../../e/f"
        \\
        \\export type Input = string
        \\export type Output = string
        \\export default function (in: Input): Output {
        \\    const ignored = "../../../not/an/import"
        \\    return in.length > 0 ? in : ignored
        \\}
    );

    try std.testing.expectEqual(@as(usize, 2), dirty.len);
    try expectHasMessage(dirty, "replace >=3-level relative path with ^<dir>/, ..N/, or @/");

    const clean = try lint.source.collectDeepRelativeImports(alloc,
        \\import a from "./a"
        \\import b from "../b"
        \\import c from "../../c"
        \\import d from "@/x/y"
        \\
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output { return in }
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);
}

test "H5 semantic lint flags redundant non-optional bool comparisons and preserves bool?" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try collectZxSemantic(alloc,
        \\export type Input = {
        \\    flag: bool
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const a = in.flag == true
        \\    const b = in.flag == false
        \\    const c = in.flag != true
        \\    const d = in.flag != false
        \\    const e = in.flag ? true : false
        \\    const f = in.flag ? false : true
        \\    const first = a && b && c
        \\    const second = d && e && f
        \\
        \\    return first && second
        \\}
    );

    try std.testing.expectEqual(@as(usize, 6), positive.len);
    try expectHasMessage(positive, "redundant boolean comparison");
    try expectHasMessage(positive, "redundant boolean ternary");

    const optional_preserved = try collectZxSemantic(alloc,
        \\export type Input = {
        \\    opt: bool?
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const a = in.opt == true
        \\    const b = in.opt == false
        \\    const c = in.opt != true
        \\    const d = in.opt != false
        \\    const left = a || b
        \\    const right = c || d
        \\
        \\    return left || right
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), optional_preserved.len);
}

test "C2 shortcut lint catches bytes.fromText while allowing string->u8[] and .bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const dirty = try collectZxSyntax(alloc,
        \\import bytes from "std:bytes"
        \\
        \\export type Input = string
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const b = bytes.fromText("world")
        \\    const c = bytes.fromText(in)
        \\
        \\    return bytes.equals(b, c) && c.is_not_empty
        \\}
    );

    try std.testing.expectEqual(@as(usize, 2), dirty.len);
    try expectHasMessage(dirty, "use \"...\" with u8[] target type or .bytes instead of bytes.fromText");
    try expectHasMessage(dirty, "use .bytes instead of bytes.fromText");

    const clean = try collectZxSyntax(alloc,
        \\import bytes from "std:bytes"
        \\
        \\export type Input = string
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const a: u8[] = "hello"
        \\    const b = "world".bytes
        \\    const c = in.bytes
        \\
        \\    return bytes.equals(a, "hello") && bytes.equals(b, c)
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);
}

test "C2 semantic lint flags u8 ASCII byte magic numbers while preserving char literals, hex masks, and u64" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try collectZxSemantic(alloc,
        \\export type Input = u8
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const dash = in == 45
        \\    const digit = in >= 48 && in <= 57
        \\
        \\    const matched: u64 = match in {
        \\        97 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    return (dash || digit) ? sw(in) + matched : 0
        \\}
        \\
        \\function sw(b: u8): u64 {
        \\    switch (b) {
        \\        case 65:
        \\            return 1
        \\        default:
        \\            return 0
        \\    }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 5), positive.len);
    try expectHasMessage(positive, "ASCII byte magic number");

    const negative = try collectZxSemantic(alloc,
        \\export type Input = {
        \\    b: u8,
        \\    n: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const named_space: u8 = 32
        \\    const c = in.b == '-'
        \\    const named = in.b == named_space
        \\    const lf = in.b == 10
        \\    const del = in.b == 127
        \\    const wide = in.n == 48
        \\
        \\    const sw: u64 = match in.n {
        \\        48 => 1,
        \\        _ => 0
        \\    }
        \\
        \\    const opcode: u64 = match in.b {
        \\        0 => 0,
        \\        1 => 1,
        \\        32 => 32,
        \\        _ => 99
        \\    }
        \\
        \\    const left = c || named || lf
        \\    const right = del || wide
        \\
        \\    return (left || right) ? sw + opcode : 0
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), negative.len);
}

test "C3 semantic lint flags integers.narrow(xs.length) paired with push or single-item concat while allowing pure length narrow and append" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try collectZxSemantic(alloc,
        \\import integers from "std:integer"
        \\
        \\export type Input = {
        \\    xs: u64[],
        \\    ys: u64[]
        \\}
        \\
        \\export type Output = {
        \\    xs: u64[],
        \\    ys: u64[],
        \\    id: u32,
        \\    id2: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const id = integers.narrow(in.xs.length)
        \\    const next = in.xs.push(1).value
        \\    const id2 = integers.narrow(in.ys.length)
        \\    const next2 = in.ys.concat([2]).value
        \\
        \\    return {
        \\        xs: next,
        \\        ys: next2,
        \\        id,
        \\        id2
        \\    }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 2), positive.len);
    try expectHasMessage(positive, "use xs.append(v)");

    const negative = try collectZxSemantic(alloc,
        \\import integers from "std:integer"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    xs: u64[],
        \\    id: u32,
        \\    count: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const count = integers.narrow(in.length)
        \\
        \\    const [xs, id] = in.append(1)
        \\
        \\    return { xs, id, count }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), negative.len);

    const self_push = try collectZxSemantic(alloc,
        \\import integers from "std:integer"
        \\
        \\export type Input = u32[]
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    const id: u32 = integers.narrow(in.length)
        \\    const a = in.push(id).value
        \\
        \\    return a.push(integers.narrow(a.length)).value
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), self_push.len);
}

test "C3 semantic lint flags pure linear-search loops while allowing multi-state, parallel-array, strided, and collection methods" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try collectZxSemantic(alloc,
        \\export type Item = {
        \\    name: u64,
        \\    tag: u8
        \\}
        \\
        \\export type Input = {
        \\    items: Item[],
        \\    target: u64
        \\}
        \\
        \\export type Output = {
        \\    has_it: bool,
        \\    at: u64?,
        \\    found_tag: u8?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const has_it = loop({
        \\        index: 0,
        \\        found: false
        \\    }, {
        \\        while: s => !s.found && s.index < in.items.length,
        \\        next: s => {
        \\            s.found = in.items[s.index].name == in.target
        \\            s.index += 1
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    const idx_loop = loop({
        \\        index: 0,
        \\        found: false
        \\    }, {
        \\        while: s => s.index < in.items.length && !s.found,
        \\        next: s => {
        \\            s.found = in.items[s.index].name == in.target
        \\            s.index += 1
        \\        }
        \\    })
        \\
        \\    const none: u8? = null
        \\
        \\    const found_tag = loop({
        \\        index: 0,
        \\        found: none
        \\    }, {
        \\        while: s => s.found.is_null && s.index < in.items.length,
        \\        next: s => {
        \\            if (in.items[s.index].name == in.target) {
        \\                s.found = in.items[s.index].tag
        \\            }
        \\
        \\            s.index += 1
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    return {
        \\        has_it,
        \\        at: idx_loop.found ? idx_loop.index - 1 : null,
        \\        found_tag
        \\    }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 3), positive.len);
    try expectHasMessage(positive, "use .find, .findIndex, .indexOf, .includes, or .some");

    const negative = try collectZxSemantic(alloc,
        \\export type Input = {
        \\    a: u64[],
        \\    b: u64[],
        \\    x: u64,
        \\    y: u64
        \\}
        \\
        \\export type Output = {
        \\    multi: bool,
        \\    parallel: bool,
        \\    strided: bool,
        \\    helper_with_idx: bool,
        \\    modern_has: bool,
        \\    modern_idx: u64?,
        \\    modern_find: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const multi = loop({
        \\        index: 0,
        \\        found: false,
        \\        conflicts: 0
        \\    }, {
        \\        while: s => !s.found && s.index < in.a.length,
        \\        next: s => {
        \\            if (in.a[s.index] == in.x) {
        \\                s.found = true
        \\                s.conflicts += 1
        \\            }
        \\
        \\            s.index += 1
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    const parallel = loop({
        \\        index: 0,
        \\        found: false
        \\    }, {
        \\        while: s => !s.found && s.index < in.a.length,
        \\        next: s => {
        \\            s.found = in.a[s.index] == in.x && in.b[s.index] == in.y
        \\            s.index += 1
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    const strided = loop({
        \\        index: 0,
        \\        found: false
        \\    }, {
        \\        while: s => !s.found && s.index < in.a.length,
        \\        next: s => {
        \\            s.found = in.a[s.index] == in.x
        \\            s.index += 2
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    const helper_with_idx = loop({
        \\        index: 0,
        \\        found: false
        \\    }, {
        \\        while: s => !s.found && s.index < in.a.length,
        \\        next: s => {
        \\            if (in.a[s.index] == in.x && spanOk(in.b, s.index)) {
        \\                s.found = true
        \\            }
        \\            s.index += 1
        \\        },
        \\        return: s => s.found
        \\    })
        \\
        \\    const modern_has = in.a.includes(in.x)
        \\    const modern_idx = in.a.indexOf(in.x)
        \\    const modern_find = in.a.find(v => v == in.x)
        \\
        \\    return {
        \\        multi,
        \\        parallel,
        \\        strided,
        \\        helper_with_idx,
        \\        modern_has,
        \\        modern_idx,
        \\        modern_find
        \\    }
        \\}
        \\
        \\function spanOk(xs: u64[], row: u64): bool {
        \\    return row < xs.length && xs[row].is_positive
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), negative.len);
}

test "Part D-2 syntax shortcut lint flags nested object spreads while allowing valid exceptions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive = try collectZxSyntax(alloc,
        \\export type Leaf = { z: u64 }
        \\export type Mid = { x: u64, y: u64, b: Leaf }
        \\export type Input = { a: Mid, tag: u64 }
        \\export type Output = { two: Input, multi: Input, three: Input }
        \\
        \\export default function (in: Input): Output {
        \\    const two: Input = {
        \\        ...in,
        \\        a: {
        \\            ...in.a,
        \\            x: 1
        \\        }
        \\    }
        \\
        \\    const multi: Input = {
        \\        ...in,
        \\        a: {
        \\            ...in.a,
        \\            x: 1,
        \\            y: 2
        \\        }
        \\    }
        \\
        \\    const three: Input = {
        \\        ...in,
        \\        a: {
        \\            ...in.a,
        \\            b: {
        \\                ...in.a.b,
        \\                z: 3
        \\            }
        \\        }
        \\    }
        \\
        \\    return { two, multi, three }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 4), positive.len);
    try expectHasMessage(positive, "use dot-path object spread");

    const negative = try collectZxSyntax(alloc,
        \\export type Mid = { x: u64, y: u64 }
        \\export type Item = { a: Mid, tag: u64 }
        \\export type Input = { cur: Item, other: Item, extra: Mid }
        \\export type Output = { dot: Item, diff: Item, multi_spread: Item, late_spread: Item, call_recv: Item, conflict: Item }
        \\
        \\function make(x: Item): Item {
        \\    return x
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const dot: Item = { ...in.cur, a.x: 1 }
        \\    const diff: Item = { ...in.cur, a: { ...in.other.a, x: 1 } }
        \\    const multi_spread: Item = { ...in.cur, a: { ...in.cur.a, ...in.extra, x: 1 } }
        \\    const late_spread: Item = { ...in.cur, a: { x: 1, ...in.cur.a } }
        \\    const call_recv: Item = { ...make(in.cur), a: { ...make(in.cur).a, x: 1 } }
        \\    const conflict: Item = { ...in.cur, a: { ...in.cur.a, x: 1 }, a.y: 2 }
        \\
        \\    return { dot, diff, multi_spread, late_spread, call_recv, conflict }
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), negative.len);

    const rx_src =
        \\<Module>
        \\  <Type from="model" as="Model" />
        \\  <Args in="Model.Input" out="Model.Output" />
        \\  <Call fn="run" in={{ ...$in, a: { ...$in.a, x: 1 } }} />
        \\</Module>
    ;
    var parsed = try rx.document.parse(alloc, rx_src, true);

    defer parsed.deinit();

    const rx_issues = try rx_analysis.expression.collectShortcuts(alloc, rx.document.schemaRoot(&parsed), "main.rx");

    try std.testing.expectEqual(@as(usize, 0), rx_issues.len);
}

comptime {
    _ = @import("barrel_lint_test.zig");
}

test "match syntax reports repeated subjects at the pattern and keeps visiting children" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const prefix =
        \\export type Input = { state: { kind: u64 }, xs: u64[], flag: bool }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const value = in.flag
        \\    const x = in.state.kind
        \\    return match
    ;

    inline for (.{
        .{ "value", "value == true" },
        .{ "value", "true == value" },
        .{ "value", "value == false" },
        .{ "value", "false == value" },
        .{ "x", "x == 1" },
        .{ "in.state.kind", "2 == in.state.kind" },
        .{ "x", "x != 1" },
        .{ "x", "1 != x" },
        .{ "x", "x" },
        .{ "in.xs[2]", "in.xs[2] == 1" },
    }) |case| {
        const src = prefix ++ " " ++ case[0] ++ " { " ++ case[1] ++ " => 1, _ => 0 }\n}";
        const issues = try collectZxSyntax(alloc, src);

        try std.testing.expectEqual(@as(usize, 1), issues.len);
        try expectHasMessage(issues, "redundant subject comparison in match arm");

        const span = issues[0].span;

        try std.testing.expectEqualStrings(case[1], src[span.start..span.end]);
    }

    const nested = try collectZxSyntax(alloc, prefix ++ " x { 1 => 2, x => match value { value => 1, _ => 0 }, _ => 0 }\n}");

    try std.testing.expectEqual(@as(usize, 2), nested.len);
}

test "match syntax allows direct values, unrelated guards and distinct paths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const issues = try collectZxSyntax(arena.allocator(),
        \\export type Input = { xs: u64[], flag: bool, x: u64, other: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const value = in.flag
        \\    const x = in.x
        \\    const a = match value { true => 1, false => 0, _ => 2 }
        \\    const b = match x { 1 => 10, 2 => 20, _ => 0 }
        \\    const c = match { value == true => 1, _ => 0 }
        \\    const d = match value { in.other == 1 => 1, _ => 0 }
        \\    const e = match in.x { in.other => 1, 2..4 => 2, _ => 0 }
        \\    const f = match in.xs[2] { in.xs[3] => 1, _ => 0 }
        \\    const g = match mode { Kind.Foo => 1, _ => 0 }
        \\    return a + b + c + d + e + f + g
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), issues.len);
}

test "match semantic suggests a single pure subject once per complete chain" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const src =
        \\export enum Mode {
        \\    Fast,
        \\    Safe
        \\}
        \\
        \\export type Input = {
        \\    mode: u64,
        \\    k: Mode,
        \\    s: string,
        \\    b: u64,
        \\    c: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x = in.mode
        \\    const k = in.k
        \\    const s = in.s
        \\
        \\    const a = match {
        \\        x == 1 => "a",
        \\        x == 2 => "b",
        \\        _ => "c"
        \\    }
        \\
        \\    const b = match {
        \\        1 == x => "a",
        \\        x == 2 => "b",
        \\        _ => "c"
        \\    }
        \\
        \\    const c = match {
        \\        k == Mode.Fast => 1,
        \\        k == Mode.Safe => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const d = match {
        \\        s == "a" => 1,
        \\        s == "b" => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const e = match {
        \\        in.mode == 1 => 1,
        \\        in.mode == 2 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const f = match {
        \\        in.b == x => 1,
        \\        x == in.c => 2,
        \\        3 == x => 3,
        \\        _ => 0
        \\    }
        \\
        \\    return a.length + b.length + c + d + e + f
        \\}
        \\
    ;

    const issues = try collectZxSemantic(arena.allocator(), src);

    try std.testing.expectEqual(@as(usize, 6), issues.len);

    for (issues) |issue| {
        try std.testing.expect(std.mem.indexOf(u8, issue.message, "prefer 'match <subject>") != null);

        const text = src[issue.span.start..issue.span.end];

        try std.testing.expect(std.mem.startsWith(u8, text, "match {"));
        try std.testing.expect(std.mem.endsWith(u8, text, "}"));
    }
}

test "match semantic excludes unsupported types, mixed chains, repeated calls and duplicate integer patterns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const issues = try collectZxSemantic(arena.allocator(),
        \\export type Input = {
        \\    xs: u8[],
        \\    a: u8[],
        \\    b: u8[],
        \\    opt: u64?,
        \\    p: u64?,
        \\    q: u64?,
        \\    x: u64,
        \\    y: u64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x = in.x
        \\
        \\    const a = match {
        \\        in.xs == in.a => 1,
        \\        in.xs == in.b => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const b = match {
        \\        in.opt == in.p => 1,
        \\        in.opt == in.q => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const c = match {
        \\        x == 1 => 1,
        \\        _ => 0
        \\    }
        \\
        \\    const d = match {
        \\        x == 1 && in.flag => 1,
        \\        x == 2 => 2,
        \\        x == 3 => 3,
        \\        _ => 0
        \\    }
        \\
        \\    const e = match {
        \\        x == 1 => 1,
        \\        in.y == 2 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const f = match {
        \\        compute(x) == 1 => 1,
        \\        compute(x) == 2 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const g = match {
        \\        x == 1 => 1,
        \\        x != 2 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const h = match {
        \\        x == 1 => 1,
        \\        1 == x => 2,
        \\        _ => 0
        \\    }
        \\
        \\    const i = match x {
        \\        1 => 1,
        \\        2 => 2,
        \\        _ => 0
        \\    }
        \\
        \\    return a + b + c + d + e + f + g + h + i
        \\}
        \\
        \\function compute(x: u64): u64 {
        \\    return x + 1
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), issues.len);
}

test "EX-3: multiline-binary-expression detects line-wrapped arithmetic, bitwise, and coalesce operators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const expressions = [_][]const u8{
        "a +\n        b",
        "a -\n        b",
        "a *\n        b",
        "a /\n        b",
        "a %\n        b",
        "a +%\n        b",
        "a -%\n        b",
        "a *%\n        b",
        "a -|\n        b",
        "a &\n        b",
        "a |\n        b",
        "a ^\n        b",
        "a <<\n        b",
        "a >>\n        b",
        "opt ??\n        fallback",
        "a +\n        (b + c)",
        "(a + b) +\n        c",
    };

    const header =
        \\export type Input = { a: u64, b: u64, c: u64, opt: u64?, fallback: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const { a, b, c, opt, fallback } = in
        \\
        \\
    ;

    var source: std.ArrayList(u8) = .empty;
    const alloc = arena.allocator();

    try source.appendSlice(alloc, header);

    for (expressions, 0..) |expr, i| {
        try source.print(alloc, "    const value_{d} = {s}\n\n", .{ i, expr });
    }

    try source.appendSlice(alloc, "    return value_0\n}\n");

    const issues = try collectZxSyntax(alloc, source.items);

    try std.testing.expectEqual(expressions.len, issues.len);

    for (expressions) |expr| {
        errdefer std.debug.print("missing warning for {s}\n", .{expr});

        const start = std.mem.indexOf(u8, source.items, expr).?;

        for (issues, 0..) |issue, i| {
            if (issue.span.start < start or issue.span.start >= start + expr.len) continue;

            try expectHasMessage(issues[i..][0..1], "avoid line-wrapped binary expression");

            break;
        } else return error.TestExpectedShortcutWarning;
    }
}

test "EX-3: multiline-binary-expression exempts expression lists, single-line ops, multiline calls, parenthesized lists, logical and comparison ops" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const issues = try collectZxSyntax(arena.allocator(),
        \\export type Input = { a: u64, b: u64, opt1: u64?, opt2: u64?, fallback: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const { a, b, opt1, opt2, fallback } = in
        \\
        \\    const sum = a + b
        \\    const mask = a & b
        \\    const value = opt1 ?? fallback
        \\
        \\    const total = (
        \\        - a
        \\        - add b
        \\    )
        \\
        \\    const flags = (
        \\        - a
        \\        - bit_or b
        \\    )
        \\
        \\    const chosen = (
        \\        - opt1
        \\        - coalesce opt2
        \\        - coalesce fallback
        \\    )
        \\
        \\    const right = a + helper(
        \\        1,
        \\        2,
        \\        3,
        \\        4
        \\    )
        \\
        \\    const left = helper(
        \\        1,
        \\        2,
        \\        3,
        \\        4
        \\    ) + 1
        \\
        \\    const incremented = (
        \\        - a
        \\        - add b
        \\    ) + 1
        \\
        \\    const equal = a ==
        \\        b
        \\
        \\    const different = sum !=
        \\        mask
        \\
        \\    const selected = total + flags + chosen
        \\    const other = right + left + incremented + value
        \\
        \\    return equal || different ? selected : other
        \\}
        \\
        \\function helper(a: u64, b: u64, c: u64, d: u64): u64 {
        \\    return a + b + c + d
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), issues.len);
}

test "null_check exempts mut bind fallback rhs while keeping ordinary coalesce checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const clean = try collectZxSyntax(alloc,
        \\export type Input = {
        \\    keys: string[],
        \\    lists: Map<string, u64[]>,
        \\    counts: Map<string, u64>,
        \\    labels: Map<string, string>,
        \\    flags: Map<string, bool>
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a = loop({ i: 0, m: in.lists }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            const k = in.keys[s.i]
        \\            mut bucket = s.m.get(k) ?? []
        \\            bucket = bucket.push(s.i).value
        \\            s.m = s.m.set(k, bucket).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.length
        \\    })
        \\
        \\    const b = loop({ i: 0, m: in.counts }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            const k = in.keys[s.i]
        \\            mut count = s.m.get(k) ?? 0
        \\            count += 1
        \\            s.m = s.m.set(k, count).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.length
        \\    })
        \\
        \\    const c = loop({ i: 0, m: in.labels }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            const k = in.keys[s.i]
        \\            mut label = s.m.get(k) ?? ""
        \\            label = k
        \\            s.m = s.m.set(k, label).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.length
        \\    })
        \\
        \\    const d = loop({ i: 0, m: in.flags }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            const k = in.keys[s.i]
        \\            mut seen = s.m.get(k) ?? false
        \\            seen = true
        \\            s.m = s.m.set(k, seen).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.length
        \\    })
        \\
        \\    return a + b + c + d
        \\}
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);

    const dirty = try collectZxSyntax(alloc,
        \\export type Input = {
        \\    k: string,
        \\    m: Map<string, u64>,
        \\    lists: Map<string, u64[]>
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const k = in.k
        \\    const m = in.m
        \\    const c = m.get(k) ?? 0
        \\
        \\    return c + pickBucket(in.lists, k).length
        \\}
        \\
        \\function pickBucket(m: Map<string, u64[]>, k: string): u64[] {
        \\    const b = m.get(k) ?? []
        \\
        \\    return b
        \\}
    );

    try std.testing.expectEqual(@as(usize, 2), dirty.len);
    try expectHasMessage(dirty, "use .or_zero");
    try expectHasMessage(dirty, "use .or_empty");
}

fn expectSingleShortcut(alloc: std.mem.Allocator, source: []const u8, expected_msg: []const u8) !void {
    const issues = try collectZxSyntax(alloc, source);

    try std.testing.expectEqual(@as(usize, 1), issues.len);
    try expectHasMessage(issues, expected_msg);
}

test "CL-1: mixed_logical flags unparenthesized && and || while allowing parenthesized expressions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const clean = try collectZxSyntax(alloc,
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const left = (in.a || in.b) && in.c
        \\    const right = in.a || (in.b && in.c)
        \\
        \\    return left && right
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);

    const mixed_msg = "&& cannot be mixed with || without parentheses";

    for ([_][]const u8{
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.a || in.b && in.c
        \\}
        \\
    ,
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.a && in.b || in.c
        \\}
        \\
    }) |bad_src| {
        const parsed = try collectZxSyntax(alloc, bad_src);

        try std.testing.expectEqual(@as(usize, 0), parsed.len);

        var res = try compiler.analyzeProject(alloc, &.{.{ .path = "main.zx", .source = bad_src }}, .{ .entry = "main.zx" });

        defer res.deinit();

        try std.testing.expect(res.value == .diagnostic);
        try std.testing.expectEqual(.syntax, res.value.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, res.value.diagnostic.message, mixed_msg) != null);
    }
}

test "CL-1: match-arm-complex-condition allows inline condition lists and distinguishes multi-term vs single-term diagnostics" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const clean = try collectZxSyntax(alloc,
        \\export type Input = { a: bool, b: bool, c: bool, mode: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const cond_name = in.a && in.b && in.c
        \\
        \\    const from_cond = match {
        \\        in.a && in.b => 1,
        \\        in.a && in.b && in.c => 2,
        \\        (
        \\            - in.a
        \\            - and in.b
        \\        ) => 3,
        \\        cond_name => 4,
        \\        _ => 0
        \\    }
        \\
        \\    const from_val = match in.mode {
        \\        1 => 10,
        \\        2 => 20,
        \\        _ => 0
        \\    }
        \\
        \\    return from_cond + from_val
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);

    const list_msg =
        "match arm condition wraps or exceeds 60 columns; use an inline condition list '( - a - and/or b ) => ...' (flatten items over 60 columns into outer const bindings)";

    const flatten_msg =
        "match arm condition wraps or exceeds 60 columns; flatten into an outer const binding";
    try expectSingleShortcut(alloc,
        \\export type Input = {
        \\    very_long_first_condition_flag: bool,
        \\    very_long_second_condition_flag: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match {
        \\        in.very_long_first_condition_flag && in.very_long_second_condition_flag => 1,
        \\        _ => 0
        \\    }
        \\}
        \\
    , list_msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match {
        \\        in.a &&
        \\            in.b => 1,
        \\        _ => 0
        \\    }
        \\}
        \\
    , list_msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match {
        \\        helper(
        \\            in.a,
        \\            in.b
        \\        ) => 1,
        \\        _ => 0
        \\    }
        \\}
        \\
        \\function helper(a: bool, b: bool): bool {
        \\    return a && b
        \\}
        \\
    , flatten_msg);

    try expectSingleShortcut(alloc,
        \\export type Input = {
        \\    very_long_single_condition_flag_name_that_exceeds_sixty_columns: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match {
        \\        in.very_long_single_condition_flag_name_that_exceeds_sixty_columns => 1,
        \\        _ => 0
        \\    }
        \\}
        \\
    , flatten_msg);
}

test "CL-1: multiline-logical-expression detects line-wrapped operators, slot newlines, and dedups chains" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    const msg = "avoid line-wrapped logical expression";

    try expectSingleShortcut(alloc,
        \\export type Input = { a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const equal = in.a ==
        \\        in.b
        \\
        \\    const different = in.c !=
        \\        in.d
        \\
        \\    return equal &&
        \\        different
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const equal = in.a ==
        \\        in.b
        \\
        \\    const different = in.c !=
        \\        in.d
        \\
        \\    return equal ||
        \\        different
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, x: u64, y: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.a && helper(
        \\        in.x,
        \\        in.y
        \\    )
        \\}
        \\
        \\function helper(x: u64, y: u64): bool {
        \\    return x < y
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const ok =
        \\        in.a || in.b || in.c
        \\
        \\    return ok
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return
        \\        in.a && in.b
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const obj = {
        \\        ok:
        \\            in.a && in.b
        \\    }
        \\
        \\    return obj.ok
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Item = { a: bool, b: bool }
        \\
        \\export type Input = { items: Item[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const mapped = in.items.map(item =>
        \\        item.a && item.b
        \\    ).value
        \\
        \\    return mapped.length
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (
        \\        in.a && in.b
        \\    ) {
        \\        return 1
        \\    }
        \\
        \\    return 0
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const g = (
        \\        in.a && in.b
        \\    )
        \\
        \\    return g
        \\}
        \\
    , msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const chain = in.a &&
        \\        in.b &&
        \\        in.c
        \\
        \\    return chain
        \\}
        \\
    , msg);
}

test "CL-1: multiline-logical-expression exempts single-term wraps, single-line slots, and condition lists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const issues = try collectZxSyntax(arena.allocator(),
        \\export type Input = { a: bool, b: bool, c: bool, x: u64, y: u64, s1: string, s2: string }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const eq =
        \\        sameText(in.s1, in.s2)
        \\
        \\    const cmp_eq = in.x ==
        \\        in.y
        \\
        \\    const cmp_ne = in.x !=
        \\        in.y
        \\
        \\    const list = [
        \\        in.a && in.b,
        \\        in.c
        \\    ]
        \\
        \\    const checked = check(
        \\        in.a && in.b,
        \\        in.c
        \\    )
        \\
        \\    const listed = (
        \\        - in.a
        \\        - and in.b
        \\        - or in.c
        \\    )
        \\
        \\    return eq && cmp_eq && cmp_ne && list[0] && checked && listed
        \\}
        \\
        \\function sameText(a: string, b: string): bool {
        \\    return a == b
        \\}
        \\
        \\function check(a: bool, b: bool): bool {
        \\    return a || b
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), issues.len);
}

test "DX-91: mixed_logical, multiline_binary, and multiline_logical use ExprNode parenthesized/outer_span" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const clean = try collectZxSyntax(alloc,
        \\export type Input = {
        \\    a: bool,
        \\    b: bool,
        \\    c: bool,
        \\    x: u64,
        \\    y: u64,
        \\    text: string,
        \\    flag: bool,
        \\    other: bool
        \\}
        \\
        \\export type Output = {
        \\    logic_comment: bool,
        \\    logic_string: bool,
        \\    bin_comment_left: u64,
        \\    bin_comment_right: u64,
        \\    bin_multiline_paren: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const logic_comment = (in.a /* ) */ || in.b) && in.c
        \\    const logic_string = (in.text == "&&" || in.flag) && in.other
        \\    const bin_comment_left = (in.x /* ) */) + in.y
        \\    const bin_comment_right = in.x + /* ( */ in.y
        \\    const bin_multiline_paren = (
        \\        in.x
        \\    ) + in.y
        \\
        \\    return {
        \\        logic_comment,
        \\        logic_string,
        \\        bin_comment_left,
        \\        bin_comment_right,
        \\        bin_multiline_paren
        \\    }
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), clean.len);

    const call_allowed = try collectZxSyntax(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return foo(
        \\        in.a && in.b
        \\    )
        \\}
        \\
        \\function foo(v: bool): bool {
        \\    return v
        \\}
        \\
    );

    try std.testing.expectEqual(@as(usize, 0), call_allowed.len);

    const logical_msg = "avoid line-wrapped logical expression";

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const x = (
        \\        in.a && in.b
        \\    )
        \\
        \\    return x
        \\}
        \\
    , logical_msg);

    try expectSingleShortcut(alloc,
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const x =
        \\        (in.a || in.b) && in.c
        \\
        \\    return x
        \\}
        \\
    , logical_msg);
}
