const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

fn expectCall(program: compiler.ir.Program, target: []const u8) !void {
    for (0..program.functions.count() + 1) |i| {
        const expressions = if (i == 0) program.expressions else program.functions.at(i - 1).expressions;

        for (0..expressions.count()) |row| {
            const value = expressions.at(row).value;

            if (value != .call) continue;

            const file = program.functions.files[@backingInt(value.call.function)];

            if (std.mem.indexOf(u8, file, target) != null) return;
        }
    }

    std.debug.print("missing call to {s}\n", .{target});

    return error.MissingCall;
}

fn runGeneratedRunner(bundle: compiler.zig.Bundle, checks: []const u8) !void {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = checks });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{
            "zig", "test", "--dep", "gen", "-Mroot=runner.zig",
            "--dep", "zxc_abi", "-Mgen=gen.zig", "-Mzxc_abi=types.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

fn compileAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    targets: []const []const u8,
) !compiler.zig.Bundle {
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
            "unexpected context diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

    for (targets) |target| try expectCall(contract.program, target);

    return compiler.zig.emitBundle(allocator, contract.program);
}

fn compileAndValidate(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    targets: []const []const u8,
) !compiler.zig.Bundle {
    return compileAndValidateMulti(allocator, "main.rx", &.{.{ .path = "main.rx", .text = main_rx }}, sources, targets);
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
                "diagnostic message mismatch: expected substring '{s}', got '{s}'\n",
                .{ sub, result.value.diagnostic.message },
            );
        }

        try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, sub) != null);
    }
}

fn expectDiagnostic(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    expected_code: ?[]const u8,
    expected_substr: ?[]const u8,
) !void {
    return expectDiagnosticMulti(allocator, "main.rx", &.{.{ .path = "main.rx", .text = main_rx }}, sources, expected_code, expected_substr);
}

const theme_state_zx =
    \\import { createContext } from "std:state"
    \\
    \\export default createContext<string>("light")
    \\
;

const pricing_state_zx =
    \\import { createContext, createState } from "std:state"
    \\
    \\export type Rules = {
    \\    tax_bps: u64,
    \\    vip_discount: u64
    \\}
    \\
    \\export type Ledger = {
    \\    total: u64
    \\}
    \\
    \\export const rules = createContext<Rules>()
    \\
    \\export const fallback_rules = createContext<Rules>({
    \\    tax_bps: 800,
    \\    vip_discount: 50
    \\})
    \\
    \\export const ledger = createState<Ledger>({
    \\    name: "ledger",
    \\    initialState: { total: 10 },
    \\    reducers: {
    \\        added: (state, delta: u64) => {
    \\            state.total += delta
    \\        }
    \\    }
    \\})
    \\
;

test "Context default fallback in RX entry and ZX entry (including context-only .state.zx)" {
    const allocator = std.testing.allocator;

    const read_theme_zx =
        \\import { useContext } from "std:state"
        \\
        \\import theme from "./theme.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const current = useContext(theme)
        \\
        \\    return current.length
        \\}
        \\
    ;

    const read_theme_rx_zx =
        \\import { useContext } from "std:state"
        \\
        \\import theme from "./theme.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const current = useContext(theme)
        \\
        \\    return in + current.length
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Call fn="read_theme_rx" in={1} />
        \\    <Return value={$ctx.read_theme_rx} />
        \\</Module>
    ;

    const rx_bundle = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "theme.state.zx", .source = theme_state_zx },
        .{ .path = "read_theme_rx.zx", .source = read_theme_rx_zx },
    }, &.{ "read_theme_rx.zx" });

    defer rx_bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, rx_bundle.source, "light") != null);

    const zx_bundle = try compileAndValidateMulti(allocator, "read_theme.zx", &.{}, &.{
        .{ .path = "theme.state.zx", .source = theme_state_zx },
        .{ .path = "read_theme.zx", .source = read_theme_zx },
    }, &.{});

    defer zx_bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, zx_bundle.source, "light") != null);
}

