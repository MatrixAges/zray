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
    \\import c from "std:time"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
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

test "Provider capability replaces direct clock calls and does not clone pure siblings" {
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
        \\import c from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return c.monotonicNs()
        \\}
        \\
    ;

    const read_field_zx =
        \\import c from "std:time"
        \\
        \\export type Input = {
        \\    bias: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return c.monotonicNs() + in.bias
        \\}
        \\
    ;

    const entry_ctx_cap_zx =
        \\import { useContext } from "std:state"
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
        \\    const ctx_bias = useContext(theme)
        \\    const a = useNow()
        \\    const b = readField({ bias: ctx_bias + in })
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

test "Provider capability rejects missing methods, type mismatches, unknown capability, and mixing" {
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
}

test "Provider capability propagates useState through a clock caller" {
    const allocator = std.testing.allocator;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <State from="counter" as="counter" />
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
    );

    defer report.deinit(allocator);

    try std.testing.expect(report.count("read_time.zx::__cap_") >= 1);
}

fn compileStateAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !compiler.zig.ModuleBundle {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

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

    return bundle;
}

fn compileBundleAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !compiler.zig.Bundle {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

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

    return compiler.zig.emitBundle(allocator, contract.program);
}

fn runBundleRunner(
    allocator: std.mem.Allocator,
    bundle: compiler.zig.Bundle,
    harness_src: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = harness_src });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{
            "zig", "test", "-OReleaseSmall", "--dep", "gen", "-Mroot=runner.zig",
            "--dep", "zxc_abi", "-Mgen=gen.zig", "-Mzxc_abi=types.zig",
        },
        .cwd = .{ .path = tmp_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(90), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("bundle runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

fn runStateRunner(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    harness_src: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = harness_src });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=runner.zig" });

    var mod_args: std.ArrayList([]const u8) = .empty;

    defer {
        for (mod_args.items) |s| allocator.free(s);

        mod_args.deinit(allocator);
    }

    for (bundle.modules) |mod| {
        try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

        const m_arg = try std.fmt.allocPrint(allocator, "-M{s}={s}.zig", .{ mod.name, mod.name });

        try mod_args.append(allocator, m_arg);
        try argv.append(allocator, m_arg);
    }

    try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

    try argv.appendSlice(allocator, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(90), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("state runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

const log_connected_zx =
    \\import log from "std:log"
    \\
    \\export type Input = void
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    log.error("connected")
    \\}
    \\
;

const log_info_and_error_zx =
    \\import log from "std:log"
    \\
    \\export type Input = void
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    log.info("ready")
    \\    log.error("connected")
    \\}
    \\
;

const emit_metric_zx =
    \\import log from "std:log"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    log.error("metric")
    \\
    \\    return in * 2
    \\}
    \\
;

const wrap_api_zx =
    \\import log from "std:log"
    \\
    \\export type Input = string
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    log.error(`[api] ${in}`)
    \\}
    \\
;

const wrap_db_zx =
    \\import log from "std:log"
    \\
    \\export type Input = string
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    log.error(`[db] ${in}`)
    \\}
    \\
;

const silent_error_zx =
    \\export type Input = string
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\}
    \\
;

