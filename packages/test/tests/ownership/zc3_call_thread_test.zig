const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileRxLoop(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const compiler.project.Source,
) !compiler.zig.ModuleBundle {
    var parsed = try rx.parseXml(allocator, main_rx);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = parsed.value.node },
        },
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const analysis_view: compiler.AnalysisResult = .{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    return compiler.zig.emitModules(allocator, &analysis_view);
}

fn findCallThreadBody(bundle: *const compiler.zig.ModuleBundle) ?[]const u8 {
    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "fn callThread(")) |start| {
            const tail = mod.source[start..];

            if (std.mem.indexOfPos(u8, tail, 1, "\npub fn ")) |end| {
                return tail[0..end];
            }

            return tail;
        }
    }

    return null;
}

const large_state_init =
    \\export type State = {
    \\    count: u64,
    \\    limit: u64,
    \\    a: u64,
    \\    b: u64,
    \\    c: u64,
    \\    d: u64,
    \\    e: u64,
    \\    f: u64,
    \\    flag: bool,
    \\    tag: u64,
    \\    label: string,
    \\    kept: u64[]
    \\}
    \\
    \\export type Input = u64
    \\
    \\export type Output = State
    \\
    \\export default function (in: Input): Output {
    \\    const empty: u64[] = []
    \\
    \\    return {
    \\        count: 0,
    \\        limit: in,
    \\        a: 1,
    \\        b: 2,
    \\        c: 3,
    \\        d: 4,
    \\        e: 5,
    \\        f: 6,
    \\        flag: false,
    \\        tag: 0,
    \\        label: "ok",
    \\        kept: empty
    \\    }
    \\}
;

const loop_main_rx =
    \\<Module>
    \\    <Type from="init" as="Init" />
    \\
    \\    <Args in={u64} out={Init.State} />
    \\
    \\    <Call fn="init" in={$in} />
    \\
    \\    <Loop on={$in.count < $in.limit}>
    \\        <Call fn="step" />
    \\    </Loop>
    \\
    \\    <Return value={$ctx.step} />
    \\</Module>
;

test "callThread partial update eliminates dead whole-struct (in).* copy" {
    const allocator = std.testing.allocator;

    const step_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        kept: in.kept,
        \\        count: in.count + 1
        \\    }
        \\}
    ;

    var bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    const body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- callThread body ---\n{s}\n", .{body});

    try std.testing.expect(std.mem.indexOf(u8, body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, body, "in.* =") == null);
    try std.testing.expect(std.mem.indexOf(u8, body, "(in).count =") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "= ((in).*).kept;") == null);
}

test "callThread partial update stays WAR-safe for swap and dependent updates" {
    const allocator = std.testing.allocator;

    const swap_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: in.b,
        \\        b: in.a
        \\    }
        \\}
    ;

    var swap_bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = swap_src },
    });

    defer swap_bundle.deinit();

    const swap_body = findCallThreadBody(&swap_bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- swap callThread body ---\n{s}\n", .{swap_body});

    try std.testing.expect(std.mem.indexOf(u8, swap_body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, swap_body, "in.* =") == null);

    const write_a = std.mem.indexOf(u8, swap_body, "(in).a =") orelse return error.MissingFieldWrite;
    const write_b = std.mem.indexOf(u8, swap_body, "(in).b =") orelse return error.MissingFieldWrite;
    const first_write = @min(write_a, write_b);
    const read_a = std.mem.indexOf(u8, swap_body, "((in).*).a") orelse return error.MissingFieldRead;
    const read_b = std.mem.indexOf(u8, swap_body, "((in).*).b") orelse return error.MissingFieldRead;

    try std.testing.expect(read_a < first_write);
    try std.testing.expect(read_b < first_write);

    const dep_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: in.a + 1,
        \\        b: in.a + 10
        \\    }
        \\}
    ;

    var dep_bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = dep_src },
    });

    defer dep_bundle.deinit();

    const dep_body = findCallThreadBody(&dep_bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- dependent callThread body ---\n{s}\n", .{dep_body});

    try std.testing.expect(std.mem.indexOf(u8, dep_body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, dep_body, "in.* =") == null);

    const dep_write_a = std.mem.indexOf(u8, dep_body, "(in).a =") orelse return error.MissingFieldWrite;
    const dep_write_b = std.mem.indexOf(u8, dep_body, "(in).b =") orelse return error.MissingFieldWrite;
    const dep_first_write = @min(dep_write_a, dep_write_b);
    const last_read_a = std.mem.lastIndexOf(u8, dep_body, "((in).*).a") orelse return error.MissingFieldRead;

    try std.testing.expect(last_read_a < dep_first_write);
}

