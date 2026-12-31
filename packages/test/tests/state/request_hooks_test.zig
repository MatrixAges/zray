const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const Code = @FieldType(compiler.Diagnostic, "code");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

fn expectZxOk(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "request_hooks_test diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

fn expectZxErr(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    expected_code: Code,
    expected_substr: ?[]const u8,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected zx diagnostic '{s}', but succeeded\n", .{@tagName(expected_code)});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqual(expected_code, result.value.diagnostic.code);

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "expected substr '{s}', got '{s}'\n",
                .{ sub, result.value.diagnostic.message },
            );

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

fn containsCode(bundle: *const compiler.zig.ModuleBundle, text: []const u8) bool {
    if (std.mem.indexOf(u8, bundle.entry.source, text) != null) return true;

    for (bundle.modules) |module| {
        if (std.mem.indexOf(u8, module.source, text) != null) return true;
    }

    return false;
}

fn compileRxOk(
    allocator: std.mem.Allocator,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    comptime check: fn (compiler.ir.Program) anyerror!void,
) !compiler.zig.ModuleBundle {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

        try std.testing.expect(parsed_list[i].value == .node);
        try mods_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = mods_list.items,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "request_hooks_test rx diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );

        return error.UnexpectedDiagnostic;
    }

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("validateIr failure ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.InvalidIr;
    }

    try check(contract.program);

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    errdefer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(analyzed.arena.allocator(), contract.store_definitions, &contract.program, &.{});

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });
    try std.testing.expect(bundle.entry.source.len > 0);

    return bundle;
}

fn expectRxErr(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    expected_code: []const u8,
    expected_substr: ?[]const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected rx diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "expected rx substr '{s}', got '{s}'\n",
                .{ sub, result.value.diagnostic.message },
            );

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

fn analyzeGateway(allocator: std.mem.Allocator, source: []const u8) !rx_analysis.gateway.Result {
    var parsed = try rx.parseXml(allocator, source);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    return rx_analysis.gateway.analyze(allocator, .{ .owner = "main.gateway.rx", .node = parsed.value.node });
}

test "S5c positive: useRequest, useSignal, useDeadline direct and in custom use* hooks" {
    const allocator = std.testing.allocator;

    const direct_main =
        \\import { useRequest } from "std:http"
        \\import { useSignal } from "std:process"
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    method: string,
        \\    path: string,
        \\    query: string,
        \\    header_count: u64,
        \\    has_x_req_id: bool,
        \\    aborted: bool,
        \\    remaining_ms: u64?,
        \\    expired: bool,
        \\    deadline_ns: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const req = useRequest()
        \\    const signal = useSignal()
        \\    const deadline = useDeadline()
        \\
        \\    signal.check()
        \\    deadline.check()
        \\
        \\    const hdr = req.header("x-req-id")
        \\    const all = req.headers()
        \\
        \\    return {
        \\        method: req.method(),
        \\        path: req.path(),
        \\        query: req.query(),
        \\        header_count: all.length,
        \\        has_x_req_id: hdr.is_not_null,
        \\        aborted: signal.isAborted(),
        \\        remaining_ms: deadline.remainingMs(),
        \\        expired: deadline.isExpired(),
        \\        deadline_ns: deadline.deadlineNs()
        \\    }
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{.{ .path = "main.zx", .source = direct_main }});

    const custom_hook_main =
        \\import { useRequest } from "std:http"
        \\import { useSignal } from "std:process"
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    method: string,
        \\    path: string,
        \\    aborted: bool,
        \\    expired: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return useRequestSnapshot(0)
        \\}
        \\
        \\function useRequestSnapshot(seed: u64): Output {
        \\    const req = useRequest()
        \\    const signal = useSignal()
        \\    const deadline = useDeadline()
        \\
        \\    return {
        \\        method: req.method(),
        \\        path: req.path(),
        \\        aborted: signal.isAborted() || seed > 1,
        \\        expired: deadline.isExpired()
        \\    }
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{.{ .path = "main.zx", .source = custom_hook_main }});
}

fn expectParallelBranches(program: compiler.ir.Program) !void {
    const block = program.body.block();

    for (0..block.len) |i| {
        const statement = block.at(i);

        if (statement != .parallel) continue;

        const calls = statement.parallel;

        try std.testing.expectEqual(2, calls.len);

        for ([_][]const u8{ "branch_req.zx", "branch_net.zx" }, 0..) |target, index| {
            const value = program.expression(calls.at(index).value).value;

            try std.testing.expect(value == .call);

            const file = program.functions.files[@backingInt(value.call.function)];

            try std.testing.expect(std.mem.indexOf(u8, file, target) != null);
        }

        return;
    }

    return error.MissingParallelBranches;
}