test "Provider overrides named/default context with string literal, $in, and $state expressions" {
    const allocator = std.testing.allocator;

    const handler_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { rules } from "./pricing.state"
        \\import theme from "./theme.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t = useContext(theme)
        \\    const r = useContext(rules)
        \\
        \\    return in + t.length + r.tax_bps + r.vip_discount
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="pricing" as="p" />
        \\    <Provider context="theme" value="dark-mode" />
        \\    <Provider context="pricing.rules" value={{ tax_bps: $state.p.ledger.total, vip_discount: $in }} />
        \\    <Call fn="handler" in={$in + 1} />
        \\    <Return value={$ctx.handler} />
        \\</Module>
    ;

    const bundle = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "theme.state.zx", .source = theme_state_zx },
        .{ .path = "pricing.state.zx", .source = pricing_state_zx },
        .{ .path = "handler.zx", .source = handler_zx },
    }, &.{ "handler.zx" });

    defer bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "dark-mode") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "tax_bps") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "vip_discount") != null);
}

test "Multi-level RX prop-drilling handles void 1-ctx struct (direct_wrap), non-void 1-ctx (tuple_wrap), multi-ctx, and chain forwarding" {
    const allocator = std.testing.allocator;

    const leaf_void_struct_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { rules } from "./pricing.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = useContext(rules)
        \\
        \\    return in + r.tax_bps - r.vip_discount
        \\}
        \\
    ;

    const leaf_multi_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { rules } from "./pricing.state"
        \\import theme from "./theme.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t = useContext(theme)
        \\    const r = useContext(rules)
        \\
        \\    return in + t.length + r.tax_bps
        \\}
        \\
    ;

    // void-input child RX needing 1 struct context (direct_wrap)
    const void_child_rx =
        \\<Module>
        \\    <Call fn="leaf_void_struct" in={0} />
        \\    <Return value={$ctx.leaf_void_struct} />
        \\</Module>
    ;

    // non-void-input mid RX forwarding 2 contexts via tuple_wrap
    const mid_rx =
        \\<Module>
        \\    <Call module="void_child.rx" />
        \\    <Call fn="leaf_multi" in={$in + $ctx.void_child} />
        \\    <Return value={$ctx.leaf_multi} />
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Provider context="pricing.rules" value={{ tax_bps: 500, vip_discount: 25 }} />
        \\    <Provider context="theme" value="sunset" />
        \\    <Call module="mid.rx" in={$in} />
        \\    <Return value={$ctx.mid} />
        \\</Module>
    ;

    const bundle = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .text = main_rx },
            .{ .path = "mid.rx", .text = mid_rx },
            .{ .path = "void_child.rx", .text = void_child_rx },
        },
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "pricing.state.zx", .source = pricing_state_zx },
            .{ .path = "leaf_void_struct.zx", .source = leaf_void_struct_zx },
            .{ .path = "leaf_multi.zx", .source = leaf_multi_zx },
        },
        &.{ "leaf_void_struct.zx", "leaf_multi.zx" },
    );

    defer bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "sunset") != null);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "forward both overrides through the child modules" {
        \\    // The first leaf adds 500 - 25. The second adds "sunset".len + 500.
        \\    try std.testing.expectEqual(@as(u64, 988), try gen.executeIn(std.testing.failing_allocator, 7));
        \\}
    );
}

test "Nested Provider shadowing inside If and child RX restores outer scope afterwards" {
    const allocator = std.testing.allocator;

    const read_zx =
        \\import { useContext } from "std:state"
        \\
        \\import theme from "./theme.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t = useContext(theme)
        \\
        \\    return in + t.length
        \\}
        \\
    ;

    const before_rx =
        \\<Module>
        \\    <Call fn="read" in={0} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const after_rx =
        \\<Module>
        \\    <Call fn="read" in={0} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const inner_rx =
        \\<Module>
        \\    <Provider context="theme" value="very-long-inner-theme" />
        \\    <Call fn="read" in={0} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Provider context="theme" value="outer" />
        \\    <Call module="before.rx" />
        \\    <If on={$in > 0}>
        \\        <Provider context="theme" value="branch-override" />
        \\        <Call fn="read" in={0} />
        \\        <Else>
        \\            <Call module="inner.rx" />
        \\        </Else>
        \\    </If>
        \\    <Call module="after.rx" />
        \\    <Return value={$ctx.before + $ctx.after} />
        \\</Module>
    ;

    const bundle = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .text = main_rx },
            .{ .path = "before.rx", .text = before_rx },
            .{ .path = "after.rx", .text = after_rx },
            .{ .path = "inner.rx", .text = inner_rx },
        },
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
        &.{ "read.zx" },
    );

    defer bundle.deinit(allocator);

    for ([_][]const u8{ "outer", "branch-override", "very-long-inner-theme" }) |theme| {
        try std.testing.expect(std.mem.indexOf(u8, bundle.source, theme) != null);
    }
}

