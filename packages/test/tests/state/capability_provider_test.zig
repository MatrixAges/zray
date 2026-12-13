const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const CompileReport = struct {
    bundle: []u8,
    fn_names: [][]const u8,
    fn count(self: CompileReport, sub: []const u8) usize {
        var hits: usize = 0;

        for (self.fn_names) |name| {
            if (std.mem.indexOf(u8, name, sub) != null) hits += 1;
        }

        return hits;
    }
    fn dumpNames(self: CompileReport) void {
        for (self.fn_names, 0..) |name, i| {
            std.debug.print("fn[{d}]: {s}\n", .{ i, name });
        }
    }

    fn deinit(self: CompileReport, allocator: std.mem.Allocator) void {
        allocator.free(self.bundle);

        for (self.fn_names) |name| allocator.free(name);

        allocator.free(self.fn_names);
    }
};

fn compileAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !CompileReport {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);

    defer {
        for (parsed_list) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

        try std.testing.expect(parsed_list[i].value == .node);

        mods[i] = .{ .path = spec.path, .node = parsed_list[i].value.node };
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected capability provider diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("validateIr failure ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.InvalidIr;
    }

    const names = try allocator.alloc([]const u8, contract.program.functions.files.len);

    errdefer allocator.free(names);

    for (contract.program.functions.files, 0..) |f, i| {
        names[i] = try allocator.dupe(u8, f);
    }

    const bundle = try compiler.zig.emitBundle(allocator, contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);

    return .{ .bundle = try allocator.dupe(u8, bundle.source), .fn_names = names };
}

fn expectDiagnosticMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    expected_code: ?[]const u8,
    expected_substr: ?[]const u8,
) !void {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);

    defer {
        for (parsed_list) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

        try std.testing.expect(parsed_list[i].value == .node);

        mods[i] = .{ .path = spec.path, .node = parsed_list[i].value.node };
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic for entry '{s}', but succeeded\n", .{entry});

        return error.TestExpectedDiagnostic;
    }

    if (expected_code) |code| {
        if (!std.mem.eql(u8, code, result.value.diagnostic.code)) {
            std.debug.print(
                "diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
                .{ code, result.value.diagnostic.code, result.value.diagnostic.message },
            );
        }

        try std.testing.expectEqualStrings(code, result.value.diagnostic.code);
    }

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "diagnostic message '{s}' missing substring '{s}'\n",
                .{ result.value.diagnostic.message, sub },
            );

            return error.TestExpectedSubstring;
        }
    }
}

const clock_mono_a_zx =
    \\export type Input = void
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return 1001
    \\}
    \\
;

const clock_unix_a_zx =
    \\export type Input = void
    \\
    \\export type Output = i64
    \\
    \\export default function (in: Input): Output {
    \\    return 2001
    \\}
    \\
;

const clock_sleep_zx =
    \\export type Input = u64
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    if (in > 0) {
    \\        return
    \\    }
    \\}
    \\
;

const clock_barrel_a_zx =
    \\export { default as monotonicNs } from "./clock_mono_a"
    \\export { default as sleepMs } from "./clock_sleep"
    \\export { default as nowUnixNs } from "./clock_unix_a"
    \\
;

const clock_mono_b_zx =
    \\export type Input = void
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return 7777
    \\}
    \\
;

const clock_barrel_b_zx =
    \\export { default as monotonicNs } from "./clock_mono_b"
    \\export { default as sleepMs } from "./clock_sleep"
    \\export { default as nowUnixNs } from "./clock_unix_a"
    \\
;

const read_time_zx =
    \\import { useClock } from "std:time"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const c = useClock()
    \\
    \\    return c.monotonicNs() + in
    \\}
    \\
;

const pure_math_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in * 3 + 1
    \\}
    \\
;

test "Provider capability replaces useClock and does not clone pure siblings" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Provider capability="clock" with="clock_a" />
        \\    <Call fn="read_time" in={$in} />
        \\    <Call fn="pure_math" in={$ctx.read_time} />
        \\    <Return value={$ctx.pure_math} />
        \\</Module>
    ;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{ .path = "clock_a.zx", .source = clock_barrel_a_zx },
            .{ .path = "read_time.zx", .source = read_time_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("read_time.zx::__cap_") == 0 or std.mem.indexOf(u8, report.bundle, "1001") == null) {
        report.dumpNames();
    }

    try std.testing.expect(report.count("read_time.zx::__cap_") >= 1);
    try std.testing.expectEqual(@as(usize, 0), report.count("pure_math.zx::__cap_"));
    try std.testing.expect(std.mem.indexOf(u8, report.bundle, "1001") != null);
}