test "PW-1 Test 1: nested container Provider onion stacking, auto restoration, and $ctx transparency" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={{ entries: TestLog.LogEntry[], metric: u64 }} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Provider capability="logger.error" with="wrap_db">
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\            <Call fn="log_connected" in={$in} />
        \\            <Call fn="emit_metric" in={7} />
        \\        </Provider>
        \\        <Call fn="log_connected" in={$in} />
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={{ entries: $ctx.entries, metric: $ctx.emit_metric }} />
        \\</Module>
    ;

    const sources = &[_]ProjectSource{
        .{ .path = "log_connected.zx", .source = log_connected_zx },
        .{ .path = "emit_metric.zx", .source = emit_metric_zx },
        .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        .{ .path = "wrap_db.zx", .source = wrap_db_zx },
    };

    const report = try compileAndValidateMulti(allocator, "main.rx", &.{.{ .path = "main.rx", .text = main_rx }}, sources);

    defer report.deinit(allocator);

    try std.testing.expect(report.count("log_connected.zx::__cap_") >= 3);
    try std.testing.expect(report.count("wrap_db.zx::__cap_") >= 1);

    var state_bundle = try compileStateAndValidateMulti(allocator, "main.rx", &.{.{ .path = "main.rx", .text = main_rx }}, sources);

    defer state_bundle.deinit();

    try runStateRunner(allocator, &state_bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "onion stacking order and $ctx transparency" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const out = try req.execute({});
        \\    try std.testing.expectEqual(@as(u64, 14), out.metric);
        \\    try std.testing.expectEqual(@as(usize, 4), out.entries.len);
        \\    try std.testing.expectEqualStrings("error", out.entries[0].level);
        \\    try std.testing.expectEqualStrings("[api] [db] connected", out.entries[0].message);
        \\    try std.testing.expectEqualStrings("error", out.entries[1].level);
        \\    try std.testing.expectEqualStrings("[api] connected", out.entries[1].message);
        \\    try std.testing.expectEqualStrings("error", out.entries[2].level);
        \\    try std.testing.expectEqualStrings("[api] metric", out.entries[2].message);
        \\    try std.testing.expectEqualStrings("error", out.entries[3].level);
        \\    try std.testing.expectEqualStrings("connected", out.entries[3].message);
        \\}
    );
}

test "PW-1 Test 2: inner single-method override truncates outer wrapper without affecting surrounding calls" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Call fn="log_connected" in={$in} />
        \\            <Provider capability="logger.error" with="silent_error">
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
            .{ .path = "silent_error.zx", .source = silent_error_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "inner silent_error truncates only inner call" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute({});
        \\    try std.testing.expectEqual(@as(usize, 2), entries.len);
        \\    try std.testing.expectEqualStrings("[api] connected", entries[0].message);
        \\    try std.testing.expectEqualStrings("[api] connected", entries[1].message);
        \\}
    );
}

test "PW-1 Test 3: duplicate same wrapper nested twice composes cleanly without recursion" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Provider capability="logger.error" with="wrap_api">
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "duplicate wrapper stacks twice" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute({});
        \\    try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\    try std.testing.expectEqualStrings("[api] [api] connected", entries[0].message);
        \\}
    );
}

test "PW-1 Test 4: outer whole-capability Provider passes unwrapped methods straight through inner single-method override" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Call fn="log_info_and_error" in={$in} />
        \\        </Provider>
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_info_and_error.zx", .source = log_info_and_error_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "log.info passes through unmutated while log.error is wrapped" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute({});
        \\    try std.testing.expectEqual(@as(usize, 2), entries.len);
        \\    try std.testing.expectEqualStrings("info", entries[0].level);
        \\    try std.testing.expectEqualStrings("ready", entries[0].message);
        \\    try std.testing.expectEqualStrings("error", entries[1].level);
        \\    try std.testing.expectEqualStrings("[api] connected", entries[1].message);
        \\}
    );
}

test "PW-1 Test 5: cap.method supports default and named exports, Return inside Provider/If, and rejects unreachable steps after Provider" {
    const allocator = std.testing.allocator;

    const named_wrap_api_zx =
        \\export { default as error } from "./wrap_api"
        \\
    ;

    const log_u64_zx =
        \\import log from "std:log"
        \\
        \\export type Input = u64
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in < 1000) {
        \\        log.error("connected")
        \\    }
        \\}
        \\
    ;

    const noop_u64_zx =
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

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={u64} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="named_wrap_api">
        \\            <If on={$in > 0}>
        \\                <Provider capability="logger.error" with="wrap_db">
        \\                    <Call fn="log_u64" in={$in} />
        \\                    <Call fn="std:test/log.entries" />
        \\                    <Return value={$ctx.entries} />
        \\                </Provider>
        \\            </If>
        \\            <Call fn="log_u64" in={$in} />
        \\        </Provider>
        \\        <Call fn="noop_u64" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\        <Return value={$ctx.entries} />
        \\    </Provider>
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_u64.zx", .source = log_u64_zx },
            .{ .path = "noop_u64.zx", .source = noop_u64_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
            .{ .path = "named_wrap_api.zx", .source = named_wrap_api_zx },
            .{ .path = "wrap_db.zx", .source = wrap_db_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "named and default cap.method with Return inside If and Provider" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const entries = try req.execute(1);
        \\        try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\        try std.testing.expectEqualStrings("[api] [db] connected", entries[0].message);
        \\    }
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const entries = try req.execute(0);
        \\        try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\        try std.testing.expectEqualStrings("[api] connected", entries[0].message);
        \\    }
        \\}
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Provider capability="logger" with="std:test/log">
            \\        <Return value={$in + 1} />
            \\    </Provider>
            \\    <Call fn="emit_metric" in={$in} />
            \\    <Return value={$ctx.emit_metric} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "emit_metric.zx", .source = emit_metric_zx },
        },
        "return_path",
        "unreachable",
    );
}

