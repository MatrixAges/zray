const std = @import("std");
const compiler = @import("compiler");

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

fn hasConstPointerParam(source: []const u8) bool {
    return std.mem.indexOf(u8, source, ": *const ") != null;
}

fn hasByValueAliasCopyInLoop(source: []const u8) bool {
    const while_pos = std.mem.indexOf(u8, source, "while (") orelse return false;
    const loop_src = source[while_pos..];
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, loop_src, pos, ": (zx_abi).typ_")) |start| {
        const eq_rel = std.mem.indexOfPos(u8, loop_src, start, " = ") orelse break;
        const semi_rel = std.mem.indexOfPos(u8, loop_src, eq_rel, ";") orelse break;
        const rhs = std.mem.trim(u8, loop_src[eq_rel + 3 .. semi_rel], " \t\r\n");

        if (std.mem.startsWith(u8, rhs, "value_") or std.mem.eql(u8, rhs, "(in).*")) {
            return true;
        }

        pos = semi_rel + 1;
    }

    return false;
}

fn hasReferenceSlotInFunction(source: []const u8, fn_needle: []const u8) bool {
    const start = std.mem.indexOf(u8, source, fn_needle) orelse return false;
    const rest = source[start..];

    const next_fn = std.mem.indexOfPos(u8, rest, fn_needle.len, "\nfn ") orelse
        std.mem.indexOfPos(u8, rest, fn_needle.len, "\npub fn ") orelse rest.len;

    const body = rest[0..next_fn];

    return std.mem.indexOf(u8, body, "state_reference_") != null;
}

