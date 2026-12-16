const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const cursor = @import("cursor_test.zig");
const allocator = std.testing.allocator;
const Source = compiler.project.Source;

test "pull delegation resumes direct yields on either side of the child" {
    try cursor.runGeneratedRunner(
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    a: u64?,
        \\    b: u64?,
        \\    c: u64?,
        \\    d: u64?,
        \\    e: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const c = parent(in)
        \\
        \\    const [c1, a] = c.next()
        \\    const [c2, b] = c1.next()
        \\    const [c3, c_value] = c2.next()
        \\    const [c4, d] = c3.next()
        \\    const [c5, e] = c4.next()
        \\
        \\    return {
        \\        a,
        \\        b,
        \\        c: c_value,
        \\        d,
        \\        e
        \\    }
        \\}
        \\
        \\function parent(n: u64): Cursor<u64> {
        \\    yield n
        \\
        \\    yield ...child(n)
        \\
        \\    yield n + 3
        \\}
        \\
        \\function child(n: u64): Cursor<u64> {
        \\    yield n + 1
        \\
        \\    yield n + 2
        \\}
    ,
        \\test "ordered pulls and exhaustion" {
        \\    try check(4, [_]?u64{ 4, 5, 6, 7, null });
        \\}
    );
}

const entry =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const c = outer(in)
    \\
    \\
;

const collect =
    \\
    \\    const first = match a {
    \\        Yielded(v) => v,
    \\        Done(r) => 0
    \\    }
    \\
    \\    const second = match b {
    \\        Yielded(v) => v,
    \\        Done(r) => 0
    \\    }
    \\
    \\    return match end {
    \\        Yielded(v) => 0,
    \\        Done(r) => first * 10000 + second * 100 + r
    \\    }
    \\}
    \\
    \\
;

const dialogue = entry ++
    \\    const [c1, a] = c.start()
    \\
    \\    const [c2, b] = c1.next(7)
    \\    const [c3, end] = c2.next(11)
    \\
++ collect;

test "pull delegation captures the child return and preserves a live local" {
    try cursor.runGeneratedRunner(entry ++
        \\    const [c1, a] = c.next()
        \\    const [c2, b] = c1.next()
        \\    const [c3, end] = c2.next()
        \\
    ++ collect ++
        \\function outer(n: u64): Cursor<u64, u64> {
        \\    const extra = n * 2
        \\    const sub_sum = yield ...child(n)
        \\
        \\    return sub_sum + extra
        \\}
        \\
        \\function child(n: u64): Cursor<u64, u64> {
        \\    yield n
        \\
        \\    yield n + 1
        \\
        \\    return n + n + 1
        \\}
    ,
        \\test "3, 4, Done(7 + 6)" {
        \\    try check(3, 30413);
        \\}
    );
}

test "two nested bidirectional delegations retain independent replies and locals" {
    try cursor.runGeneratedRunner(dialogue ++
        \\function outer(a: u64): Cursor<u64, u64, u64> {
        \\    const b = a + 3
        \\    const r1 = yield ...mid(a)
        \\    const r2 = yield ...mid(b)
        \\
        \\    return r1 * 2 + r2 + a
        \\}
        \\
        \\function mid(n: u64): Cursor<u64, u64, u64> {
        \\    const extra = n + 1
        \\    const result = yield ...leaf(n)
        \\
        \\    return result + extra
        \\}
        \\
        \\function leaf(n: u64): Cursor<u64, u64, u64> {
        \\    const reply = yield n
        \\
        \\    return reply
        \\}
    ,
        \\test "2, 5, Done(2 * 10 + 17 + 2)" {
        \\    try check(2, 20539);
        \\}
    );
}

test "pull-only child ignores the reply then parent resumes receiving replies" {
    try cursor.runGeneratedRunner(dialogue ++
        \\function outer(n: u64): Cursor<u64, u64, u64> {
        \\    const sum = yield ...pullOnly(n)
        \\    const reply = yield sum
        \\
        \\    return reply + sum
        \\}
        \\
        \\function pullOnly(n: u64): Cursor<u64, u64> {
        \\    yield n
        \\
        \\    return n + n
        \\}
    ,
        \\test "discard 7 and receive 11" {
        \\    try check(3, 30617);
        \\}
    );
}