test "PW-1 Test 6: cross-.rx sub-module stacking and sealing" {
    const allocator = std.testing.allocator;

    const sub_wrap_rx =
        \\<Module>
        \\    <Args in={void} out={void} />
        \\    <Provider capability="logger.error" with="wrap_db">
        \\        <Call fn="log_connected" in={$in} />
        \\    </Provider>
        \\</Module>
    ;

    const sub_silent_rx =
        \\<Module>
        \\    <Args in={void} out={void} />
        \\    <Provider capability="logger.error" with="silent_error">
        \\        <Call fn="log_connected" in={$in} />
        \\    </Provider>
        \\</Module>
    ;

    const noop_bool_zx =
        \\export type Input = bool
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={bool} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <If on={$in}>
        \\                <Call module="sub_wrap.rx" />
        \\                <Else>
        \\                    <Call module="sub_silent.rx" />
        \\                </Else>
        \\            </If>
        \\        </Provider>
        \\        <Call fn="noop_bool" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "sub_wrap.rx", .text = sub_wrap_rx },
            .{ .path = "sub_silent.rx", .text = sub_silent_rx },
            .{ .path = "main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "noop_bool.zx", .source = noop_bool_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
            .{ .path = "wrap_db.zx", .source = wrap_db_zx },
            .{ .path = "silent_error.zx", .source = silent_error_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "cross-rx sub-module stacks when inner forwards and seals when inner truncates" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const entries = try req.execute(true);
        \\        try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\        try std.testing.expectEqualStrings("[api] [db] connected", entries[0].message);
        \\    }
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const entries = try req.execute(false);
        \\        try std.testing.expectEqual(@as(usize, 0), entries.len);
        \\    }
        \\}
    );
}

test "PW-1 Test 7: useEffect inside Call inherits enclosing container Provider stack" {
    const allocator = std.testing.allocator;

    const effect_logger_zx =
        \\import log from "std:log"
        \\import { useEffect } from "std:state"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    useEffect(() => {
        \\        log.error(in)
        \\    })
        \\
        \\    return in.length
        \\}
        \\
    ;

    const noop_str_zx =
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={string} out={{ len: u64, entries: TestLog.LogEntry[] }} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Provider capability="logger.error" with="wrap_db">
        \\                <Call fn="effect_logger" in={$in} />
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="noop_str" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={{ len: $ctx.effect_logger, entries: $ctx.entries }} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "effect_logger.zx", .source = effect_logger_zx },
            .{ .path = "noop_str.zx", .source = noop_str_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
            .{ .path = "wrap_db.zx", .source = wrap_db_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "useEffect inherits enclosing container Provider onion stack" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const out = try req.execute("deferred");
        \\    try std.testing.expectEqual(@as(u64, 8), out.len);
        \\    try std.testing.expectEqual(@as(usize, 1), out.entries.len);
        \\    try std.testing.expectEqualStrings("[api] [db] deferred", out.entries[0].message);
        \\}
    );
}

