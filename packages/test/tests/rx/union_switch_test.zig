const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileRx(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic ({s}) at {s}:{d}:{d}: {s}\n", .{
            inferred.value.diagnostic.code,
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.location.line,
            inferred.value.diagnostic.location.column,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("invalid rx IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidRxIr;
    }

    const code = try compiler.zig.emit(allocator, contract.program);
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    @memcpy(zcode, code);
    allocator.free(code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid rx zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

fn expectRxError(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer inferred.deinit();

    switch (inferred.value) {
        .contract => {
            std.debug.print("expected RX error ({s}: '{s}'), but inferred cleanly\n", .{ expected_code, expected_substr });

            return error.TestExpectedRxError;
        },
        .diagnostic => |issue| {
            if (!std.mem.eql(u8, issue.code, expected_code)) {
                std.debug.print("rx error code mismatch: expected '{s}', got '{s}' ({s})\n", .{
                    expected_code,
                    issue.code,
                    issue.message,
                });

                return error.TestUnexpectedDiagnosticCode;
            }

            if (std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("rx diagnostic mismatch: expected '{s}', got '{s}'\n", .{
                    expected_substr,
                    issue.message,
                });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", runner_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            generated_code,
        });

        return error.ChildProcessFailed;
    }
}

const shared_types_zx =
    \\export enum PlainColor { Red, Green, Blue }
    \\
    \\export type Pair = { a: u64, b: u64, c: u64 }
    \\
    \\export enum Inner { Value(u64), Empty }
    \\
    \\export enum Req {
    \\    Add(Pair),
    \\    Scale({ factor: u64, value: u64 }),
    \\    Nested(Inner),
    \\    Ping
    \\}
    \\
    \\export enum Resp {
    \\    Sum(u64),
    \\    SubPair({ a: u64, b: u64 }),
    \\    Ack
    \\}
    \\
    \\export enum StepOut {
    \\    Ok(u64),
    \\    Skip
    \\}
    \\
    \\export type WrapInput = {
    \\    req: Req,
    \\    opt_req?: Req,
    \\    fallback: u64
    \\}
;

const sum_pair_zx =
    \\import type { Pair } from "./types"
    \\
    \\export type Input = Pair
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in.a + in.b + in.c
    \\}
;

const eval_step_zx =
    \\import { StepOut } from "./types"
    \\
    \\export type Input = u64
    \\
    \\export type Output = StepOut
    \\
    \\export default function (in: Input): Output {
    \\    if (in == 0) {
    \\        return StepOut.Skip
    \\    }
    \\
    \\    return StepOut.Ok(in * 2)
    \\}
;

test "rx/union-switch: exhaustive Switch dispatch, nested Switch, payload narrowing, and Return union construction" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={T.Resp} />
        \\
        \\    <Switch on={$in}>
        \\        <Case value={T.Req.Add}>
        \\            <Call fn="sum_pair" in={$in.Add} />
        \\
        \\            <Return value={T.Resp.Sum($ctx.sum_pair)} />
        \\        </Case>
        \\
        \\        <Case value={T.Req.Scale}>
        \\            <Call fn="eval_step" in={$in.Scale.factor * $in.Scale.value} />
        \\
        \\            <Switch on={$ctx.eval_step}>
        \\                <Case value={T.StepOut.Ok}>
        \\                    <Return
        \\                        value={T.Resp.SubPair({
        \\                            a: $ctx.eval_step.Ok,
        \\                            b: $in.Scale.factor
        \\                        })}
        \\                    />
        \\                </Case>
        \\
        \\                <Case value={T.StepOut.Skip}>
        \\                    <Return value={T.Resp.Ack} />
        \\                </Case>
        \\            </Switch>
        \\        </Case>
        \\
        \\        <Case value={T.Req.Nested}>
        \\            <Switch on={$in.Nested}>
        \\                <Case value={T.Inner.Value}>
        \\                    <Return value={T.Resp.Sum($in.Nested.Value + 10)} />
        \\                </Case>
        \\
        \\                <Case value={T.Inner.Empty}>
        \\                    <Return value={T.Resp.Ack} />
        \\                </Case>
        \\            </Switch>
        \\        </Case>
        \\
        \\        <Case value={T.Req.Ping}>
        \\            <Return value={T.Resp.Ack} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;

    const code = try compileRx(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = shared_types_zx },
        .{ .path = "sum_pair.zx", .source = sum_pair_zx },
        .{ .path = "eval_step.zx", .source = eval_step_zx },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "exhaustive rx union switch runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const r1 = try gen.executeIn(alloc, .{ .Add = .{ .a = 1, .b = 2, .c = 3 } });
        \\    try std.testing.expectEqual(gen.Output{ .Sum = 6 }, r1);
        \\
        \\    const r2 = try gen.executeIn(alloc, .{ .Scale = .{ .factor = 3, .value = 7 } });
        \\    try std.testing.expectEqual(gen.Output{ .SubPair = .{ .a = 42, .b = 3 } }, r2);
        \\
        \\    const r3 = try gen.executeIn(alloc, .{ .Scale = .{ .factor = 0, .value = 7 } });
        \\    try std.testing.expectEqual(gen.Output.Ack, r3);
        \\
        \\    const r4 = try gen.executeIn(alloc, .{ .Nested = .{ .Value = 5 } });
        \\    try std.testing.expectEqual(gen.Output{ .Sum = 15 }, r4);
        \\
        \\    const r5 = try gen.executeIn(alloc, .{ .Nested = .Empty });
        \\    try std.testing.expectEqual(gen.Output.Ack, r5);
        \\
        \\    const r6 = try gen.executeIn(alloc, .Ping);
        \\    try std.testing.expectEqual(gen.Output.Ack, r6);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "rx/union-switch: 1-case + Default, nested field subject, optional-narrowed union, and value pick constructor" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.WrapInput} out={T.Resp} />
        \\
        \\    <If on={$in.opt_req != null}>
        \\        <Switch on={$in.opt_req}>
        \\            <Case value={T.Req.Add}>
        \\                <Return value={T.Resp.SubPair($in.opt_req.Add.pick("a", "b"))} />
        \\            </Case>
        \\
        \\            <Default>
        \\                <Return value={T.Resp.Sum($in.fallback + 100)} />
        \\            </Default>
        \\        </Switch>
        \\    </If>
        \\
        \\    <Switch on={$in.req}>
        \\        <Case value={T.Req.Scale}>
        \\            <Return value={T.Resp.Sum($in.req.Scale.factor + $in.req.Scale.value)} />
        \\        </Case>
        \\
        \\        <Default>
        \\            <Return value={T.Resp.Sum($in.fallback)} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const code = try compileRx(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = shared_types_zx },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "partial + optional rx union switch runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const o1 = try gen.executeIn(alloc, .{
        \\        .req = .Ping,
        \\        .opt_req = .{ .Add = .{ .a = 10, .b = 20, .c = 30 } },
        \\        .fallback = 9,
        \\    });
        \\    try std.testing.expectEqual(gen.Output{ .SubPair = .{ .a = 10, .b = 20 } }, o1);
        \\
        \\    const o2 = try gen.executeIn(alloc, .{
        \\        .req = .Ping,
        \\        .opt_req = .Ping,
        \\        .fallback = 9,
        \\    });
        \\    try std.testing.expectEqual(gen.Output{ .Sum = 109 }, o2);
        \\
        \\    const o3 = try gen.executeIn(alloc, .{
        \\        .req = .{ .Scale = .{ .factor = 4, .value = 8 } },
        \\        .opt_req = null,
        \\        .fallback = 77,
        \\    });
        \\    try std.testing.expectEqual(gen.Output{ .Sum = 12 }, o3);
        \\
        \\    const o4 = try gen.executeIn(alloc, .{
        \\        .req = .Ping,
        \\        .opt_req = null,
        \\        .fallback = 77,
        \\    });
        \\    try std.testing.expectEqual(gen.Output{ .Sum = 77 }, o4);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "rx/union-switch: negative diagnostics for exhaustiveness, narrowing, and construction" {
    const allocator = std.testing.allocator;

    const sources: []const compiler.project.Source = &.{
        .{ .path = "types.zx", .source = shared_types_zx },
        .{ .path = "sum_pair.zx", .source = sum_pair_zx },
    };
    const neg_missing_variant =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Inner} out={u64} />
        \\    <Switch on={$in}>
        \\        <Case value={T.Inner.Value}>
        \\            <Return value={$in.Value} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;

    const neg_outside_case =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Inner} out={u64} />
        \\    <Return value={$in.Value} />
        \\</Module>
    ;

    const neg_in_default =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Inner} out={u64} />
        \\    <Switch on={$in}>
        \\        <Case value={T.Inner.Value}>
        \\            <Return value={$in.Value} />
        \\        </Case>
        \\        <Default>
        \\            <Return value={$in.Value} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const neg_wrong_case =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Req} out={u64} />
        \\    <Switch on={$in}>
        \\        <Case value={T.Req.Add}>
        \\            <Return value={$in.Scale.factor} />
        \\        </Case>
        \\        <Default>
        \\            <Return value={0} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const neg_unit_payload =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Inner} out={u64} />
        \\    <Switch on={$in}>
        \\        <Case value={T.Inner.Empty}>
        \\            <Return value={$in.Empty} />
        \\        </Case>
        \\        <Default>
        \\            <Return value={0} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const neg_bare_payload_variant =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={T.Inner} />
        \\    <Return value={T.Inner.Value} />
        \\</Module>
    ;

    const neg_enum_ctor =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={T.PlainColor} />
        \\    <Return value={T.PlainColor.Red(1)} />
        \\</Module>
    ;

    const neg_non_union_obj_ctor =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={T.Pair.Nope(1)} />
        \\</Module>
    ;

    const neg_unit_ctor =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={T.Inner} />
        \\    <Return value={T.Inner.Empty(1)} />
        \\</Module>
    ;

    const neg_payload_call_violation =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Pair} out={T.Resp} />
        \\    <Return value={T.Resp.Sum(sum_pair($in))} />
        \\</Module>
    ;

    const neg_payload_lambda_violation =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={T.Resp} />
        \\    <Return value={T.Resp.Sum([1].map(x => x).length)} />
        \\</Module>
    ;

    const neg_duplicate_case =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Inner} out={u64} />
        \\    <Switch on={$in}>
        \\        <Case value={T.Inner.Value}>
        \\            <Return value={$in.Value} />
        \\        </Case>
        \\        <Case value={T.Inner.Value}>
        \\            <Return value={1} />
        \\        </Case>
        \\        <Default>
        \\            <Return value={0} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const neg_bad_arity_two =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={u64} out={T.Inner} />
        \\    <Return value={T.Inner.Value(1, 2)} />
        \\</Module>
    ;

    try expectRxError(allocator, neg_missing_variant, sources, "return_path", "return Output");
    try expectRxError(allocator, neg_outside_case, sources, "type_mismatch", "Switch Case");
    try expectRxError(allocator, neg_in_default, sources, "type_mismatch", "Switch Case");
    try expectRxError(allocator, neg_wrong_case, sources, "type_mismatch", "Switch Case");
    try expectRxError(allocator, neg_unit_payload, sources, "type_mismatch", "no payload");
    try expectRxError(allocator, neg_bare_payload_variant, sources, "type_mismatch", "payload argument");
    try expectRxError(allocator, neg_enum_ctor, sources, "type_mismatch", "enum members");
    try expectRxError(allocator, neg_non_union_obj_ctor, sources, "unsupported", "RX values");
    try expectRxError(allocator, neg_unit_ctor, sources, "type_mismatch", "does not take a payload");
    try expectRxError(allocator, neg_payload_call_violation, sources, "unsupported", "RX values");
    try expectRxError(allocator, neg_payload_lambda_violation, sources, "unsupported", "RX values");
    try expectRxError(allocator, neg_duplicate_case, sources, "context", "Duplicate");
    try expectRxError(allocator, neg_bad_arity_two, sources, "unsupported", "RX values");
}