test "delegation argument suspends before the child starts" {
    try cursor.runGeneratedRunner(dialogue ++
        \\function outer(seed: u64): Cursor<u64, u64, u64> {
        \\    const result = yield ...sub(yield seed)
        \\
        \\    return result + seed
        \\}
        \\
        \\function sub(n: u64): Cursor<u64, u64, u64> {
        \\    const reply = yield n + 1
        \\
        \\    return n + reply
        \\}
    ,
        \\test "4, 7 + 1, Done(7 + 11 + 4)" {
        \\    try check(4, 40822);
        \\}
    );
}

const pull = entry ++
    \\    const [next_cursor, step] = c.next()
    \\
    \\    return in
    \\}
    \\
    \\function outer(n: u64): Cursor<u64, u64> {
    \\
;

test "delegation requires a cursor with matching yield and compatible reply types" {
    try cursor.reject(pull ++
        \\    const not_a_cursor = n
        \\
        \\    yield ...not_a_cursor
        \\
        \\    return n
        \\}
    , &.{.type_mismatch});

    try cursor.reject(pull ++
        \\    const not_a_cursor: u64[] = [n]
        \\
        \\    yield ...not_a_cursor
        \\
        \\    return n
        \\}
    , &.{.type_mismatch});

    try cursor.reject(pull ++
        \\    yield ...child(n)
        \\
        \\    return n
        \\}
        \\
        \\function child(n: u64): Cursor<bool, u64> {
        \\    yield true
        \\
        \\    return n
        \\}
    , &.{.type_mismatch});

    try cursor.reject(pull ++
        \\    yield ...child(n)
        \\
        \\    return n
        \\}
        \\
        \\function child(n: u64): Cursor<u64, u64, u64> {
        \\    const reply = yield n
        \\
        \\    return reply
        \\}
    , &.{.type_mismatch});

    try cursor.reject(dialogue ++
        \\function outer(n: u64): Cursor<u64, u64, u64> {
        \\    yield ...child(n)
        \\
        \\    return n
        \\}
        \\
        \\function child(n: u64): Cursor<u64, u64, bool> {
        \\    const reply = yield n
        \\
        \\    return reply ? n : 0
        \\}
    , &.{.type_mismatch});
}

test "void completion cannot be captured as a value" {
    try cursor.reject(pull ++
        \\    const r = yield ...voidDone(n)
        \\
        \\    return r
        \\}
        \\
        \\function voidDone(n: u64): Cursor<u64, void> {
        \\    yield n
        \\}
    , &.{ .contract, .type_mismatch });
}

test "delegation rejects direct and mutual recursion" {
    try cursor.reject(pull ++
        \\    yield ...outer(n)
        \\
        \\    return n
        \\}
    , &.{.contract});

    try cursor.reject(pull ++
        \\    yield ...child(n)
        \\
        \\    return n
        \\}
        \\
        \\function child(n: u64): Cursor<u64, u64> {
        \\    yield ...outer(n)
        \\
        \\    return n
        \\}
    , &.{.contract});
}

const enum_types =
    \\export enum Cmd {
    \\    Read(u64),
    \\    Write({ key: u64, val: u64 })
    \\}
    \\
    \\export enum Reply {
    \\    Data(u64),
    \\    Ok(bool)
    \\}
;

const decode =
    \\import type { Cmd } from "./types"
    \\
    \\export type Input = CursorStep<Cmd, bool>
    \\
    \\export type Output = {
    \\    running: bool,
    \\    is_read: bool,
    \\    key: u64,
    \\    val: u64,
    \\    ok: bool
    \\}
    \\
    \\export default function (in: Input): Output {
    \\    return match in {
    \\        Yielded(cmd) => request(cmd),
    \\        Done(ok) => {
    \\            running: false,
    \\            is_read: false,
    \\            key: 0,
    \\            val: 0,
    \\            ok
    \\        }
    \\    }
    \\}
    \\
    \\function request(cmd: Cmd): Output {
    \\    return match cmd {
    \\        Cmd.Read(key) => {
    \\            running: true,
    \\            is_read: true,
    \\            key,
    \\            val: 0,
    \\            ok: false
    \\        },
    \\        Cmd.Write(pair) => {
    \\            running: true,
    \\            is_read: false,
    \\            key: pair.key,
    \\            val: pair.val,
    \\            ok: false
    \\        }
    \\    }
    \\}