test "PW-1 Test 8: negative diagnostics for cap.method typos, malformed targets, signature mismatch, and Transaction nesting" {
    const allocator = std.testing.allocator;

    const base_sources = [_]ProjectSource{
        .{ .path = "log_connected.zx", .source = log_connected_zx },
        .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        .{ .path = "emit_metric.zx", .source = emit_metric_zx },
        .{
            .path = "bad_error_sig.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = void
            \\
            \\export default function (in: Input): Output {
            \\}
            \\
            ,
        },
    };

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.eror" with="wrap_api">
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &base_sources,
        "capability",
        "unknown method 'eror' for capability 'logger'",
    );

    for ([_][]const u8{ "logger.", ".error", "a.b.c" }) |bad_target| {
        const rx_text = try std.fmt.allocPrint(
            allocator,
            \\<Module>
            \\    <Provider capability="{s}" with="wrap_api">
            \\        <Call fn="log_connected" in={{$in}} />
            \\    </Provider>
            \\</Module>
            ,
            .{bad_target},
        );

        defer allocator.free(rx_text);

        try expectDiagnosticMulti(
            allocator,
            "main.rx",
            &.{.{ .path = "main.rx", .text = rx_text }},
            &base_sources,
            "capability",
            "invalid capability target",
        );
    }

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="bad_error_sig">
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &base_sources,
        "type_mismatch",
        "incompatible type signature",
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={void} out={u64} />
            \\    <Transaction>
            \\        <Provider capability="logger" with="std:test/log">
            \\            <Return value={1} />
            \\        </Provider>
            \\    </Transaction>
            \\    <Return value={0} />
            \\</Module>
            ,
        }},
        &base_sources,
        null,
        "<Return> is not allowed inside <Transaction>",
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={void} out={u64} />
            \\    <Transaction>
            \\        <Provider capability="logger" with="std:test/log">
            \\            <Parallel>
            \\                <Call fn="emit_metric" in={1} />
            \\                <Call fn="log_connected" in={$in} />
            \\            </Parallel>
            \\        </Provider>
            \\    </Transaction>
            \\    <Return value={0} />
            \\</Module>
            ,
        }},
        &base_sources,
        null,
        "<Parallel> is not allowed inside <Transaction>",
    );
}

fn classifyProviderDigest(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
) ![]u8 {
    var parsed = try rx.parseXml(allocator, main_rx);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer result.deinit();

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    const report = try compiler.project.test_tier.classify(
        allocator,
        allocator,
        contract.program.functions,
        contract.program.types,
        contract.program.native_modules,
        &contract.program,
        if (contract.entry_function) |id| &.{@backingInt(id)} else &.{},
        contract.provider_bindings,
        false,
    );

    defer {
        allocator.free(report.transitive_ir_digest);

        for (report.capabilities) |cap| allocator.free(cap);

        allocator.free(report.capabilities);
    }

    return @constCast(report.provider_bindings_digest);
}

test "PW-1 Test 9: TestTier provider_bindings_digest distinguishes swapped layer order and nested vs sibling scopes" {
    const allocator = std.testing.allocator;

    const sources = &[_]ProjectSource{
        .{ .path = "log_connected.zx", .source = log_connected_zx },
        .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        .{ .path = "wrap_db.zx", .source = wrap_db_zx },
    };

    const onion_ab_rx =
        \\<Module>
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Provider capability="logger.error" with="wrap_db">
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\        </Provider>
        \\    </Provider>
        \\</Module>
    ;

    const onion_ba_rx =
        \\<Module>
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_db">
        \\            <Provider capability="logger.error" with="wrap_api">
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\        </Provider>
        \\    </Provider>
        \\</Module>
    ;

    const sibling_ab_rx =
        \\<Module>
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="wrap_api">
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\        <Provider capability="logger.error" with="wrap_db">
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\    </Provider>
        \\</Module>
    ;

    const digest_ab = try classifyProviderDigest(allocator, onion_ab_rx, sources);

    defer allocator.free(digest_ab);

    const digest_ba = try classifyProviderDigest(allocator, onion_ba_rx, sources);

    defer allocator.free(digest_ba);

    const digest_sib = try classifyProviderDigest(allocator, sibling_ab_rx, sources);

    defer allocator.free(digest_sib);

    try std.testing.expect(digest_ab.len > 0);
    try std.testing.expect(!std.mem.eql(u8, digest_ab, digest_ba));
    try std.testing.expect(!std.mem.eql(u8, digest_ab, digest_sib));
    try std.testing.expect(!std.mem.eql(u8, digest_ba, digest_sib));
}

const tag_error_zx =
    \\import log from "std:log"
    \\
    \\export type Input = string
    \\
    \\export type Context = { name: string }
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input, { name }: Context): Output {
    \\    log.error(`[${name}] ${in}`)
    \\}
    \\
;