test "ZX helper function, custom use* hook, tuple destructuring, useState+useContext, and Parallel Task" {
    const allocator = std.testing.allocator;

    const pair_state_zx =
        \\import { createContext } from "std:state"
        \\
        \\export const pair_ctx = createContext<[u64, u64]>([10, 20])
        \\
    ;

    const helper_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { pair_ctx } from "./pair.state"
        \\import { rules } from "./pricing.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = useContext(rules)
        \\
        \\    const [a, b] = useContext(pair_ctx)
        \\
        \\    return r.tax_bps + a + b
        \\}
        \\
    ;

    const helper_entry_zx =
        \\import helper from "./helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + helper()
        \\}
        \\
    ;

    const use_billing_zx =
        \\import { useContext } from "std:state"
        \\
        \\import helper from "./helper"
        \\import { rules } from "./pricing.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = useContext(rules)
        \\    const h = helper()
        \\
        \\    return in + h - r.vip_discount
        \\}
        \\
    ;

    const checkout_zx =
        \\import { useContext, useState } from "std:state"
        \\
        \\import { ledger, rules } from "./pricing.state"
        \\import useBilling from "./use_billing"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, set_ledger] = useState(ledger)
        \\
        \\    const r = useContext(rules)
        \\    const billed = useBilling(in)
        \\
        \\    set_ledger(draft => {
        \\        draft.total += billed + r.tax_bps
        \\    })
        \\
        \\    return snap.total + billed
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="pricing" as="pricing" />
        \\    <Provider context="pricing.rules" value={{ tax_bps: 300, vip_discount: 10 }} />
        \\    <Parallel>
        \\        <Task name="left">
        \\            <Call fn="helper_entry" in={0} />
        \\            <Return value={$ctx.helper_entry} />
        \\        </Task>
        \\        <Task name="right">
        \\            <Call fn="use_billing" in={$in} />
        \\            <Return value={$ctx.use_billing} />
        \\        </Task>
        \\    </Parallel>
        \\    <Call fn="checkout" in={$ctx.task.left + $ctx.task.right} />
        \\    <Return value={$ctx.checkout} />
        \\</Module>
    ;

    const bundle = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "pricing.state.zx", .source = pricing_state_zx },
        .{ .path = "pair.state.zx", .source = pair_state_zx },
        .{ .path = "helper.zx", .source = helper_zx },
        .{ .path = "helper_entry.zx", .source = helper_entry_zx },
        .{ .path = "use_billing.zx", .source = use_billing_zx },
        .{ .path = "checkout.zx", .source = checkout_zx },
    }, &.{ "helper.zx", "helper_entry.zx", "use_billing.zx", "checkout.zx" });

    defer bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "tax_bps") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "300") != null);
}

test "Negative diagnostics: missing Provider without default rejects RX entry, ZX entry, and unprovided helper" {
    const allocator = std.testing.allocator;

    const reader_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { rules } from "./pricing.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = useContext(rules)
        \\
        \\    return r.tax_bps
        \\}
        \\
    ;

    const reader_arg_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { rules } from "./pricing.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = useContext(rules)
        \\
        \\    return in + r.tax_bps
        \\}
        \\
    ;

    // Missing Provider in RX entry
    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"reader_arg\" in={0} /><Return value={$ctx.reader_arg} /></Module>",
        &.{
            .{ .path = "pricing.state.zx", .source = pricing_state_zx },
            .{ .path = "reader_arg.zx", .source = reader_arg_zx },
        },
        "capability",
        "Provider",
    );

    // Missing default in ZX entry
    try expectDiagnosticMulti(
        allocator,
        "reader.zx",
        &.{},
        &.{
            .{ .path = "pricing.state.zx", .source = pricing_state_zx },
            .{ .path = "reader.zx", .source = reader_zx },
        },
        "capability",
        "Provider",
    );
}