test "callThread propagates thread_return through conditional, scope, match, and union match tail branches" {
    const allocator = std.testing.allocator;

    const cond_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return match {
        \\        in.flag => { ...in, count: in.count + 1, a: in.a + 1 },
        \\        _ => { ...in, count: in.count + 1, b: in.b + 1 }
        \\    }
        \\}
    ;

    var cond_bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = cond_src },
    });

    defer cond_bundle.deinit();

    const cond_body = findCallThreadBody(&cond_bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- conditional callThread body ---\n{s}\n", .{cond_body});

    try std.testing.expect(std.mem.indexOf(u8, cond_body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, cond_body, "in.* =") == null);
    try std.testing.expect(std.mem.indexOf(u8, cond_body, "(in).a =") != null);
    try std.testing.expect(std.mem.indexOf(u8, cond_body, "(in).b =") != null);

    const match_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return match in.tag {
        \\        0 => { ...in, count: in.count + 1, a: in.a + 1 },
        \\        1 => { ...in, count: in.count + 1, b: in.b + 1 },
        \\        _ => { ...in, count: in.count + 1, c: in.c + 1 }
        \\    }
        \\}
    ;

    var match_bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = match_src },
    });

    defer match_bundle.deinit();

    const match_body = findCallThreadBody(&match_bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- match callThread body ---\n{s}\n", .{match_body});

    try std.testing.expect(std.mem.indexOf(u8, match_body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, match_body, "in.* =") == null);
    try std.testing.expect(std.mem.indexOf(u8, match_body, "(in).a =") != null);
    try std.testing.expect(std.mem.indexOf(u8, match_body, "(in).b =") != null);
    try std.testing.expect(std.mem.indexOf(u8, match_body, "(in).c =") != null);

    const union_src =
        \\import type { State } from "./init"
        \\
        \\export enum Action {
        \\    IncA(u64),
        \\    IncB(u64),
        \\    Reset
        \\}
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const action = in.flag ? Action.IncA(2) : Action.IncB(3)
        \\
        \\    return match action {
        \\        Action.IncA(delta) => { ...in, count: in.count + 1, a: in.a + delta },
        \\        Action.IncB(delta) => { ...in, count: in.count + 1, b: in.b + delta },
        \\        _ => { ...in, count: in.count + 1, c: 0 }
        \\    }
        \\}
    ;

    var union_bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step.zx", .source = union_src },
    });

    defer union_bundle.deinit();

    const union_body = findCallThreadBody(&union_bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- union callThread body ---\n{s}\n", .{union_body});

    try std.testing.expect(std.mem.indexOf(u8, union_body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, union_body, "in.* =") == null);
    try std.testing.expect(std.mem.indexOf(u8, union_body, "(in).a =") != null);
    try std.testing.expect(std.mem.indexOf(u8, union_body, "(in).b =") != null);
}

test "callThread partial update evaluates fallible RHS before any in-place field write" {
    const allocator = std.testing.allocator;

    const fail_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.is_zero) {
        \\        throw error.Empty
        \\    }
        \\
        \\    return in + 1
        \\}
    ;
    const step_src =
        \\import failIfZero from "./fail_if_zero"
        \\
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: 99,
        \\        b: failIfZero(in.b)
        \\    }
        \\}
    ;

    var bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "fail_if_zero.zx", .source = fail_src },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    const body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- fallible callThread body ---\n{s}\n", .{body});

    try std.testing.expect(std.mem.indexOf(u8, body, "= (in).*") == null);
    try std.testing.expect(std.mem.indexOf(u8, body, "in.* =") == null);

    const try_pos = std.mem.indexOf(u8, body, "try ") orelse return error.MissingTry;
    const write_a = std.mem.indexOf(u8, body, "(in).a =") orelse return error.MissingFieldWrite;
    const write_b = std.mem.indexOf(u8, body, "(in).b =") orelse return error.MissingFieldWrite;

    try std.testing.expect(try_pos < write_a);
    try std.testing.expect(try_pos < write_b);
}

fn countCallThreadModules(bundle: *const compiler.zig.ModuleBundle) usize {
    var count: usize = 0;

    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "fn callThread(") != null) {
            count += 1;
        }
    }

    return count;
}

fn extractCallThreadBody(source: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, source, "fn callThread(") orelse return null;
    const tail = source[start..];

    if (std.mem.indexOfPos(u8, tail, 1, "\npub fn ")) |end| {
        return tail[0..end];
    }

    return tail;
}