test "PW-2 Test 1: nested constant args onion layering and out-of-scope recovery" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        \\            <Provider capability="logger.error" with="tag_error" args={{ name: "db" }}>
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\        <Call fn="log_connected" in={$in} />
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "Tag(api) + Tag(db) constant args onion layering" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute({});
        \\    try std.testing.expectEqual(@as(usize, 3), entries.len);
        \\    try std.testing.expectEqualStrings("[api] [db] connected", entries[0].message);
        \\    try std.testing.expectEqualStrings("[api] connected", entries[1].message);
        \\    try std.testing.expectEqualStrings("connected", entries[2].message);
        \\}
    );
}

test "PW-2 Test 2: Input = void wrapper with Context destructuring" {
    const allocator = std.testing.allocator;

    const offset_clock_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Context = { offset: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input, { offset }: Context): Output {
        \\    return clock.monotonicNs() + offset
        \\}
        \\
    ;

    const read_void_clock_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return clock.monotonicNs()
        \\}
        \\
    ;

    const read_void_base_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return clock.monotonicNs()
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={void} out={{ wrapped: u64, base: u64 }} />
        \\    <Provider capability="clock" with="clock_a">
        \\        <Provider capability="clock.monotonicNs" with="offset_clock" args={{ offset: 500 }}>
        \\            <Call fn="read_void_clock" in={$in} />
        \\        </Provider>
        \\        <Call fn="read_void_base" in={$in} />
        \\    </Provider>
        \\    <Return value={{ wrapped: $ctx.read_void_clock, base: $ctx.read_void_base }} />
        \\</Module>
    ;

    const bundle = try compileBundleAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "clock_mono_a.zx", .source = clock_mono_a_zx },
            .{ .path = "clock_unix_a.zx", .source = clock_unix_a_zx },
            .{ .path = "clock_sleep.zx", .source = clock_sleep_zx },
            .{ .path = "clock_a.zx", .source = clock_barrel_a_zx },
            .{ .path = "offset_clock.zx", .source = offset_clock_zx },
            .{ .path = "read_void_clock.zx", .source = read_void_clock_zx },
            .{ .path = "read_void_base.zx", .source = read_void_base_zx },
        },
    );

    defer bundle.deinit(allocator);

    try runBundleRunner(allocator, bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "Input = void method wrapped by Context" {
        \\    const out = try gen.executeIn(std.testing.allocator, {});
        \\    try std.testing.expectEqual(@as(u64, 1501), out.wrapped);
        \\    try std.testing.expectEqual(@as(u64, 1001), out.base);
        \\}
    );
}

test "PW-2 Test 3: identifier ctx: Context and nested object destructuring with alias" {
    const allocator = std.testing.allocator;

    const ident_wrap_zx =
        \\import log from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Context = { name: string }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input, ctx: Context): Output {
        \\    log.error(`[${ctx.name}] ${in}`)
        \\}
        \\
    ;

    const nested_wrap_zx =
        \\import log from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Context = { prefix: string, meta: { tag: string } }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input, { prefix, meta: { tag: label } }: Context): Output {
        \\    log.error(`[${prefix}:${label}] ${in}`)
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={void} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="ident_wrap" args={{ name: "ident" }}>
        \\            <Provider
        \\                capability="logger.error"
        \\                with="nested_wrap"
        \\                args={{ prefix: "svc", meta: { tag: "v2" } }}
        \\            >
        \\                <Call fn="log_connected" in={$in} />
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="std:test/log.entries" in={$in} />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "ident_wrap.zx", .source = ident_wrap_zx },
            .{ .path = "nested_wrap.zx", .source = nested_wrap_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "identifier ctx and nested destructuring alias" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute({});
        \\    try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\    try std.testing.expectEqualStrings("[ident] [svc:v2] connected", entries[0].message);
        \\}
    );
}