;

test "ZX loop drives exported workflow through an explicit CursorStep input" {
    var project = try compiler.analyzeProject(allocator, &.{
        .{ .path = "decode.zx", .source = decode },
        .{ .path = "types.zx", .source = enum_types },
        .{ .path = "sub.zx", .source =
        \\import { Cmd, Reply } from "./types"
        \\
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<Cmd, u64, Reply> {
        \\    const read = yield Cmd.Read(in)
        \\
        \\    return match read {
        \\        Reply.Data(value) => value,
        \\        Reply.Ok(ok) => 0
        \\    }
        \\}
        },
        .{ .path = "workflow.zx", .source =
        \\import sub from "./sub"
        \\import { Cmd, Reply } from "./types"
        \\
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<Cmd, bool, Reply> {
        \\    const v = yield ...sub(in)
        \\    const write = yield Cmd.Write({ key: in, val: v + 1 })
        \\
        \\    return match write {
        \\        Reply.Ok(ok) => ok,
        \\        Reply.Data(value) => false
        \\    }
        \\}
        },
        .{ .path = "main.zx", .source =
        \\import decode from "./decode"
        \\import { Reply } from "./types"
        \\import workflow from "./workflow"
        \\
        \\export type Input = u64
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const c = workflow(in)
        \\
        \\    const [c0, first] = c.start()
        \\
        \\    const initial = { cursor: c0, decoded: decode(first), calls: 0 }
        \\
        \\    const result = loop(initial, {
        \\        while: s => s.decoded.running && s.calls < 3,
        \\        next: s => {
        \\            const d = s.decoded
        \\            const valid = s.calls == 1 && d.key == in && d.val == in + 11
        \\            const reply = d.is_read ? Reply.Data(d.key + 10) : Reply.Ok(valid)
        \\
        \\            const [next_cursor, step] = s.cursor.next(reply)
        \\
        \\            s.cursor = next_cursor
        \\            s.decoded = decode(step)
        \\            s.calls += 1
        \\        }
        \\    })
        \\
        \\    return result.calls == 2 && result.decoded.ok
        \\}
        },
    }, .{ .entry = "main.zx" });

    defer project.deinit();

    if (project.value == .diagnostic) {
        const d = project.value.diagnostic;

        std.debug.print("{s} at {d}: {s}\n", .{ @tagName(d.code), d.span.start, d.message });

        return error.TestUnexpectedCompileFailure;
    }

    try runProgram(project.value.ir,
        \\test "read then write without allocation" {
        \\    var meter = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
        \\
        \\    try std.testing.expect(try gen.executeIn(meter.allocator(), 7));
        \\    try std.testing.expect(try gen.executeIn(meter.allocator(), 20));
        \\    try std.testing.expectEqual(@as(usize, 0), meter.allocations);
        \\    try std.testing.expect(!meter.has_induced_failure);
        \\}
    );
}

test "an exported cursor cannot escape the project entry" {
    var project = try compiler.analyzeProject(allocator, &.{
        .{ .path = "sub.zx", .source =
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    yield in
        \\}
        },
        .{ .path = "main.zx", .source =
        \\import sub from "./sub"
        \\
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    yield ...sub(in)
        \\}
        },
    }, .{ .entry = "main.zx" });

    defer project.deinit();

    try std.testing.expect(project.value == .diagnostic);
    try std.testing.expectEqual(.contract, project.value.diagnostic.code);
}

