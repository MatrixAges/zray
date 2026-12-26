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

fn isNumberedPrefix(name: []const u8, prefix: []const u8) bool {
    if (!std.mem.startsWith(u8, name, prefix) or name.len == prefix.len) return false;

    for (name[prefix.len..]) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }

    return true;
}

fn isValueCopyRhs(rhs: []const u8) bool {
    return isNumberedPrefix(rhs, "value_") or isNumberedPrefix(rhs, "v");
}

fn hasByValueAliasCopyInLoop(source: []const u8) bool {
    const while_pos = std.mem.indexOf(u8, source, "while (") orelse return false;
    const loop_src = source[while_pos..];
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, loop_src, pos, ": ")) |start| {
        pos = start + 2;

        if (!std.mem.startsWith(u8, loop_src[pos..], "(zx_abi).typ_") and
            !std.mem.startsWith(u8, loop_src[pos..], "zx_abi.typ_")) continue;

        const eq_rel = std.mem.indexOfPos(u8, loop_src, start, " = ") orelse break;
        const semi_rel = std.mem.indexOfPos(u8, loop_src, eq_rel, ";") orelse break;
        const rhs = std.mem.trim(u8, loop_src[eq_rel + 3 .. semi_rel], " \t\r\n");

        if (isValueCopyRhs(rhs) or std.mem.eql(u8, rhs, "(in).*") or std.mem.eql(u8, rhs, "in.*")) {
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

    while (std.mem.indexOfPos(u8, source, pos, "const ")) |start| {
        const name_start = start + "const ".len;
        const end = std.mem.indexOfAnyPos(u8, source, name_start, ": \t\n") orelse break;
        const name = source[name_start..end];
        pos = end + 1;

        if (!std.mem.startsWith(u8, name, "value_") and !isNumberedPrefix(name, "v")) continue;

        var use = pos;

        while (std.mem.indexOfPos(u8, source, use, name)) |hit| {
            use = hit + name.len;

            if (std.ascii.isAlphanumeric(source[hit - 1]) or source[hit - 1] == '_') continue;
            if (use == source.len or (!std.ascii.isAlphanumeric(source[use]) and source[use] != '_')) break;
        } else return true;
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

fn runBorrowingModulesTest(
    allocator: std.mem.Allocator,
    source: []const u8,
    check_bundle: fn (bundle: *const compiler.zig.ModuleBundle) anyerror!void,
    runner_code: []const u8,
) !void {
    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    try check_bundle(&bundle);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    var arg_arena = std.heap.ArenaAllocator.init(allocator);

    defer arg_arena.deinit();

    const scratch = arg_arena.allocator();

    const entry_file = if (std.mem.endsWith(u8, bundle.entry.name, ".zig"))
        bundle.entry.name
    else
        try std.fmt.allocPrint(scratch, "{s}.zig", .{bundle.entry.name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = entry_file, .data = bundle.entry.source });

    const ModuleSpec = struct {
        stem: []const u8,
        path: []const u8,
        source: []const u8,
    };

    var mod_specs = try scratch.alloc(ModuleSpec, bundle.modules.len);

    for (bundle.modules, 0..) |mod, i| {
        const stem = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name[0 .. mod.name.len - 4]

        else
            mod.name;

        const file = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name

        else
            try std.fmt.allocPrint(scratch, "{s}.zig", .{stem});
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = mod.source });

        mod_specs[i] = .{
            .stem = stem,
            .path = try std.fs.path.join(scratch, &.{ dir_path, file }),
            .source = mod.source,
        };
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(scratch, &.{ dir_path, "runner.zig" });
    const entry_path = try std.fs.path.join(scratch, &.{ dir_path, entry_file });
    const abi_path = try std.fs.path.join(scratch, &.{ dir_path, "zxc_abi.zig" });
    var argv: std.ArrayList([]const u8) = .empty;
    const root_arg = try std.fmt.allocPrint(scratch, "-Mroot={s}", .{runner_path});
    const app_arg = try std.fmt.allocPrint(scratch, "-Mapplication={s}", .{entry_path});
    const abi_arg = try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}", .{abi_path});

    try argv.appendSlice(scratch, &.{ "zig", "test", "--dep", "application", "--dep", "zxc_abi", root_arg, "--dep", "zxc_abi" });

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    try argv.append(scratch, abi_arg);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("emitted runner failed:\n{s}\n{s}\n--- entry ---\n{s}\n--- types ---\n{s}\n", .{ proc.stdout, proc.stderr, bundle.entry.source, bundle.types });

        return error.ChildProcessFailed;
    }
}