test "PW-2 Test 4: dynamic args from $in bubbling through multi-hop pure ZX helper chain" {
    const allocator = std.testing.allocator;

    const helper_b_zx =
        \\import log from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    log.error(in)
        \\
        \\    return in.length
        \\}
        \\
    ;

    const helper_a_zx =
        \\import helperB from "./helper_b"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helperB(in) + 1
        \\}
        \\
    ;

    const entry_chain_zx =
        \\import helperA from "./helper_a"
        \\
        \\export type Input = { msg: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helperA(in.msg)
        \\}
        \\
    ;

    const noop_tenant_zx =
        \\export type Input = { tenant: string, msg: string }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.tenant.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={{ tenant: string, msg: string }} out={{ n: u64, entries: TestLog.LogEntry[] }} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        \\            <Provider capability="logger.error" with="tag_error" args={{ name: $in.tenant }}>
        \\                <Call fn="entry_chain" in={{ msg: $in.msg }} />
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="noop_tenant" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={{ n: $ctx.entry_chain, entries: $ctx.entries }} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "tag_error.zx", .source = tag_error_zx },
            .{ .path = "helper_b.zx", .source = helper_b_zx },
            .{ .path = "helper_a.zx", .source = helper_a_zx },
            .{ .path = "entry_chain.zx", .source = entry_chain_zx },
            .{ .path = "noop_tenant.zx", .source = noop_tenant_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "dynamic $in args bubble across multi-hop pure ZX helper chain" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const out = try req.execute(.{ .tenant = "acme", .msg = "ready" });
        \\        try std.testing.expectEqual(@as(u64, 6), out.n);
        \\        try std.testing.expectEqual(@as(usize, 1), out.entries.len);
        \\        try std.testing.expectEqualStrings("[api] [acme] ready", out.entries[0].message);
        \\    }
        \\    {
        \\        var state = State{ .arena = &arena };
        \\        defer state.deinit();
        \\        try state.initialize();
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const out = try req.execute(.{ .tenant = "beta", .msg = "done" });
        \\        try std.testing.expectEqual(@as(u64, 5), out.n);
        \\        try std.testing.expectEqual(@as(usize, 1), out.entries.len);
        \\        try std.testing.expectEqualStrings("[api] [beta] done", out.entries[0].message);
        \\    }
        \\}
    );
}

test "PW-2 Test 5: nested dynamic args ($in.outer + $in.inner) plus $ctx.* and $state.* args" {
    const allocator = std.testing.allocator;

    const cfg_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Cfg = { label: string }
        \\
        \\export default createState<Cfg>({
        \\    name: "cfg",
        \\    initialState: { label: "st" },
        \\    reducers: {}
        \\})
        \\
    ;

    const compute_tag_zx =
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return `ctx-${in}`
        \\}
        \\
    ;

    const nested_wrap_zx =
        \\import log from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Context = { outer: string, meta: { inner: string } }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input, { outer, meta: { inner } }: Context): Output {
        \\    log.error(`[${outer}/${inner}] ${in}`)
        \\}
        \\
    ;

    const noop_void_zx =
        \\export type Input = { outer: string, inner: string, tag: string }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.tag.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={{ outer: string, inner: string, tag: string }} out={TestLog.LogEntry[]} />
        \\    <State from="cfg.state" as="cfg" />
        \\    <Call fn="compute_tag" in={$in.tag} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: $state.cfg.label }}>
        \\            <Provider capability="logger.error" with="tag_error" args={{ name: $ctx.compute_tag }}>
        \\                <Provider
        \\                    capability="logger.error"
        \\                    with="nested_wrap"
        \\                    args={{ outer: $in.outer, meta: { inner: $in.inner } }}
        \\                >
        \\                    <Call fn="noop_void" in={$in} />
        \\                    <Call fn="log_connected" />
        \\                </Provider>
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="noop_void" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "cfg.state.zx", .source = cfg_state_zx },
            .{ .path = "compute_tag.zx", .source = compute_tag_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
            .{ .path = "nested_wrap.zx", .source = nested_wrap_zx },
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "noop_void.zx", .source = noop_void_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "nested dynamic $in + $ctx + $state args stack cleanly" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute(.{ .outer = "edge", .inner = "us", .tag = "v9" });
        \\    try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\    try std.testing.expectEqualStrings("[st] [ctx-v9] [edge/us] connected", entries[0].message);
        \\}
    );
}

test "PW-2 Test 6: cross-.rx sub-module dynamic args stacking" {
    const allocator = std.testing.allocator;

    const noop_str_zx =
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const sub_rx =
        \\<Module>
        \\    <Args in={string} out={void} />
        \\    <Provider capability="logger.error" with="tag_error" args={{ name: $in }}>
        \\        <Call fn="noop_str" in={$in} />
        \\        <Call fn="log_connected" />
        \\    </Provider>
        \\</Module>
    ;

    const noop_pair_zx =
        \\export type Input = { outer: string, inner: string }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.outer.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={{ outer: string, inner: string }} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: $in.outer }}>
        \\            <Call module="sub.rx" in={$in.inner} />
        \\        </Provider>
        \\        <Call fn="noop_pair" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "sub.rx", .text = sub_rx },
            .{ .path = "main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "noop_str.zx", .source = noop_str_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "noop_pair.zx", .source = noop_pair_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "cross-.rx sub-module dynamic args stack cleanly" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute(.{ .outer = "gw", .inner = "auth" });
        \\    try std.testing.expectEqual(@as(usize, 1), entries.len);
        \\    try std.testing.expectEqualStrings("[gw] [auth] connected", entries[0].message);
        \\}
    );
}