test "RX Loop and Switch drive pure cursor requests through State handlers" {
    try driveState(&.{
        .{ .path = "workflow.zx", .source =
        \\import { Cmd, Reply } from "./types"
        \\
        \\export type Input = { key: u64, delta: u64 }
        \\
        \\export default function (in: Input): Cursor<Cmd, bool, Reply> {
        \\    const read = yield Cmd.Read(in.key)
        \\
        \\    const val = match read {
        \\        Reply.Data(value) => value,
        \\        Reply.Ok(ok) => 0
        \\    }
        \\
        \\    const write = yield Cmd.Write({ key: in.key, val: val + in.delta })
        \\
        \\    return match write {
        \\        Reply.Ok(ok) => ok,
        \\        Reply.Data(value) => false
        \\    }
        \\}
        },
    });
}

test "RX state handlers also accept enum commands and replies" {
    try driveState(&.{
        .{ .path = "sub.zx", .source =
        \\import { Cmd, Reply } from "./types"
        \\
        \\export type Input = { key: u64, delta: u64 }
        \\
        \\export default function (in: Input): Cursor<Cmd, u64, Reply> {
        \\    const read = yield Cmd.Read(in.key)
        \\
        \\    return match read {
        \\        Reply.Data(value) => value,
        \\        Reply.Ok(ok) => 0
        \\    }
        \\}
        },
        .{ .path = "workflow.zx", .source =
        \\import sub from "./sub"
        \\import { Cmd, Reply } from "./types"
        \\
        \\export type Input = { key: u64, delta: u64 }
        \\
        \\export default function (in: Input): Cursor<Cmd, bool, Reply> {
        \\    const val = yield ...sub(in)
        \\    const write = yield Cmd.Write({ key: in.key, val: val + in.delta })
        \\
        \\    return match write {
        \\        Reply.Ok(ok) => ok,
        \\        Reply.Data(value) => false
        \\    }
        \\}
        },
    });
}

fn driveState(comptime workflow: []const Source) !void {
    const main =
        \\<Module>
        \\    <State from="./kv.state" as="kv" />
        \\
        \\    <Call fn="./workflow" in={$in} />
        \\    <Call fn="./workflow.start" in={$ctx.workflow} />
        \\    <Call fn="./decode_step" in={$ctx.start[1]} />
        \\
        \\    <Call module="./loop" in={{ cursor: $ctx.start[0], decoded: $ctx.decode_step }} />
        \\    <Call fn="./read_final" in={$ctx.loop.decoded.ok} />
        \\
        \\    <Return value={$ctx.read_final} />
        \\</Module>
    ;

    const loop =
        \\<Module>
        \\    <Loop on={$in.decoded.running}>
        \\        <Call module="./step" in={$in} />
        \\    </Loop>
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    const step =
        \\<Module>
        \\    <State from="./kv.state" as="kv" />
        \\
        \\    <Switch on={$in.decoded.is_read}>
        \\        <Case value={true}>
        \\            <Call fn="./handle_read" in={$in.decoded.key} />
        \\            <Call fn="./workflow.next" in={[$in.cursor, $ctx.handle_read]} />
        \\            <Call fn="./decode_step" in={$ctx.next[1]} />
        \\
        \\            <Return value={{ cursor: $ctx.next[0], decoded: $ctx.decode_step }} />
        \\        </Case>
        \\
        \\        <Case value={false}>
        \\            <Call fn="./handle_write" in={$in.decoded.pick("key", "val")} />
        \\            <Call fn="./workflow.next" in={[$in.cursor, $ctx.handle_write]} />
        \\            <Call fn="./decode_step" in={$ctx.next[1]} />
        \\
        \\            <Return value={{ cursor: $ctx.next[0], decoded: $ctx.decode_step }} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;

    try compileRxProject(main, loop, step, workflow ++ &[_]Source{
        .{ .path = "types.zx", .source = enum_types },
        .{ .path = "decode_step.zx", .source = decode },
        .{ .path = "kv.state.zx", .source =
        \\import { createState } from "std:state"
        \\
        \\export const kv = createState({
        \\    name: "kv",
        \\    initialState: { stored: 41, writes: 0 },
        \\    reducers: {}
        \\})
        },
        .{ .path = "handle_read.zx", .source =
        \\import { useState } from "std:state"
        \\
        \\import { kv } from "./kv.state"
        \\
        \\import type { Reply } from "./types"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Reply
        \\
        \\export default function (in: Input): Output {
        \\    const [state, _] = useState(kv)
        \\
        \\    return in == 0 ? Reply.Ok(false) : Reply.Data(state.stored)
        \\}
        },
        .{ .path = "handle_write.zx", .source =
        \\import { useState } from "std:state"
        \\
        \\import { kv } from "./kv.state"
        \\
        \\import type { Reply } from "./types"
        \\
        \\export type Input = { key: u64, val: u64 }
        \\
        \\export type Output = Reply
        \\
        \\export default function (in: Input): Output {
        \\    const [_, set_kv] = useState(kv)
        \\
        \\    set_kv(draft => {
        \\        draft.stored = in.val
        \\        draft.writes += 1
        \\    })
        \\
        \\    return Reply.Ok(in.key != 0)
        \\}
        },
        .{ .path = "read_final.zx", .source =
        \\import { useState } from "std:state"
        \\
        \\import { kv } from "./kv.state"
        \\
        \\export type Input = bool
        \\
        \\export type Output = { ok: bool, stored: u64, writes: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const [state, _] = useState(kv)
        \\
        \\    return { ok: in, stored: state.stored, writes: state.writes }
        \\}
        },
    },
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "one write updates the initial value" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var req = state.request();
        \\    defer req.deinit();
        \\
        \\    const out = try req.execute(.{ .key = 7, .delta = 5 });
        \\
        \\    try std.testing.expect(out.ok);
        \\    try std.testing.expectEqual(@as(u64, 46), out.stored);
        \\    try std.testing.expectEqual(@as(u64, 1), out.writes);
        \\}
    );
}