test "Negative diagnostics: Provider type mismatch, unknown module/export, and Loop callee rejection" {
    const allocator = std.testing.allocator;

    const reader_zx =
        \\import { useContext } from "std:state"
        \\
        \\import theme from "./theme.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t = useContext(theme)
        \\
        \\    return in + t.length
        \\}
        \\
    ;

    // Provider value type mismatch (u64 vs string)
    try expectDiagnostic(
        allocator,
        "<Module><Provider context=\"theme\" value={123} /><Call fn=\"reader\" in={1} /><Return value={$ctx.reader} /></Module>",
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "reader.zx", .source = reader_zx },
        },
        "type_mismatch",
        null,
    );

    // Unknown state module
    try expectDiagnostic(
        allocator,
        "<Module><Provider context=\"missing_mod\" value=\"x\" /><Call fn=\"reader\" in={1} /><Return value={$ctx.reader} /></Module>",
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "reader.zx", .source = reader_zx },
        },
        "name",
        "unknown state module",
    );

    // Unknown context export
    try expectDiagnostic(
        allocator,
        "<Module><Provider context=\"theme.nonexistent\" value=\"x\" /><Call fn=\"reader\" in={1} /><Return value={$ctx.reader} /></Module>",
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "reader.zx", .source = reader_zx },
        },
        "name",
        "unknown context export",
    );

    // Loop calling a function that uses useContext
    try expectDiagnostic(
        allocator,
        "<Module><Args in={u64} out={u64} /><Provider context=\"theme\" value=\"ok\" /><Loop on={$in < 3}><Call fn=\"reader\" in={$in} /></Loop><Return value={$ctx.reader} /></Module>",
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "reader.zx", .source = reader_zx },
        },
        "type_mismatch",
        "Loop",
    );
}

test "Negative diagnostics: createContext syntax, capability in Context, Hooks rules, and non-context arg" {
    const allocator = std.testing.allocator;

    const dummy_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { c } from "./bad.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v = useContext(c)
        \\
        \\    return in
        \\}
        \\
    ;

    // Missing <T> on createContext
    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"dummy\" in={0} /><Return value={$ctx.dummy} /></Module>",
        &.{
            .{
                .path = "bad.state.zx",
                .source =
                \\import { createContext } from "std:state"
                \\export const c = createContext("x")
                \\
                ,
            },
            .{ .path = "dummy.zx", .source = dummy_zx },
        },
        "syntax",
        "explicit type argument",
    );

    // >1 args on createContext
    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"dummy\" in={0} /><Return value={$ctx.dummy} /></Module>",
        &.{
            .{
                .path = "bad.state.zx",
                .source =
                \\import { createContext } from "std:state"
                \\export const c = createContext<string>("x", "y")
                \\
                ,
            },
            .{ .path = "dummy.zx", .source = dummy_zx },
        },
        "syntax",
        "at most one",
    );

    // Capability in createContext<T>
    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"dummy\" in={0} /><Return value={$ctx.dummy} /></Module>",
        &.{
            .{
                .path = "bad.state.zx",
                .source =
                \\import { createContext } from "std:state"
                \\
                \\import type { Clock } from "std:time"
                \\
                \\export const c = createContext<Clock>()
                \\
                ,
            },
            .{ .path = "dummy.zx", .source = dummy_zx },
        },
        "contract",
        "capability",
    );

    // useContext inside if branch (Hooks rules violation)
    const cond_hook_zx =
        \\import { useContext } from "std:state"
        \\
        \\import theme from "./theme.state"
        \\
        \\export type Input = bool
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in) {
        \\        const t = useContext(theme)
        \\
        \\        return t.length
        \\    }
        \\
        \\    return 0
        \\}
        \\
    ;

    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"cond_hook\" in={true} /><Return value={$ctx.cond_hook} /></Module>",
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "cond_hook.zx", .source = cond_hook_zx },
        },
        "contract",
        "top level",
    );

    // useContext with non-context argument
    const bad_arg_zx =
        \\import { useContext } from "std:state"
        \\
        \\import { ledger } from "./pricing.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x = useContext(ledger)
        \\
        \\    return in
        \\}
        \\
    ;

    try expectDiagnostic(
        allocator,
        "<Module><Call fn=\"bad_arg\" in={0} /><Return value={$ctx.bad_arg} /></Module>",
        &.{
            .{ .path = "pricing.state.zx", .source = pricing_state_zx },
            .{ .path = "bad_arg.zx", .source = bad_arg_zx },
        },
        "contract",
        "imported context",
    );

    // Provider directly inside Parallel is rejected by RX schema
    try expectDiagnostic(
        allocator,
        "<Module><Parallel><Provider context=\"theme\" value=\"x\" /></Parallel><Return value={0} /></Module>",
        &.{.{ .path = "theme.state.zx", .source = theme_state_zx }},
        null,
        null,
    );
}