fn expectRequestProvider(program: compiler.ir.Program) !void {
    for (0..program.expressions.count()) |i| {
        const value = program.expressions.at(i).value;

        if (value != .call) continue;

        const consumer = program.functions.at(@backingInt(value.call.function));

        if (std.mem.indexOf(u8, consumer.file_name, "consumer.zx::__cap_") == null) continue;

        for ([_][]const u8{ "req_method.zx", "req_path.zx", "sig_aborted.zx", "dl_rem.zx" }) |target| {
            for (0..consumer.expressions.count()) |row| {
                const method = consumer.expressions.at(row).value;

                if (method != .call) continue;

                const file = program.functions.files[@backingInt(method.call.function)];

                if (std.mem.eql(u8, std.fs.path.basename(file), target)) break;
            } else return error.MissingProviderMethod;
        }

        return;
    }

    return error.MissingSpecializedConsumer;
}

test "S5c positive: Parallel RX branches combine useRequest, useSignal, useDeadline, useState, http, and clock" {
    const allocator = std.testing.allocator;

    const state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Audit = { hits: u64 }
        \\
        \\export const audit = createState<Audit>({
        \\    name: "audit",
        \\    initialState: { hits: 0 },
        \\    reducers: {
        \\        bumped: state => {
        \\            state.hits += 1
        \\        }
        \\    }
        \\})
        \\
    ;

    const branch_req_zx =
        \\import { useRequest } from "std:http"
        \\import { useSignal } from "std:process"
        \\import { useState } from "std:state"
        \\
        \\import { audit } from "./audit.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { path: string, aborted: bool, hits: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const req = useRequest()
        \\    const signal = useSignal()
        \\
        \\    const [a, set_a] = useState(audit)
        \\
        \\    set_a(draft => {
        \\        draft.hits += in
        \\    })
        \\
        \\    return { path: req.path(), aborted: signal.isAborted(), hits: a.hits }
        \\}
        \\
    ;

    const branch_net_zx =
        \\import clock from "std:time"
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { remaining?: u64, now: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const deadline = useDeadline()
        \\
        \\    clock.sleepMs(in)
        \\
        \\    return { remaining: deadline.remainingMs(), now: clock.monotonicNs() }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={{ path: string, now: u64 }} />
        \\    <State from="audit" as="audit" />
        \\    <Parallel>
        \\        <Call fn="branch_req" in={$in} />
        \\        <Call fn="branch_net" in={$in} />
        \\    </Parallel>
        \\    <Return value={{ path: $ctx.branch_req.path, now: $ctx.branch_net.now }} />
        \\</Module>
    ;

    var bundle = try compileRxOk(allocator, &.{.{ .path = "main.rx", .text = main_rx }}, &.{
        .{ .path = "audit.state.zx", .source = state_zx },
        .{ .path = "branch_req.zx", .source = branch_req_zx },
        .{ .path = "branch_net.zx", .source = branch_net_zx },
    }, expectParallelBranches);

    defer bundle.deinit();

    try std.testing.expect(bundle.requirements.?.io);

    for ([_][]const u8{ "requestPath", "signalIsAborted", "deadlineRemainingMs", "monotonicNs" }) |hook| {
        try std.testing.expect(containsCode(&bundle, hook));
    }
}

