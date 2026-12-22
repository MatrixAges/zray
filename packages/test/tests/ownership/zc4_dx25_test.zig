const std = @import("std");
const compiler = @import("compiler");

fn expectNoUnusedOperandAlias(source: []const u8) !void {
    const prefix = "const operand_";
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, source, pos, prefix)) |start| {
        const name_start = start + "const ".len;
        const eq_rel = std.mem.indexOfPos(u8, source, name_start, " = ") orelse break;
        const name = source[name_start..eq_rel];
        const rhs_start = eq_rel + " = ".len;
        const semi = std.mem.indexOfPos(u8, source, rhs_start, ";") orelse break;
        const rhs = std.mem.trim(u8, source[rhs_start..semi], " \t\r\n");

        pos = semi + 1;

        if (!std.mem.startsWith(u8, rhs, "operand_")) {
            continue;
        }

        // Verify RHS is a bare operand_M identifier.
        const is_bare_operand = for (rhs["operand_".len..]) |ch| {
            if (!std.ascii.isDigit(ch)) break false;
        } else rhs.len > "operand_".len;

        if (!is_bare_operand) {
            continue;
        }

        var count: usize = 0;
        var scan: usize = 0;

        while (std.mem.indexOfPos(u8, source, scan, name)) |hit| {
            const before_ok = hit == 0 or (!std.ascii.isAlphanumeric(source[hit - 1]) and source[hit - 1] != '_');
            const after_idx = hit + name.len;
            const after_ok = after_idx >= source.len or (!std.ascii.isAlphanumeric(source[after_idx]) and source[after_idx] != '_');

            if (before_ok and after_ok) {
                count += 1;
            }

            scan = after_idx;
        }

        if (count <= 1) {
            std.debug.print("unused operand alias: const {s} = {s};\n", .{ name, rhs });

            return error.UnusedOperandAlias;
        }
    }
}

fn hasStateStructWithSliceField(types_src: []const u8, marker_field: []const u8) bool {
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, types_src, pos, "pub const val_")) |start| {
        const end = std.mem.indexOfPos(u8, types_src, start, "};") orelse break;
        const decl = types_src[start .. end + 2];

        if (std.mem.indexOf(u8, decl, marker_field) != null and std.mem.indexOf(u8, decl, "val_") != null) {
            // Confirm marker_field uses a state list wrapper (`val_` / `Slice`), not raw `[]const`.
            if (std.mem.indexOf(u8, decl, ": []const") == null) {
                return true;
            }
        }

        pos = end + 2;
    }

    return false;
}

fn analyzeAndEmit(allocator: std.mem.Allocator, source: []const u8) !compiler.zig.Bundle {
    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    return try compiler.zig.emitBundle(allocator, analysis.value.ir);
}

test "DX-25: AuxiliaryTable[] loop updates emit zero unused operand aliases" {
    const source =
        \\export type AuxiliaryTable = {
        \\    tags: u8[],
        \\    lhs: u32[],
        \\    rhs: u32[]
        \\}
        \\export type Empty = {}
        \\export type Input = { count: u32, flag: bool }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const start: AuxiliaryTable[] = []
        \\    const marker: Empty = {}
        \\    const zero: u32 = 0
        \\    return loop({
        \\        aux_chunks: start,
        \\        idx: zero,
        \\        marker: marker
        \\    }, {
        \\        while: s => s.idx < in.count,
        \\        next: s => {
        \\            const pushed = match {
        \\                in.flag => emptyTable(s.idx),
        \\                _ => { tags: [1], lhs: [s.idx], rhs: [s.idx] }
        \\            }
        \\            s.aux_chunks = s.aux_chunks.push(pushed)[0]
        \\            s.idx += 1
        \\        },
        \\        return: s => s.aux_chunks.length
        \\    })
        \\}
        \\function emptyTable(seed: u32): AuxiliaryTable {
        \\    return { tags: [], lhs: [seed], rhs: [] }
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);

    try expectNoUnusedOperandAlias(bundle.source);
}