test "ZC-2: multi-site and loop-containing large read-only struct passes *const" {
    const source =
        \\export type Context = {
        \\    tags: u8[],
        \\    lhs: u32[],
        \\    rhs: u32[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64,
        \\    g: u64
        \\}
        \\export type CallCtx = {
        \\    ctx: Context,
        \\    id: u32
        \\}
        \\export type Metrics = {
        \\    m0: u64,
        \\    m1: u64,
        \\    m2: u64,
        \\    m3: u64,
        \\    m4: u64,
        \\    m5: u64,
        \\    m6: u64,
        \\    m7: u64
        \\}
        \\export type Input = { limit: u64, seed: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base_tags: u8[] = [1, 2]
        \\    const base_lhs: u32[] = [in.seed]
        \\    const base_rhs: u32[] = [in.seed + 1]
        \\    const ctx: Context = {
        \\        tags: base_tags,
        \\        lhs: base_lhs,
        \\        rhs: base_rhs,
        \\        a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7
        \\    }
        \\    const first: CallCtx = { ctx, id: 1 }
        \\    const second: CallCtx = { ctx, id: 2 }
        \\    const ma: Metrics = { m0: 1, m1: 2, m2: 3, m3: 4, m4: 5, m5: 6, m6: 7, m7: 8 }
        \\    const mb: Metrics = { m0: 9, m1: 2, m2: 3, m3: 4, m4: 5, m5: 6, m6: 7, m7: 8 }
        \\    const seed_sum = helperCall(first) + helperCall(second) + helperMetrics(ma) + helperMetrics(mb)
        \\    return loop({ i: 0, acc: seed_sum }, {
        \\        while: s => s.i < in.limit,
        \\        next: s => {
        \\            const step_ctx: CallCtx = { ctx, id: 3 }
        \\            s.acc += helperCall(step_ctx)
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\function helperCall(call: CallCtx): u64 {
        \\    return call.ctx.tags.length + call.ctx.a + call.id
        \\}
        \\function helperMetrics(m: Metrics): u64 {
        \\    return m.m0 + m.m1 + m.m7
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc2 test1 ---\n{s}\n", .{bundle.source});

    try std.testing.expect(hasConstPointerParam(bundle.source));
    try std.testing.expect(!hasByValueAliasCopyInLoop(bundle.source));

    // Also verify state_active == true multi-site + loop-containing embedded struct borrows via `state_reference_`.
    const state_source =
        \\export type Frame = {
        \\    items: u64[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64
        \\}
        \\export type StepReq = {
        \\    frame: Frame,
        \\    tag: u64
        \\}
        \\export type Input = { limit: u64, seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [in.seed]
        \\    const grown = base.push(in.seed + 1)[0]
        \\    const f1: Frame = { items: grown, a: 1, b: 2, c: 3, d: 4 }
        \\    const f2: Frame = { items: grown, a: 5, b: 6, c: 7, d: 8 }
        \\    const r1: StepReq = { frame: f1, tag: 10 }
        \\    const r2: StepReq = { frame: f2, tag: 20 }
        \\    const start: u64[] = [scoreStep(r1), scoreStep(r2)]
        \\    return loop({ i: 0, acc: start }, {
        \\        while: s => s.i < in.limit,
        \\        next: s => {
        \\            const f3: Frame = { items: grown, a: s.i, b: 2, c: 3, d: 4 }
        \\            const r3: StepReq = { frame: f3, tag: s.i }
        \\            s.acc = s.acc.push(scoreStep(r3))[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc.length
        \\    })
        \\}
        \\function scoreStep(req: StepReq): u64 {
        \\    return loop({
        \\        idx: 0,
        \\        total: req.frame.a + req.frame.b + req.frame.c + req.frame.d + req.tag
        \\    }, {
        \\        while: cur => cur.idx < req.frame.items.length,
        \\        next: cur => {
        \\            cur.total += req.frame.items[cur.idx]
        \\            cur.idx += 1
        \\        },
        \\        return: cur => cur.total
        \\    })
        \\}
    ;

    const state_bundle = try analyzeAndEmit(std.testing.allocator, state_source);

    defer state_bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc2 test1 state ---\n{s}\n", .{state_bundle.source});

    try std.testing.expect(hasConstPointerParam(state_bundle.source));
    try std.testing.expect(std.mem.indexOf(u8, state_bundle.source, "state_reference_") != null);

    // Negative check: non-embedded ephemeral multi-site call-arg structs already pass as *const
    // and must NOT spam hoisted `var state_reference_` stack slots.
    const non_embedded_source =
        \\export type CallArg = {
        \\    items: u64[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64
        \\}
        \\export type Input = { limit: u64, seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [in.seed]
        \\    const grown = base.push(in.seed + 1)[0]
        \\    const c1: CallArg = { items: grown, a: 1, b: 2, c: 3, d: 4 }
        \\    const c2: CallArg = { items: grown, a: 5, b: 6, c: 7, d: 8 }
        \\    const start: u64[] = [scoreArg(c1), scoreArg(c2)]
        \\    return loop({ i: 0, acc: start }, {
        \\        while: s => s.i < in.limit,
        \\        next: s => {
        \\            const c3: CallArg = { items: grown, a: s.i, b: 2, c: 3, d: 4 }
        \\            s.acc = s.acc.push(scoreArg(c3))[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc.length
        \\    })
        \\}
        \\function scoreArg(arg: CallArg): u64 {
        \\    return loop({ idx: 0, total: arg.a + arg.b + arg.c + arg.d }, {
        \\        while: cur => cur.idx < arg.items.length,
        \\        next: cur => {
        \\            cur.total += arg.items[cur.idx]
        \\            cur.idx += 1
        \\        },
        \\        return: cur => cur.total
        \\    })
        \\}
    ;

    const non_embedded_bundle = try analyzeAndEmit(std.testing.allocator, non_embedded_source);

    defer non_embedded_bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc2 test1 non_embedded ---\n{s}\n", .{non_embedded_bundle.source});

    try std.testing.expect(hasConstPointerParam(non_embedded_bundle.source));
    try std.testing.expect(std.mem.indexOf(u8, non_embedded_bundle.source, "state_reference_") == null);
}

test "ZC-2: loop capturing large read-only input emits zero (in).* and value copies" {
    const source =
        \\export type Input = {
        \\    items: u64[],
        \\    tags: u8[],
        \\    limit: u64,
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64,
        \\    g: u64,
        \\    h: u64,
        \\    k: u64
        \\}
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.limit,
        \\        next: s => {
        \\            s.acc += in.items[s.i] + in.a + in.b
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc2 test2 ---\n{s}\n", .{bundle.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "= (in).*") == null);
    try std.testing.expect(!hasByValueAliasCopyInLoop(bundle.source));
}

test "ZC-2: escaping or loop-state large structs never borrow dangling stack slots" {
    // Case A: returned by function (output_types)
    const returned_source =
        \\export type Big = {
        \\    items: u64[],
        \\    tags: u8[],
        \\    a: u64,
        \\    b: u64
        \\}
        \\export type Input = { seed: u64 }
        \\export type Output = Big
        \\export default function (in: Input): Output {
        \\    return makeBig(in.seed)
        \\}
        \\function makeBig(seed: u64): Big {
        \\    const items: u64[] = [seed]
        \\    const tags: u8[] = [1]
        \\    return { items, tags, a: seed, b: seed + 1 }
        \\}
    ;

    const returned_bundle = try analyzeAndEmit(std.testing.allocator, returned_source);

    defer returned_bundle.deinit(std.testing.allocator);

    try std.testing.expect(!hasReferenceSlotInFunction(returned_bundle.source, "fn makeBig"));

    // Case B: pushed into a T[] list container (Kind.List)
    const list_source =
        \\export type BigItem = {
        \\    items: u64[],
        \\    tags: u8[],
        \\    a: u64,
        \\    b: u64
        \\}
        \\export type Input = { seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const init: BigItem[] = []
        \\    const elem: BigItem = { items: [in.seed], tags: [1], a: 1, b: 2 }
        \\    const list = init.push(elem)[0]
        \\    return list.length
        \\}
    ;

    const list_bundle = try analyzeAndEmit(std.testing.allocator, list_source);

    defer list_bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, list_bundle.source, "state_reference_") == null);

    // Case C: stored in loop state and updated via object spread
    const loop_state_source =
        \\export type BigState = {
        \\    items: u64[],
        \\    tags: u8[],
        \\    count: u64,
        \\    a: u64,
        \\    b: u64
        \\}
        \\export type Input = { seed: u64, limit: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const init_state: BigState = { items: [in.seed], tags: [1], count: 0, a: 1, b: 2 }
        \\    return loop({ st: init_state, i: 0 }, {
        \\        while: cur => cur.i < in.limit,
        \\        next: cur => {
        \\            cur.st = { ...cur.st, count: cur.st.count + 1 }
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.st.count
        \\    })
        \\}
    ;

    const loop_state_bundle = try analyzeAndEmit(std.testing.allocator, loop_state_source);

    defer loop_state_bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, loop_state_bundle.source, "state_reference_") == null);
}

fn hasUnusedLocalValue(source: []const u8) bool {
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, source, pos, "const value_")) |start| {
        const name_start = start + "const ".len;
        const colon = std.mem.indexOfPos(u8, source, name_start, ":") orelse break;
        const name = std.mem.trim(u8, source[name_start..colon], " \t");

        if (std.mem.indexOfPos(u8, source, colon, name) == null) {
            return true;
        }

        pos = colon + 1;
    }

    return false;
}

test "ZC-2: loop capture tuple with represented items and writer never emits unused local constant" {
    const source =
        \\export type Literal = {
        \\    text: u8[],
        \\    kind: u8,
        \\    n: u64
        \\}
        \\export type Writer = {
        \\    positions: u8[][],
        \\    tag: u64
        \\}
        \\export type EmitReq = {
        \\    values: u64[],
        \\    base: u64,
        \\    a: u64,
        \\    b: u64,
        \\    c: u64
        \\}
        \\export type Input = {
        \\    writer: Writer,
        \\    items: Literal[]
        \\}
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const { writer, items } = in
        \\    const values: u64[] = []
        \\    const collected = loop({
        \\        index: 0,
        \\        values
        \\    }, {
        \\        while: state => state.index < items.length,
        \\        next: state => {
        \\            const v = emitItem([writer, items[state.index]])
        \\            state.values = state.values.push(v).value
        \\            state.index += 1
        \\        },
        \\        return: state => state.values
        \\    })
        \\    return finish({ values: collected, base: writer.tag, a: 1, b: 2, c: 3 })
        \\}
        \\function emitItem(req: [Writer, Literal]): u64 {
        \\    const [w, lit] = req
        \\    return w.positions.length + lit.text.length + lit.n
        \\}
        \\function finish(req: EmitReq): u64 {
        \\    const grown = req.values.push(req.base).value
        \\    return grown.length + req.a + req.b + req.c
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc2 emit_list repro ---\n{s}\n", .{bundle.source});

    try std.testing.expect(!hasUnusedLocalValue(bundle.source));

    const state_fn = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        return error.TestUnexpectedResult;

    const state_rest = bundle.source[state_fn..];
    const state_end = std.mem.indexOfPos(u8, state_rest, 16, "\npub fn ") orelse state_rest.len;
    const state_body = state_rest[0..state_end];

    try std.testing.expect(std.mem.indexOf(u8, state_body, "((value_") == null or
        std.mem.indexOf(u8, state_body, ").@\"0\").len") == null);

    try std.testing.expect(std.mem.indexOf(u8, state_body, ".@\"0\").len") == null);
}