test "S5c positive: Provider static monomorphization for request, signal, and deadline" {
    const allocator = std.testing.allocator;

    const req_method_zx =
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output { return "MOCK_GET" }
        \\
    ;
    const req_path_zx =
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output { return "/mocked" }
        \\
    ;
    const req_query_zx =
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output { return "a=1" }
        \\
    ;
    const req_headers_zx =
        \\import type { Header } from "std:http"
        \\
        \\export type Input = void
        \\
        \\export type Output = Header[]
        \\
        \\export default function (in: Input): Output { return [] }
        \\
    ;
    const req_header_zx =
        \\export type Input = string
        \\
        \\export type Output = u8[]?
        \\
        \\export default function (in: Input): Output { return null }
        \\
    ;
    const req_barrel_zx =
        \\export { default as header } from "./req_header"
        \\export { default as headers } from "./req_headers"
        \\export { default as method } from "./req_method"
        \\export { default as path } from "./req_path"
        \\export { default as query } from "./req_query"
        \\
    ;

    const sig_aborted_zx =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return true }
        \\
    ;
    const sig_check_zx =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {}
        \\
    ;
    const sig_barrel_zx =
        \\export { default as isAborted } from "./sig_aborted"
        \\export { default as check } from "./sig_check"
        \\
    ;

    const dl_rem_zx =
        \\export type Input = void
        \\
        \\export type Output = u64?
        \\
        \\export default function (in: Input): Output { return 42 }
        \\
    ;
    const dl_exp_zx =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return false }
        \\
    ;
    const dl_ns_zx =
        \\export type Input = void
        \\
        \\export type Output = u64?
        \\
        \\export default function (in: Input): Output { return 42000000 }
        \\
    ;
    const dl_check_zx =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {}
        \\
    ;
    const dl_barrel_zx =
        \\export { default as check } from "./dl_check"
        \\export { default as isExpired } from "./dl_exp"
        \\export { default as deadlineNs } from "./dl_ns"
        \\export { default as remainingMs } from "./dl_rem"
        \\
    ;

    const consumer_zx =
        \\import { useRequest } from "std:http"
        \\import { useSignal } from "std:process"
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    method: string,
        \\    path: string,
        \\    aborted: bool,
        \\    remaining?: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const req = useRequest()
        \\    const sig = useSignal()
        \\    const dl = useDeadline()
        \\
        \\    return {
        \\        method: req.method(),
        \\        path: req.path(),
        \\        aborted: sig.isAborted(),
        \\        remaining: dl.remainingMs()
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={void} out={{ method: string, path: string, aborted: bool, remaining?: u64 }} />
        \\    <Provider capability="request" with="req_mock" />
        \\    <Provider capability="signal" with="sig_mock" />
        \\    <Provider capability="deadline" with="dl_mock" />
        \\    <Call fn="consumer" in={$in} />
        \\    <Return value={$ctx.consumer} />
        \\</Module>
    ;

    var bundle = try compileRxOk(allocator, &.{.{ .path = "main.rx", .text = main_rx }}, &.{
        .{ .path = "req_method.zx", .source = req_method_zx },
        .{ .path = "req_path.zx", .source = req_path_zx },
        .{ .path = "req_query.zx", .source = req_query_zx },
        .{ .path = "req_headers.zx", .source = req_headers_zx },
        .{ .path = "req_header.zx", .source = req_header_zx },
        .{ .path = "req_mock.zx", .source = req_barrel_zx },
        .{ .path = "sig_aborted.zx", .source = sig_aborted_zx },
        .{ .path = "sig_check.zx", .source = sig_check_zx },
        .{ .path = "sig_mock.zx", .source = sig_barrel_zx },
        .{ .path = "dl_rem.zx", .source = dl_rem_zx },
        .{ .path = "dl_exp.zx", .source = dl_exp_zx },
        .{ .path = "dl_ns.zx", .source = dl_ns_zx },
        .{ .path = "dl_check.zx", .source = dl_check_zx },
        .{ .path = "dl_mock.zx", .source = dl_barrel_zx },
        .{ .path = "consumer.zx", .source = consumer_zx },
    }, expectRequestProvider);

    defer bundle.deinit();

    try std.testing.expect(containsCode(&bundle, "MOCK_GET"));
    try std.testing.expect(containsCode(&bundle, "/mocked"));

    for ([_][]const u8{ "requestMethod", "requestPath", "signalIsAborted", "deadlineRemainingMs" }) |hook| {
        try std.testing.expect(!containsCode(&bundle, hook));
    }
}