test "rx/union-switch: owned aggregate payloads (list/string/struct) through Switch Call and Default" {
    const allocator = std.testing.allocator;

    const owned_types_zx =
        \\export type OwnedPayload = {
        \\    values: u64[],
        \\    label: string
        \\}
        \\
        \\export type OwnedOut = {
        \\    values: u64[],
        \\    count: u64
        \\}
        \\
        \\export enum OwnedReq {
        \\    Items(OwnedPayload),
        \\    Label(string),
        \\    Empty
        \\}
        \\
        \\export enum OwnedResp {
        \\    Items(OwnedOut),
        \\    Text(string),
        \\    Empty(bool)
        \\}
    ;

    const append_item_zx =
        \\import type { OwnedOut, OwnedPayload } from "./owned_types"
        \\
        \\export type Input = OwnedPayload
        \\
        \\export type Output = OwnedOut
        \\
        \\export default function (in: Input): Output {
        \\    const label_len = in.label.length
        \\    const next_values = in.values.push(label_len).value
        \\
        \\    return {
        \\        values: next_values,
        \\        count: next_values.length
        \\    }
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="owned_types" as="T" />
        \\
        \\    <Args in={T.OwnedReq} out={T.OwnedResp} />
        \\
        \\    <Switch on={$in}>
        \\        <Case value={T.OwnedReq.Items}>
        \\            <Call fn="append_item" in={$in.Items} />
        \\
        \\            <Return value={T.OwnedResp.Items($ctx.append_item)} />
        \\        </Case>
        \\
        \\        <Case value={T.OwnedReq.Label}>
        \\            <Return value={T.OwnedResp.Text($in.Label)} />
        \\        </Case>
        \\
        \\        <Default>
        \\            <Return value={T.OwnedResp.Empty(false)} />
        \\        </Default>
        \\    </Switch>
        \\</Module>
    ;

    const code = try compileRx(allocator, main_rx, &.{
        .{ .path = "owned_types.zx", .source = owned_types_zx },
        .{ .path = "append_item.zx", .source = append_item_zx },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "owned aggregate union switch runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const initial = [_]u64{ 10, 20 };
        \\    const r1 = try gen.executeIn(alloc, .{ .Items = .{ .values = &initial, .label = "abc" } });
        \\    try std.testing.expectEqual(@as(u64, 3), r1.Items.count);
        \\    try std.testing.expectEqualSlices(u64, &.{ 10, 20, 3 }, r1.Items.values);
        \\
        \\    const r2 = try gen.executeIn(alloc, .{ .Label = "zray" });
        \\    try std.testing.expectEqualStrings("zray", r2.Text);
        \\
        \\    const r3 = try gen.executeIn(alloc, .Empty);
        \\    try std.testing.expectEqual(gen.Output{ .Empty = false }, r3);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}