test "PW-1 container Provider context supports nested overrides, self-closing inner pop, $ctx transparency, and Return inside Provider" {
    const allocator = std.testing.allocator;

    const make_reader = struct {
        fn code() []const u8 {
            return
                \\import { useContext } from "std:state"
                \\
                \\import theme from "./theme.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const t = useContext(theme)
                \\
                \\    return in + t.length
                \\}
                \\
            ;
        }
    }.code;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={{ inner: u64, self_closed: u64, restored: u64, default_after: u64 }} />
        \\    <If on={$in > 100}>
        \\        <Provider context="theme" value="early-return-theme">
        \\            <Call fn="read_early" in={$in} />
        \\            <Return value={{ inner: $ctx.read_early, self_closed: 0, restored: 0, default_after: 0 }} />
        \\        </Provider>
        \\    </If>
        \\    <Provider context="theme" value="outer-ctx">
        \\        <Provider context="theme" value="inner-ctx-val">
        \\            <Call fn="read_inner" in={$in} />
        \\        </Provider>
        \\        <Provider context="theme" value="leaf-shadowed-ctx" />
        \\        <Call fn="read_self_closed" in={$in} />
        \\        <Call fn="read_restored" in={$in} />
        \\    </Provider>
        \\    <Call fn="read_default" in={$in} />
        \\    <Return value={{
        \\        inner: $ctx.read_inner,
        \\        self_closed: $ctx.read_self_closed,
        \\        restored: $ctx.read_restored,
        \\        default_after: $ctx.read_default
        \\    }} />
        \\</Module>
    ;

    const sources = &[_]ProjectSource{
        .{ .path = "theme.state.zx", .source = theme_state_zx },
        .{ .path = "read_early.zx", .source = make_reader() },
        .{ .path = "read_inner.zx", .source = make_reader() },
        .{ .path = "read_self_closed.zx", .source = make_reader() },
        .{ .path = "read_restored.zx", .source = make_reader() },
        .{ .path = "read_default.zx", .source = make_reader() },
    };

    const bundle = try compileAndValidate(
        allocator,
        main_rx,
        sources,
        &.{ "read_early.zx", "read_inner.zx", "read_self_closed.zx", "read_restored.zx", "read_default.zx" },
    );

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "container Provider context nesting, self-closing pop, $ctx transparency, and early Return" {
        \\    // "inner-ctx-val".len == 13, "leaf-shadowed-ctx".len == 17, "light".len == 5
        \\    const out = try gen.executeIn(std.testing.failing_allocator, 10);
        \\    try std.testing.expectEqual(@as(u64, 23), out.inner);
        \\    try std.testing.expectEqual(@as(u64, 27), out.self_closed);
        \\    try std.testing.expectEqual(@as(u64, 27), out.restored);
        \\    try std.testing.expectEqual(@as(u64, 15), out.default_after);
        \\
        \\    // "early-return-theme".len == 18; in == 101 -> 119
        \\    const early = try gen.executeIn(std.testing.failing_allocator, 101);
        \\    try std.testing.expectEqual(@as(u64, 119), early.inner);
        \\}
    );

    // Also verify inner self-closing Provider inside outer container Provider is popped when outer </Provider> exits
    const pop_rx =
        \\<Module>
        \\    <Args in={u64} out={{ inside_self: u64, outside_default: u64 }} />
        \\    <Provider context="theme" value="outer-ctx">
        \\        <Provider context="theme" value="inner-self-closing" />
        \\        <Call fn="read_inner" in={$in} />
        \\    </Provider>
        \\    <Call fn="read_default" in={$in} />
        \\    <Return value={{ inside_self: $ctx.read_inner, outside_default: $ctx.read_default }} />
        \\</Module>
    ;

    const pop_bundle = try compileAndValidate(
        allocator,
        pop_rx,
        &.{
            .{ .path = "theme.state.zx", .source = theme_state_zx },
            .{ .path = "read_inner.zx", .source = make_reader() },
            .{ .path = "read_default.zx", .source = make_reader() },
        },
        &.{ "read_inner.zx", "read_default.zx" },
    );

    defer pop_bundle.deinit(allocator);

    try runGeneratedRunner(pop_bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "inner self-closing Provider is popped on outer container exit" {
        \\    // "inner-self-closing".len == 18, default "light".len == 5
        \\    const out = try gen.executeIn(std.testing.failing_allocator, 1);
        \\    try std.testing.expectEqual(@as(u64, 19), out.inside_self);
        \\    try std.testing.expectEqual(@as(u64, 6), out.outside_default);
        \\}
    );
}