test "S5c negative: hook placement, non-use alias, extra args, and escaping capability handle rejected" {
    const allocator = std.testing.allocator;

    // 1. Inside if branch
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useRequest } from "std:http"
        \\
        \\export type Input = bool
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    if (in) {
        \\        const req = useRequest()
        \\
        \\        return req.path()
        \\    }
        \\
        \\    return ""
        \\}
        \\
        ,
    }}, .contract, "top level");

    // 2. Inside loop body
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useSignal } from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return loop(0, {
        \\        while: n => n < 1,
        \\        next: n => {
        \\            const sig = useSignal()
        \\
        \\            if (sig.isAborted()) { n = 1 } else { n += 1 }
        \\        },
        \\        return: _ => false
        \\    })
        \\}
        \\
        ,
    }}, .contract, null);

    // 3. Inside callback / lambda
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = bool[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.map(_ => useDeadline().isExpired())
        \\}
        \\
        ,
    }}, .contract, null);

    // 4. Inside private non-use* helper function
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useSignal } from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return checkHelper(0)
        \\}
        \\
        \\function checkHelper(seed: u64): bool {
        \\    const sig = useSignal()
        \\
        \\    return sig.isAborted() || seed > 1
        \\}
        \\
        ,
    }}, .contract, "handlers or custom use* hooks");

    // 5. Non-use* import alias
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useRequest as getRequest } from "std:http"
        \\
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return getRequest().method()
        \\}
        \\
        ,
    }}, .module, "hook import alias");

    // 6. Extra arguments passed to zero-arg hook
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useDeadline } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return useDeadline(1).isExpired()
        \\}
        \\
        ,
    }}, .type_mismatch, "capability hook takes no arguments");

    // 7. Capability handle escaping via return or object wrapper
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useRequest } from "std:http"
        \\
        \\import type { Request } from "std:http"
        \\
        \\export type Input = void
        \\
        \\export type Output = Request
        \\
        \\export default function (in: Input): Output {
        \\    return useRequest()
        \\}
        \\
        ,
    }}, .capability, "Output");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useSignal } from "std:process"
        \\
        \\import type { Signal } from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = { sig: Signal }
        \\
        \\export default function (in: Input): Output {
        \\    return { sig: useSignal() }
        \\}
        \\
        ,
    }}, .capability, "Output");

    // 8. Reducer and selector cannot call useRequest / useSignal / useDeadline
    const bad_reducer_state =
        \\import { useSignal } from "std:process"
        \\import { createState } from "std:state"
        \\
        \\export type Bad = { aborted: bool }
        \\
        \\export const bad = createState<Bad>({
        \\    name: "bad",
        \\    initialState: { aborted: false },
        \\    reducers: {
        \\        check: state => {
        \\            state.aborted = useSignal().isAborted()
        \\        }
        \\    }
        \\})
        \\
    ;
    const noop_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output { return in }
        \\
    ;
    try expectRxErr(allocator, "<Module><State from='bad' as='b' /><Call fn='noop' in={0} /><Return value={$ctx.noop} /></Module>", &.{
        .{ .path = "bad.state.zx", .source = bad_reducer_state },
        .{ .path = "noop.zx", .source = noop_zx },
    }, "name", "unknown");

    const bad_selector_state =
        \\import { createSelector, createState } from "std:state"
        \\import { useDeadline } from "std:time"
        \\
        \\export type S = { v: u64 }
        \\
        \\export const s = createState<S>({
        \\    name: "s",
        \\    initialState: { v: 1 }
        \\})
        \\
        \\export const selectExpired = createSelector(s, state => useDeadline().isExpired())
        \\
    ;
    try expectRxErr(allocator, "<Module><State from='s' as='s' /><Call fn='noop' in={0} /><Return value={$ctx.noop} /></Module>", &.{
        .{ .path = "s.state.zx", .source = bad_selector_state },
        .{ .path = "noop.zx", .source = noop_zx },
    }, "name", "unknown");
}

test "S5c Gateway schema: Gateway timeout_ms default, Route override, zero disable, and invalid string rejected" {
    const allocator = std.testing.allocator;

    var ok = try analyzeGateway(
        allocator,
        "<Gateway name='api' timeout_ms={500}><Route path='/default' service='svc_a'/><Route path='/fast' service='svc_b' timeout_ms={150}/><Route path='/unbounded' service='svc_c' timeout_ms={0}/></Gateway>",
    );

    defer ok.deinit();

    try std.testing.expect(ok.value == .definition);

    const def = ok.value.definition;

    try std.testing.expectEqual(@as(u32, 500), def.timeout_ms);
    try std.testing.expectEqual(@as(usize, 3), def.routes.len);
    try std.testing.expectEqual(@as(u32, 500), def.routes[0].timeout_ms);
    try std.testing.expectEqual(@as(u32, 150), def.routes[1].timeout_ms);
    try std.testing.expectEqual(@as(u32, 0), def.routes[2].timeout_ms);

    var bad_gw = try analyzeGateway(allocator, "<Gateway name='api' timeout_ms='100'><Route path='/a' service='svc_a'/></Gateway>");

    defer bad_gw.deinit();

    try std.testing.expect(bad_gw.value == .diagnostic);

    var bad_route = try analyzeGateway(allocator, "<Gateway name='api'><Route path='/a' service='svc_a' timeout_ms='100'/></Gateway>");

    defer bad_route.deinit();

    try std.testing.expect(bad_route.value == .diagnostic);
}