fn checkBranchScopedReferenceStorage(bundle: *const compiler.zig.ModuleBundle) !void {
    const src = bundle.entry.source;

    const fn_pos = std.mem.indexOf(u8, src, "fn executeState(") orelse
        std.mem.indexOf(u8, src, "fn executeIn(") orelse

        return error.TestUnexpectedResult;

    const rest = src[fn_pos..];

    const next_fn = std.mem.indexOfPos(u8, rest, 16, "\npub fn ") orelse
        std.mem.indexOfPos(u8, rest, 16, "\nfn ") orelse rest.len;

    const body = rest[0..next_fn];

    const ref_pos = std.mem.indexOf(u8, body, "var state_reference_") orelse
        return error.TestUnexpectedResult;

    const switch_pos = std.mem.indexOf(u8, body, "switch (") orelse std.math.maxInt(usize);
    const if_pos = std.mem.indexOf(u8, body, "if (") orelse std.math.maxInt(usize);
    const first_branch = @min(switch_pos, if_pos);

    try std.testing.expect(first_branch < ref_pos);
}

test "ZC-2: block-scoped reference_storage declares state_reference inside branches and executes" {
    const source =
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
        \\export type Input = { mode: u64, seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const seed_list: u64[] = Array.withCapacity(4)
        \\    const base = seed_list.push(in.seed).value
        \\    const grown = base.push(in.seed + 1).value
        \\    switch (in.mode) {
        \\        case 0:
        \\            const f0: Frame = { items: grown, a: 1, b: 2, c: 3, d: 4 }
        \\            const r0: StepReq = { frame: f0, tag: 10 }
        \\            return scoreStep(r0)
        \\        case 1:
        \\            const f1: Frame = { items: grown, a: 5, b: 6, c: 7, d: 8 }
        \\            const r1: StepReq = { frame: f1, tag: 20 }
        \\            return scoreStep(r1)
        \\        default:
        \\            if (in.seed > 5) {
        \\                const f2: Frame = { items: grown, a: 9, b: 10, c: 11, d: 12 }
        \\                const r2: StepReq = { frame: f2, tag: 30 }
        \\                return scoreStep(r2)
        \\            } else {
        \\                const f3: Frame = { items: grown, a: 13, b: 14, c: 15, d: 16 }
        \\                const r3: StepReq = { frame: f3, tag: 40 }
        \\                return scoreStep(r3)
        \\            }
        \\    }
        \\}
        \\function scoreStep(req: StepReq): u64 {
        \\    return req.frame.items[0] + req.frame.items[1] + req.frame.a + req.frame.d + req.tag
        \\}
    ;

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "branch-scoped reference_storage execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    try std.testing.expectEqual(@as(u64, 22), try app.executeValue(alloc, .{ .mode = 0, .seed = 3 }));
        \\    try std.testing.expectEqual(@as(u64, 40), try app.executeValue(alloc, .{ .mode = 1, .seed = 3 }));
        \\    try std.testing.expectEqual(@as(u64, 72), try app.executeValue(alloc, .{ .mode = 2, .seed = 10 }));
        \\    try std.testing.expectEqual(@as(u64, 74), try app.executeValue(alloc, .{ .mode = 2, .seed = 2 }));
        \\}
    ;

    try runBorrowingModulesTest(std.testing.allocator, source, checkBranchScopedReferenceStorage, runner);
}

fn checkEntryReadOnlyBorrowed(bundle: *const compiler.zig.ModuleBundle) !void {
    try std.testing.expect(hasConstPointerParam(bundle.types));
}