test "ZC-4: exclusive Bucket and LargeBucket from fresh Call and Conditional stay unboxed with Slice capacity" {
    const bucket_source =
        \\export type Bucket = {
        \\    items: u32[],
        \\    flags: u32[]
        \\}
        \\export type Input = { count: u32, pick_alt: bool }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const init: Bucket[] = []
        \\    const zero: u32 = 0
        \\    return loop({ buckets: init, i: zero }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.buckets = s.buckets.push(match {
        \\                in.pick_alt => makeAltBucket(s.i),
        \\                _ => makeBucket(s.i)
        \\            })[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.buckets.length
        \\    })
        \\}
        \\function makeBucket(seed: u32): Bucket {
        \\    return { items: [seed], flags: [] }
        \\}
        \\function makeAltBucket(seed: u32): Bucket {
        \\    return { items: [seed], flags: [1] }
        \\}
    ;

    const bucket_bundle = try analyzeAndEmit(std.testing.allocator, bucket_source);

    defer bucket_bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- bucket types ---\n{s}\n--- bucket source ---\n{s}\n", .{ bucket_bundle.types[0..@min(bucket_bundle.types.len, 1200)], bucket_bundle.source });

    try std.testing.expect(hasStateStructWithSliceField(bucket_bundle.types, "flags"));
    try expectNoUnusedOperandAlias(bucket_bundle.source);

    const large_source =
        \\export type LargeBucket = {
        \\    a: u32,
        \\    b: u32,
        \\    c: u32,
        \\    d: u32,
        \\    e: u32,
        \\    f: u32,
        \\    large_items: u32[],
        \\    large_flags: u32[]
        \\}
        \\export type Input = { count: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const init: LargeBucket[] = []
        \\    const zero: u32 = 0
        \\    return loop({ buckets: init, i: zero }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.buckets = s.buckets.push(makeLarge(s.i))[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.buckets.length
        \\    })
        \\}
        \\function makeLarge(seed: u32): LargeBucket {
        \\    return { a: seed, b: 1, c: 2, d: 3, e: 4, f: 5, large_items: [seed], large_flags: [] }
        \\}
    ;

    const large_bundle = try analyzeAndEmit(std.testing.allocator, large_source);

    defer large_bundle.deinit(std.testing.allocator);

    try std.testing.expect(hasStateStructWithSliceField(large_bundle.types, "large_flags"));
    try expectNoUnusedOperandAlias(large_bundle.source);
}

test "ZC-4: aliased Bucket pushed twice or via identity Call stays safely boxed" {
    const aliased_literal =
        \\export type Bucket = {
        \\    items: u32[],
        \\    alias_flags: u32[]
        \\}
        \\export type Input = { seed: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const shared_b: Bucket = { items: [in.seed], alias_flags: [1] }
        \\    const list: Bucket[] = [shared_b, shared_b]
        \\    return list.length + shared_b.items.length
        \\}
    ;

    const lit_bundle = try analyzeAndEmit(std.testing.allocator, aliased_literal);

    defer lit_bundle.deinit(std.testing.allocator);

    try std.testing.expect(!hasStateStructWithSliceField(lit_bundle.types, "alias_flags"));

    const aliased_push =
        \\export type Bucket = {
        \\    items: u32[],
        \\    push_flags: u32[]
        \\}
        \\export type Input = { seed: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const shared_b: Bucket = { items: [in.seed], push_flags: [1] }
        \\    const init: Bucket[] = []
        \\    const list = init.push(shared_b)[0].push(shared_b)[0]
        \\    return list.length + shared_b.items.length
        \\}
    ;

    const push_bundle = try analyzeAndEmit(std.testing.allocator, aliased_push);

    defer push_bundle.deinit(std.testing.allocator);

    try std.testing.expect(!hasStateStructWithSliceField(push_bundle.types, "push_flags"));

    const aliased_call =
        \\export type Bucket = {
        \\    items: u32[],
        \\    call_flags: u32[]
        \\}
        \\export type Input = { seed: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const shared_b: Bucket = { items: [in.seed], call_flags: [1] }
        \\    const list: Bucket[] = [id(shared_b), id(shared_b)]
        \\    return list.length + shared_b.items.length
        \\}
        \\function id(b: Bucket): Bucket {
        \\    return b
        \\}
    ;

    const call_bundle = try analyzeAndEmit(std.testing.allocator, aliased_call);

    defer call_bundle.deinit(std.testing.allocator);

    try std.testing.expect(!hasStateStructWithSliceField(call_bundle.types, "call_flags"));
}