test "Provider capability supports multi-level RX forwarding and If shadowing with outer restoration" {
    const allocator = std.testing.allocator;

    const checkout_rx =
        \\<Module>
        \\    <Call fn="read_time" in={$in} />
        \\    <Call fn="pure_math" in={$ctx.read_time} />
        \\    <Return value={$ctx.pure_math} />
        \\</Module>
    ;

    const branch_rx =
        \\<Module>
        \\    <If on={$in}>
        \\        <Provider capability="clock" with="clock_b" />
        \\        <Call fn="read_time" in={2} />
        \\        <Return value={$ctx.read_time} />
        \\        <Else>
        \\            <Call fn="read_time" in={3} />
        \\            <Return value={$ctx.read_time} />
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Provider capability="clock" with="clock_a" />
        \\    <Call module="checkout.rx" in={1} />
        \\    <Call module="branch.rx" in={$in} />
        \\    <If on={$in}>
        \\        <Provider capability="clock" with="clock_b" />
        \\        <Call fn="read_time" in={2} />
        \\        <Else>
        \\            <Call fn="read_time" in={3} />
        \\        </Else>
        \\    </If>
        \\    <Call fn="read_time" in={4} />
        \\    <Return value={{ forwarded: $ctx.checkout, branched: $ctx.branch, after: $ctx.read_time }} />
        \\</Module>
    ;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "checkout.rx", .text = checkout_rx },
            .{ .path = "branch.rx", .text = branch_rx },
            .{ .path = "main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{ .path = "clock_a.zx", .source = clock_barrel_a_zx },
            .{ .path = "clock_mono_b.zx", .source = clock_mono_b_zx },
            .{ .path = "clock_b.zx", .source = clock_barrel_b_zx },
            .{ .path = "read_time.zx", .source = read_time_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("read_time.zx::__cap_") < 2 or std.mem.indexOf(u8, report.bundle, "7777") == null) {
        report.dumpNames();
    }

    try std.testing.expectEqual(@as(usize, 0), report.count("pure_math.zx::__cap_"));
    try std.testing.expect(report.count("read_time.zx::__cap_") >= 2);
    try std.testing.expect(std.mem.indexOf(u8, report.bundle, "7777") != null);
}

test "Provider capability intercepts custom use* hooks, passed capability fields, useContext, and Parallel" {
    const allocator = std.testing.allocator;

    const theme_state_zx =
        \\import { createContext } from "std:state"
        \\
        \\export default createContext<u64>(50)
        \\
    ;

    const use_now_zx =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\
        \\    return c.monotonicNs()
        \\}
        \\
    ;

    const read_field_zx =
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = {
        \\    clock: Clock,
        \\    bias: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.clock.monotonicNs() + in.bias
        \\}
        \\
    ;

    const entry_ctx_cap_zx =
        \\import { useContext } from "std:state"
        \\import { useClock } from "std:time"
        \\
        \\import readField from "./read_field"
        \\import theme from "./theme.state"
        \\import useNow from "./use_now"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\    const ctx_bias = useContext(theme)
        \\    const a = useNow()
        \\    const b = readField({ clock: c, bias: ctx_bias + in })
        \\
        \\    return a + b
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Provider context="theme" value={100} />
        \\    <Provider capability="clock" with="test/fixed_clock" />
        \\    <Parallel>
        \\        <Task name="p1">
        \\            <Call fn="entry_ctx_cap" in={1} />
        \\            <Return value={$ctx.entry_ctx_cap} />
        \\        </Task>
        \\        <Task name="p2">
        \\            <Call fn="pure_math" in={5} />
        \\            <Return value={$ctx.pure_math} />
        \\        </Task>
        \\    </Parallel>
        \\    <Return value={$ctx.task.p1 + $ctx.task.p2} />
        \\</Module>
    ;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "test/clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "test/clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "test/clock_sleep.zx", .source = clock_sleep_zx },
            .{
                .path = "test/fixed_clock.zx",
                .source =
                \\export { default as monotonicNs } from "./clock_mono_a"
                \\export { default as sleepMs } from "./clock_sleep"
                \\export { default as nowUnixNs } from "./clock_unix_a"
                \\
                ,
            },
            .{ .path = "use_now.zx", .source = use_now_zx },
            .{ .path = "read_field.zx", .source = read_field_zx },
            .{ .path = "entry_ctx_cap.zx", .source = entry_ctx_cap_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("entry_ctx_cap.zx::__cap_") == 0) {
        report.dumpNames();
    }

    try std.testing.expect(report.count("entry_ctx_cap.zx::__cap_") >= 1);
    try std.testing.expectEqual(@as(usize, 0), report.count("pure_math.zx::__cap_"));
}