test "PW-2 Test 7: useEffect inherits Provider with constant and dynamic args" {
    const allocator = std.testing.allocator;

    const effect_logger_zx =
        \\import log from "std:log"
        \\import { useEffect } from "std:state"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    useEffect(() => {
        \\        log.error(in)
        \\    })
        \\
        \\    return in.length
        \\}
        \\
    ;

    const noop_req_zx =
        \\export type Input = { tenant: string, msg: string }
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.tenant.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={{ tenant: string, msg: string }} out={{ len: u64, entries: TestLog.LogEntry[] }} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        \\            <Provider capability="logger.error" with="tag_error" args={{ name: $in.tenant }}>
        \\                <Call fn="effect_logger" in={$in.msg} />
        \\            </Provider>
        \\        </Provider>
        \\        <Call fn="noop_req" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={{ len: $ctx.effect_logger, entries: $ctx.entries }} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "effect_logger.zx", .source = effect_logger_zx },
            .{ .path = "noop_req.zx", .source = noop_req_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "useEffect inherits enclosing constant and dynamic args stack" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const out = try req.execute(.{ .tenant = "worker", .msg = "flushed" });
        \\    try std.testing.expectEqual(@as(u64, 7), out.len);
        \\    try std.testing.expectEqual(@as(usize, 1), out.entries.len);
        \\    try std.testing.expectEqualStrings("[api] [worker] flushed", out.entries[0].message);
        \\}
    );
}

test "PW-2 Test 8: whole-capability module with mixed Context and non-Context methods" {
    const allocator = std.testing.allocator;

    const my_info_zx =
        \\import log from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    log.info(`plain:${in}`)
        \\}
        \\
    ;

    const my_logger_zx =
        \\export { default as info } from "./my_info"
        \\export { default as error } from "./tag_error"
        \\
    ;

    const noop_str_zx =
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in.is_empty) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="std:test/log" as="TestLog" />
        \\    <Args in={string} out={TestLog.LogEntry[]} />
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger" with="my_logger" args={{ name: $in }}>
        \\            <Call fn="noop_str" in={$in} />
        \\            <Call fn="log_info_and_error" />
        \\        </Provider>
        \\        <Call fn="noop_str" in={$in} />
        \\        <Call fn="std:test/log.entries" />
        \\    </Provider>
        \\    <Return value={$ctx.entries} />
        \\</Module>
    ;

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "log_info_and_error.zx", .source = log_info_and_error_zx },
            .{ .path = "my_info.zx", .source = my_info_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
            .{ .path = "my_logger.zx", .source = my_logger_zx },
            .{ .path = "noop_str.zx", .source = noop_str_zx },
        },
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "whole-capability Provider passes args only to Context-bearing methods" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const entries = try req.execute("billing");
        \\    try std.testing.expectEqual(@as(usize, 2), entries.len);
        \\    try std.testing.expectEqualStrings("info", entries[0].level);
        \\    try std.testing.expectEqualStrings("plain:ready", entries[0].message);
        \\    try std.testing.expectEqualStrings("error", entries[1].level);
        \\    try std.testing.expectEqualStrings("[billing] connected", entries[1].message);
        \\}
    );
}

test "PW-2 Test 9: TestTier provider_bindings_digest sensitivity to Provider args" {
    const allocator = std.testing.allocator;

    const sources = &[_]ProjectSource{
        .{ .path = "log_connected.zx", .source = log_connected_zx },
        .{ .path = "tag_error.zx", .source = tag_error_zx },
    };

    const api_rx =
        \\<Module>
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\    </Provider>
        \\</Module>
    ;

    const v2_rx =
        \\<Module>
        \\    <Provider capability="logger" with="std:test/log">
        \\        <Provider capability="logger.error" with="tag_error" args={{ name: "v2" }}>
        \\            <Call fn="log_connected" in={$in} />
        \\        </Provider>
        \\    </Provider>
        \\</Module>
    ;

    const digest_api = try classifyProviderDigest(allocator, api_rx, sources);

    defer allocator.free(digest_api);

    const digest_v2 = try classifyProviderDigest(allocator, v2_rx, sources);

    defer allocator.free(digest_v2);

    try std.testing.expect(digest_api.len > 0);
    try std.testing.expect(!std.mem.eql(u8, digest_api, digest_v2));
}