fn compileRxProject(
    main: []const u8,
    loop: []const u8,
    step: []const u8,
    sources: []const Source,
    comptime checks: []const u8,
) !void {
    var entry_xml = try rx.parseXml(allocator, main);

    defer entry_xml.deinit();

    var loop_xml = try rx.parseXml(allocator, loop);

    defer loop_xml.deinit();

    var step_xml = try rx.parseXml(allocator, step);

    defer step_xml.deinit();

    try std.testing.expect(entry_xml.value == .node);
    try std.testing.expect(loop_xml.value == .node);
    try std.testing.expect(step_xml.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = entry_xml.value.node },
            .{ .path = "loop.rx", .node = loop_xml.value.node },
            .{ .path = "step.rx", .node = step_xml.value.node },
        },
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        const d = inferred.value.diagnostic;

        std.debug.print("{s}: {s}\n", .{ d.path, d.message });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    try validateProgram(contract.program);

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "harness.zig", .data = checks });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    const scratch = analyzed.arena.allocator();
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.appendSlice(scratch, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "-Mroot=harness.zig" });

    for (bundle.modules) |mod| {
        const filename = try std.fmt.allocPrint(scratch, "{s}.zig", .{mod.name});

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = filename, .data = mod.source });
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(scratch, &.{ "--dep", imp });
        try argv.append(scratch, try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ mod.name, filename }));
    }

    try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(scratch, &.{ "--dep", imp });
    try argv.appendSlice(scratch, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });
    try runHarness(tmp.dir, argv.items, bundle.entry.source);
}

fn validateProgram(program: compiler.ir.Program) !void {
    if (try compiler.validateIr(allocator, program)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid IR: {s}\n", .{issue.message});

        return error.TestInvalidIr;
    }
}

fn runProgram(program: compiler.ir.Program, comptime checks: []const u8) !void {
    try validateProgram(program);

    const generated_code = try compiler.zig.emit(allocator, program);

    defer allocator.free(generated_code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\
    ++ checks;

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });
    try runHarness(tmp.dir, &.{ "zig", "test", "runner.zig" }, generated_code);
}

fn runHarness(dir: std.Io.Dir, argv: []const []const u8, generated_code: []const u8) !void {
    const dir_path = try dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv,
        .cwd = .{ .path = dir_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- generated entry ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            generated_code,
        });

        return error.ChildProcessFailed;
    }
}