test "Provider capability rejects missing methods, type mismatches, unknown capability, mixing, and stateful methods" {
    const allocator = std.testing.allocator;

    // 1. Missing capability method
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="clock" with="incomplete_clock" />
            \\    <Call fn="read_time" in={1} />
            \\    <Return value={$ctx.read_time} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{
                .path = "incomplete_clock.zx",
                .source =
                \\export { default as sleepMs } from "./clock_sleep"
                \\
                ,
            },
            .{ .path = "read_time.zx", .source = read_time_zx },
        },
        "capability",
        "missing method 'monotonicNs'",
    );

    // 2. Signature mismatch
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="clock" with="bad_sig_clock" />
            \\    <Call fn="read_time" in={1} />
            \\    <Return value={$ctx.read_time} />
            \\</Module>
            ,
        }},
        &.{
            .{
                .path = "bad_mono.zx",
                .source =
                \\export type Input = void
                \\
                \\export type Output = string
                \\
                \\export default function (in: Input): Output {
                \\    return "not-a-u64"
                \\}
                \\
                ,
            },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{
                .path = "bad_sig_clock.zx",
                .source =
                \\export { default as monotonicNs } from "./bad_mono"
                \\export { default as sleepMs } from "./clock_sleep"
                \\export { default as nowUnixNs } from "./clock_unix_a"
                \\
                ,
            },
            .{ .path = "read_time.zx", .source = read_time_zx },
        },
        "type_mismatch",
        "incompatible type signature",
    );

    // 3. Unknown capability
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="nonexistent_cap" with="clock_a" />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{ .path = "clock_a.zx", .source = clock_barrel_a_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "capability",
        "unknown capability 'nonexistent_cap'",
    );

    // 4. Mixing context and capability attributes
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider context="theme" capability="clock" with="clock_a" />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{ .path = "clock_a.zx", .source = clock_barrel_a_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "cannot mix context/value and capability/with",
    );

    // 5. Missing with attribute
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="clock" />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "missing_attribute",
        "requires a with attribute",
    );

    // 6. Provider method using useState
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="clock" with="stateful_clock" />
            \\    <Call fn="read_time" in={1} />
            \\    <Return value={$ctx.read_time} />
            \\</Module>
            ,
        }},
        &.{
            .{
                .path = "counter.state.zx",
                .source =
                \\import { createState } from "std:state"
                \\
                \\export type Counter = {
                \\    ticks: u64
                \\}
                \\
                \\export default createState<Counter>({
                \\    name: "counter",
                \\    initialState: { ticks: 0 },
                \\    reducers: {}
                \\})
                \\
                ,
            },
            .{
                .path = "stateful_mono.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import counter from "./counter.state"
                \\
                \\export type Input = void
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [snap, set_counter] = useState(counter)
                \\
                \\    set_counter(draft => {
                \\        draft.ticks += 1
                \\    })
                \\
                \\    return snap.ticks + 1
                \\}
                \\
                ,
            },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{
                .path = "stateful_clock.zx",
                .source =
                \\export { default as sleepMs } from "./clock_sleep"
                \\export { default as nowUnixNs } from "./clock_unix_a"
                \\export { default as monotonicNs } from "./stateful_mono"
                \\
                ,
            },
            .{ .path = "read_time.zx", .source = read_time_zx },
        },
        "capability",
        "cannot directly use useState",
    );
}