test "ZC-2: entry-owned read-only struct borrows as *const inside internal structs and executes" {
    const source =
        \\export type ProgramCtx = {
        \\    items: u64[],
        \\    weights: u64[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64
        \\}
        \\export type StepState = {
        \\    ctx: ProgramCtx,
        \\    idx: u64,
        \\    acc: u64
        \\}
        \\export type Input = { ctx: ProgramCtx, limit: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return loop({ ctx: in.ctx, idx: 0, acc: 0 }, {
        \\        while: s => s.idx < in.limit,
        \\        next: s => {
        \\            s.acc += stepScore(s)
        \\            s.idx += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\function stepScore(s: StepState): u64 {
        \\    return readCtx(s.ctx, s.idx)
        \\}
        \\function readCtx(ctx: ProgramCtx, idx: u64): u64 {
        \\    return ctx.items[idx] + ctx.weights[idx] + ctx.a + ctx.f
        \\}
    ;

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "entry-owned read-only borrowing execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const items = [_]u64{ 10, 20 };
        \\    const weights = [_]u64{ 1, 2 };
        \\    const out = try app.executeValue(alloc, .{
        \\        .ctx = .{
        \\            .items = &items,
        \\            .weights = &weights,
        \\            .a = 3,
        \\            .b = 4,
        \\            .c = 5,
        \\            .d = 6,
        \\            .e = 7,
        \\            .f = 8,
        \\        },
        \\        .limit = 2,
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 55), out);
        \\}
    ;

    try runBorrowingModulesTest(std.testing.allocator, source, checkEntryReadOnlyBorrowed, runner);
}

fn checkReturnedBig(bundle: *const compiler.zig.ModuleBundle) !void {
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "big: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "big: *const ") == null);
    // The helper may be emitted beside the entry or in a separate module.
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "state_reference_") == null);

    for (bundle.modules) |module| {
        try std.testing.expect(std.mem.indexOf(u8, module.source, "state_reference_") == null);
    }
}

test "DX-51: an internal helper returns a read-only Big in a wrapper without borrowing its stack" {
    const source =
        \\export type Big = { items: u64[], a: u64, b: u64, c: u64, d: u64 }
        \\export type Wrapped = { big: Big, total: u64 }
        \\export type Input = { left: Big, right: Big }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const first = wrap(in.left)
        \\    const second = wrap(in.right)
        \\
        \\    const x = first.big.items[0] + first.big.a + first.total
        \\    const y = second.big.items[0] + second.big.d + second.total
        \\
        \\    return x * 100 + y
        \\}
        \\
        \\function wrap(big: Big): Wrapped {
        \\    const total = loop({ i: 0, sum: big.b + big.c }, {
        \\        while: s => s.i < big.items.length,
        \\        next: s => {
        \\            s.sum += big.items[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    return { big, total }
        \\}
    ;

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "the first result survives a second call with different data" {
        \\    const out = try app.executeValue(std.testing.allocator, .{
        \\        .left = .{ .items = &.{ 2, 3 }, .a = 1, .b = 4, .c = 5, .d = 6 },
        \\        .right = .{ .items = &.{ 7, 8 }, .a = 9, .b = 10, .c = 11, .d = 12 },
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u64, 1755), out);
        \\}
    ;

    try runBorrowingModulesTest(std.testing.allocator, source, checkReturnedBig, runner);
}

fn checkGrowingStateBorrowing(bundle: *const compiler.zig.ModuleBundle) !void {
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "ctx: *const ") != null);
    try std.testing.expect(bundle.modules.len != 0);

    if (std.mem.indexOf(u8, bundle.entry.source, "while (")) |loop_pos| {
        try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source[loop_pos..], "state_reference_") == null);
    }

    for (bundle.modules) |module| {
        try std.testing.expect(std.mem.indexOf(u8, module.source, "state_reference_") == null);
    }
}

test "DX-61: growing state driver helpers returning an entry-readonly ProgramCtx keep *const borrowing" {
    const source =
        \\export type ProgramCtx = {
        \\    items: u64[],
        \\    weights: u64[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64
        \\}
        \\export type StepState = { ctx: ProgramCtx, out: u64[], idx: u64, acc: u64 }
        \\export type Input = { ctx: ProgramCtx, limit: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out: u64[] = []
        \\
        \\    return loop({ ctx: in.ctx, out, idx: 0, acc: 0 }, {
        \\        while: s => s.idx < in.limit,
        \\        next: s => {
        \\            s = step(s)
        \\        },
        \\        return: s => s.acc + s.out.length + s.out[0]
        \\    })
        \\}
        \\
        \\function step(s: StepState): StepState {
        \\    const total = s.ctx.items[s.idx] + s.ctx.weights[s.idx] + s.ctx.a + s.ctx.f
        \\    const next_out = s.out.push(total).value
        \\
        \\    return { ctx: s.ctx, out: next_out, idx: s.idx + 1, acc: s.acc + total }
        \\}
    ;

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "the growing state keeps the entry context and the first output" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const alloc = arena.allocator();
        \\    const out = try app.executeValue(alloc, .{
        \\        .ctx = .{
        \\            .items = &.{ 10, 20 },
        \\            .weights = &.{ 1, 2 },
        \\            .a = 3,
        \\            .b = 4,
        \\            .c = 5,
        \\            .d = 6,
        \\            .e = 7,
        \\            .f = 8,
        \\        },
        \\        .limit = 2,
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u64, 79), out);
        \\}
    ;

    try runBorrowingModulesTest(std.testing.allocator, source, checkGrowingStateBorrowing, runner);
}