test "PW-2 Test 10: negative diagnostics for Context, args, direct Call, and legacy $store" {
    const allocator = std.testing.allocator;

    // 1. Non-object Context
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="bad_ctx_scalar" args={{ name: "api" }}>
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{
                .path = "bad_ctx_scalar.zx",
                .source =
                \\export type Input = string
                \\
                \\export type Context = string
                \\
                \\export type Output = void
                \\
                \\export default function (in: Input, ctx: Context): Output {
                \\}
                \\
                ,
            },
        },
        null,
        "Context must be an object type",
    );

    // 2. mut on Context parameter
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="mut_ctx" args={{ name: "api" }}>
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{
                .path = "mut_ctx.zx",
                .source =
                \\export type Input = string
                \\
                \\export type Context = { name: string }
                \\
                \\export type Output = void
                \\
                \\export default function (in: Input, mut ctx: Context): Output {
                \\}
                \\
                ,
            },
        },
        null,
        null,
    );

    // 3. Seq<T> and Cursor<T> generators with Context
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Call fn="seq_with_ctx" in={1} />
            \\    <Return value={$ctx.seq_with_ctx} />
            \\</Module>
            ,
        }},
        &.{.{
            .path = "seq_with_ctx.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Context = { name: string }
            \\
            \\export type Output = Seq<u64>
            \\
            \\export default function (in: Input, ctx: Context): Output {
            \\    yield in
            \\}
            \\
            ,
        }},
        null,
        null,
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Call fn="cursor_with_ctx" in={1} />
            \\    <Return value={$ctx.cursor_with_ctx} />
            \\</Module>
            ,
        }},
        &.{.{
            .path = "cursor_with_ctx.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Context = { name: string }
            \\
            \\export type Output = Cursor<u64>
            \\
            \\export default function (in: Input, ctx: Context): Output {
            \\    yield in
            \\}
            \\
            ,
        }},
        null,
        null,
    );

    // 4. Mixing args with context/value or state
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider context="theme" value={1} args={{ name: "api" }}>
            \\        <Call fn="pure_math" in={1} />
            \\    </Provider>
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        null,
        null,
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider state="counter" args={{ name: "api" }}>
            \\        <Call fn="pure_math" in={1} />
            \\    </Provider>
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        null,
        null,
    );

    // 5. Missing args when target declares Context
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="tag_error">
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
        null,
        null,
    );

    // 6. Extra args when target does not declare Context
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="wrap_api" args={{ name: "api" }}>
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "wrap_api.zx", .source = wrap_api_zx },
        },
        null,
        null,
    );

    // 7. Type mismatch in constant args and dynamic args
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="logger.error" with="tag_error" args={{ name: 42 }}>
            \\        <Call fn="log_connected" in={$in} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "log_connected.zx", .source = log_connected_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
        null,
        null,
    );

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={{ count: u64 }} out={void} />
            \\    <Provider capability="logger.error" with="tag_error" args={{ name: $in.count }}>
            \\        <Call fn="emit_metric" in={$in.count} />
            \\    </Provider>
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "emit_metric.zx", .source = emit_metric_zx },
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
        "type_mismatch",
        null,
    );

    // 8. Direct RX Call to a Context-bearing .zx function
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={string} out={void} />
            \\    <Call fn="tag_error" in={$in} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "tag_error.zx", .source = tag_error_zx },
        },
        null,
        null,
    );

    // 9. Legacy { $store } header syntax rejected
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="legacy_store_fn" in={$in} />
            \\    <Return value={$ctx.legacy_store_fn} />
            \\</Module>
            ,
        }},
        &.{.{
            .path = "legacy_store_fn.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input, { $store }): Output {
            \\    return in
            \\}
            \\
            ,
        }},
        null,
        null,
    );
}