test "callThread discovers transitive callees and forwards in-place without callValue" {
    const allocator = std.testing.allocator;

    const step_leaf_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const delta = loop({ i: 0, acc: 1 }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.acc += s.i
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: in.a + delta
        \\    }
        \\}
    ;
    const step_a_src =
        \\import stepLeaf from "./step_leaf"
        \\
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const check = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.acc += in.c + s.i
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    if (check > 0) {
        \\        return stepLeaf(in)
        \\    }
        \\
        \\    return stepLeaf(in)
        \\}
    ;
    const step_b_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const delta = loop({ i: 0, acc: 1 }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.acc += s.i
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        b: in.b + delta
        \\    }
        \\}
    ;
    const step_src =
        \\import stepA from "./step_a"
        \\import stepB from "./step_b"
        \\
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    if (in.flag) {
        \\        return stepA(in)
        \\    } else {
        \\        return stepB(in)
        \\    }
        \\}
    ;

    var bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step_leaf.zx", .source = step_leaf_src },
        .{ .path = "step_a.zx", .source = step_a_src },
        .{ .path = "step_b.zx", .source = step_b_src },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    errdefer {
        for (bundle.modules) |mod| {
            std.debug.print("--- mod {s} ---\n{s}\n", .{ mod.name, mod.source });
        }
    }

    try std.testing.expectEqual(@as(usize, 4), countCallThreadModules(&bundle));

    var forwarders: usize = 0;
    var saw_write_a = false;
    var saw_write_b = false;

    for (bundle.modules) |mod| {
        const body = extractCallThreadBody(mod.source) orelse continue;

        try std.testing.expect(std.mem.indexOf(u8, body, "callValue(") == null);
        try std.testing.expect(std.mem.indexOf(u8, body, "= (in).*") == null);
        try std.testing.expect(std.mem.indexOf(u8, body, "in.* =") == null);

        if (std.mem.indexOf(u8, body, ".callThread(") != null) {
            try std.testing.expect(std.mem.indexOf(u8, body, "_ = zx_scratch_allocator;") == null);
            try std.testing.expect(std.mem.indexOf(u8, body, "_ = in;") == null);

            forwarders += 1;
        }

        if (std.mem.indexOf(u8, body, "(in).a =") != null) {
            saw_write_a = true;
        }

        if (std.mem.indexOf(u8, body, "(in).b =") != null) {
            saw_write_b = true;
        }
    }

    try std.testing.expectEqual(@as(usize, 2), forwarders);
    try std.testing.expect(saw_write_a);
    try std.testing.expect(saw_write_b);
}

test "callThread does not forward non-tail call when in is aliased" {
    const allocator = std.testing.allocator;

    const step_leaf_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const delta = loop({ i: 0, acc: 1 }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.acc += s.i
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: in.a + delta
        \\    }
        \\}
    ;
    const step_src =
        \\import stepLeaf from "./step_leaf"
        \\
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const snap = in
        \\    const next = stepLeaf(in)
        \\
        \\    return {
        \\        ...next,
        \\        b: snap.a
        \\    }
        \\}
    ;

    var bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "step_leaf.zx", .source = step_leaf_src },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    try std.testing.expectEqual(@as(usize, 1), countCallThreadModules(&bundle));

    const step_body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- aliased step ---\n{s}\n", .{step_body});

    try std.testing.expect(std.mem.indexOf(u8, step_body, ".callThread(") == null);
}

test "callThread does not forward fallible call inside try capture" {
    const allocator = std.testing.allocator;

    const fallible_src =
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const delta = loop({ i: 0, acc: 1 }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.acc += s.i
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    if (in.a.is_zero) {
        \\        throw error.Empty
        \\    }
        \\
        \\    return {
        \\        ...in,
        \\        count: in.count + 1,
        \\        a: in.a + delta
        \\    }
        \\}
    ;
    const step_src =
        \\import fallibleStep from "./fallible_step"
        \\
        \\import type { State } from "./init"
        \\
        \\export type Input = State
        \\
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\    const [err, next] = try fallibleStep(in)
        \\
        \\    if (err.is_not_null) {
        \\        return {
        \\            ...in,
        \\            count: in.count + 1
        \\        }
        \\    }
        \\
        \\    return next
        \\}
    ;

    var bundle = try compileRxLoop(allocator, loop_main_rx, &.{
        .{ .path = "init.zx", .source = large_state_init },
        .{ .path = "fallible_step.zx", .source = fallible_src },
        .{ .path = "step.zx", .source = step_src },
    });

    defer bundle.deinit();

    try std.testing.expectEqual(@as(usize, 1), countCallThreadModules(&bundle));

    const step_body = findCallThreadBody(&bundle) orelse return error.MissingCallThread;

    errdefer std.debug.print("--- try-capture step ---\n{s}\n", .{step_body});

    try std.testing.expect(std.mem.indexOf(u8, step_body, ".callThread(") == null);
}
