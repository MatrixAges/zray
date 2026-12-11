const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ParsedXml = @typeInfo(@typeInfo(@TypeOf(rx.parseXml)).@"fn".return_type.?).error_union.payload;
const ModuleDef = struct { path: []const u8, source: []const u8 };

fn parseModules(
    allocator: std.mem.Allocator,
    defs: []const ModuleDef,
    parsed_list: []ParsedXml,
) ![]rx.ModuleSource {
    const out = try allocator.alloc(rx.ModuleSource, defs.len);

    for (defs, parsed_list, out) |def, *parsed, *slot| {
        parsed.* = try rx.parseXml(allocator, def.source);

        try std.testing.expect(parsed.value == .node);

        slot.* = .{ .path = def.path, .node = parsed.value.node };
    }

    return out;
}

fn deinitParsed(parsed_list: []ParsedXml) void {
    for (parsed_list) |*parsed| parsed.deinit();
}

test "single-package RX resolves @/ module, function, member, type, and store references" {
    const alloc = std.testing.allocator;

    const mod_defs = [_]ModuleDef{
        .{
            .path = "sub/main.rx",
            .source =
            \\<Module>
            \\    <Type from="@/shared/types" as="Types" />
            \\    <Args in={Types.Pair} out={u64} />
            \\    <Store from="@/shared/state" as="st" />
            \\    <Call fn="@/shared/math.add" in={$in} />
            \\    <Call module="@/shared/sub" in={$ctx.add + $store.st.counter.value} />
            \\    <Return value={$ctx.sub} />
            \\</Module>
            ,
        },
        .{
            .path = "shared/sub.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="@/shared/math.bump" in={$in} />
            \\    <Return value={$ctx.bump} />
            \\</Module>
            ,
        },
    };

    const store_defs = [_]ModuleDef{
        .{
            .path = "shared/state.store.rx",
            .source =
            \\<Store name="state" version={1}>
            \\    <Object name="counter">
            \\        <Field name="value" type={u64} value={1} />
            \\    </Object>
            \\</Store>
            ,
        },
    };

    const sources = [_]compiler.project.Source{
        .{
            .path = "/project/shared/types.zx",
            .source = "export type Pair = {\n    a: u64,\n    b: u64\n}\n",
        },
        .{
            .path = "/project/shared/add.zx",
            .source =
            \\import type { Pair } from "./types"
            \\
            \\export type Input = Pair
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.a + in.b
            \\}
            \\
            ,
        },
        .{
            .path = "/project/shared/bump.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 2
            \\}
            \\
            ,
        },
        .{
            .path = "/project/shared/math.zx",
            .source =
            \\export { default as add } from "./add"
            \\export { default as bump } from "./bump"
            \\
            ,
        },
    };

    var mod_parsed: [mod_defs.len]ParsedXml = undefined;
    const mods = try parseModules(alloc, &mod_defs, &mod_parsed);

    defer {
        deinitParsed(&mod_parsed);
        alloc.free(mods);
    }

    var store_parsed: [store_defs.len]ParsedXml = undefined;
    const stores = try parseModules(alloc, &store_defs, &store_parsed);

    defer {
        deinitParsed(&store_parsed);
        alloc.free(stores);
    }

    var inferred = try rx_analysis.project.infer(alloc, .{
        .entry = "sub/main.rx",
        .modules = mods,
        .stores = stores,
        .sources = &sources,
        .project = .{ .entry = "sub/main.rx", .root_dir = "/project" },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("rx @/ error: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    const contract = inferred.value.contract;

    try std.testing.expect(try compiler.validateIr(alloc, contract.program) == null);
}

test "multi-package package_scopes and alias_roots scope RX @/ and reject escapes" {
    const alloc = std.testing.allocator;

    const sources = [_]compiler.project.Source{
        .{
            .path = "/ws/a/helper.zx",
            .source = "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in + 1\n}\n",
        },
        .{
            .path = "/ws/b/helper.zx",
            .source = "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in + 10\n}\n",
        },
    };

    const scopes = [_]compiler.project.PackageScope{
        .{ .root = "/ws/a", .packages = &.{} },
        .{ .root = "/ws/b", .packages = &.{} },
    };

    for ([_][]const u8{ "a/sub/entry.rx", "b/sub/entry.rx" }) |entry| {
        const pkg = entry[0..1];
        const call_sub = try std.fmt.allocPrint(alloc, "<Module><Args in={{u64}} out={{u64}}/><Call module=\"@/shared/step\" in={{$in}}/><Return value={{$ctx.step}}/></Module>", .{});

        defer alloc.free(call_sub);

        const step_src = "<Module><Args in={u64} out={u64}/><Call fn=\"@/helper\" in={$in}/><Return value={$ctx.helper}/></Module>";
        const step_path = try std.fmt.allocPrint(alloc, "{s}/shared/step.rx", .{pkg});

        defer alloc.free(step_path);

        const defs = [_]ModuleDef{
            .{ .path = entry, .source = call_sub },
            .{ .path = step_path, .source = step_src },
        };

        var parsed: [2]ParsedXml = undefined;
        const mods = try parseModules(alloc, &defs, &parsed);

        defer {
            deinitParsed(&parsed);
            alloc.free(mods);
        }

        var inferred = try rx_analysis.project.infer(alloc, .{
            .entry = entry,
            .modules = mods,
            .sources = &sources,
            .project = .{ .entry = entry, .root_dir = "/ws", .package_scopes = &scopes },
        });

        defer inferred.deinit();

        if (inferred.value == .diagnostic) {
            std.debug.print("pkg rx @/ error ({s}): {s}: {s}\n", .{ entry, inferred.value.diagnostic.path, inferred.value.diagnostic.message });

            return error.TestUnexpectedDiagnostic;
        }
    }

    for ([_][]const u8{ "@/../b/helper", "@/", "@//ws/b/helper" }) |bad_ref| {
        const bad_src = try std.fmt.allocPrint(alloc, "<Module><Args in={{u64}} out={{u64}}/><Call fn=\"{s}\" in={{$in}}/><Return value={{$ctx.helper}}/></Module>", .{bad_ref});

        defer alloc.free(bad_src);

        var parsed = try rx.parseXml(alloc, bad_src);

        defer parsed.deinit();

        var inferred = try rx_analysis.project.infer(alloc, .{
            .entry = "a/entry.rx",
            .modules = &.{.{ .path = "a/entry.rx", .node = parsed.value.node }},
            .sources = &sources,
            .project = .{ .entry = "a/entry.rx", .root_dir = "/ws", .package_scopes = &scopes },
        });

        defer inferred.deinit();

        try std.testing.expect(inferred.value == .diagnostic);
    }

    const roots = [_][]const u8{ "core", "genz" };

    const alias_sources = [_]compiler.project.Source{
        .{ .path = "core/shared/fn.zx", .source = sources[0].source },
        .{ .path = "genz/shared/fn.zx", .source = sources[1].source },
    };

    const alias_mods = [_]ModuleDef{
        .{ .path = "core/sub/main.rx", .source = "<Module><Args in={u64} out={u64}/><Call module=\"@/shared/sub\" in={$in}/><Return value={$ctx.sub}/></Module>" },
        .{ .path = "core/shared/sub.rx", .source = "<Module><Args in={u64} out={u64}/><Call fn=\"@/shared/fn\" in={$in}/><Return value={$ctx.fn}/></Module>" },
        .{ .path = "genz/sub/main.rx", .source = "<Module><Args in={u64} out={u64}/><Call fn=\"@/shared/fn\" in={$in}/><Return value={$ctx.fn}/></Module>" },
    };

    var alias_parsed: [3]ParsedXml = undefined;
    const alias_items = try parseModules(alloc, &alias_mods, &alias_parsed);

    defer {
        deinitParsed(&alias_parsed);
        alloc.free(alias_items);
    }

    var alias_inferred = try rx_analysis.project.infer(alloc, .{
        .entry = "core/sub/main.rx",
        .modules = alias_items,
        .sources = &alias_sources,
        .project = .{ .entry = "core/sub/main.rx", .root_dir = ".", .alias_roots = &roots },
    });

    defer alias_inferred.deinit();

    if (alias_inferred.value == .diagnostic) {
        std.debug.print("alias rx @/ error: {s}: {s}\n", .{ alias_inferred.value.diagnostic.path, alias_inferred.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }
}

test "prefix-convention resolves RX module, function-package fallback, barrel, type, and explicit override" {
    const alloc = std.testing.allocator;
    const roots = [_][]const u8{ "core/", "genz" };

    const conv_sources = [_]compiler.project.Source{
        .{
            .path = "core/shared/types.zx",
            .source = "export type Pair = {\n    value: u64\n}\n",
        },
        .{
            .path = "core/only_zx.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 3
            \\}
            \\
            ,
        },
        .{
            .path = "core/shared/dual.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 2
            \\}
            \\
            ,
        },
        .{
            .path = "genz/barrel/index.zx",
            .source = "export { default } from \"./impl\"\n",
        },
        .{
            .path = "genz/barrel/impl.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 1
            \\}
            \\
            ,
        },
        .{
            .path = "core/custom/override.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 10
            \\}
            \\
            ,
        },
        .{
            .path = "core/override_target.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = string
            \\
            \\export default function (in: Input): Output {
            \\    return "shadowed"
            \\}
            \\
            ,
        },
    };

    const conv_mods = [_]ModuleDef{
        .{
            .path = "genz/main.rx",
            .source =
            \\<Module>
            \\    <Type from="core/shared/types" as="Types" />
            \\    <Args in={Types.Pair} out={u64} />
            \\    <Call module="core/only_zx" in={$in.value} />
            \\    <Call module="genz/barrel" in={$ctx.only_zx} />
            \\    <Call module="core/shared/dual" in={$ctx.barrel} />
            \\    <Call module="core/override_target" in={$ctx.dual} />
            \\    <Return value={$ctx.override_target} />
            \\</Module>
            ,
        },
        .{
            .path = "core/shared/dual.rx",
            .source = "<Module><Args in={u64} out={u64}/><Call fn=\"./dual\" in={$in}/><Return value={$ctx.dual}/></Module>",
        },
    };

    var conv_parsed: [2]ParsedXml = undefined;
    const conv_items = try parseModules(alloc, &conv_mods, &conv_parsed);

    defer {
        deinitParsed(&conv_parsed);
        alloc.free(conv_items);
    }

    const override_pkgs = [_]compiler.project.Package{
        .{ .specifier = "core/override_target", .entry = "core/custom/override.zx" },
    };

    var inferred = try rx_analysis.project.infer(alloc, .{
        .entry = "genz/main.rx",
        .modules = conv_items,
        .sources = &conv_sources,
        .project = .{ .entry = "genz/main.rx", .root_dir = ".", .alias_roots = &roots, .packages = &override_pkgs },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("prefix rx error: {s}:{d}:{d}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.location.line, inferred.value.diagnostic.location.column, inferred.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    const pure_roots_mods = [_]ModuleDef{
        .{
            .path = "genz/pure.rx",
            .source =
            \\<Module>
            \\    <Type from="core/shared/types" as="Types" />
            \\    <Args in={Types.Pair} out={u64} />
            \\    <Call module="core/only_zx" in={$in.value} />
            \\    <Call module="genz/barrel" in={$ctx.only_zx} />
            \\    <Call module="core/shared/dual" in={$ctx.barrel} />
            \\    <Return value={$ctx.dual} />
            \\</Module>
            ,
        },
        .{
            .path = "core/shared/dual.rx",
            .source = "<Module><Args in={u64} out={u64}/><Call fn=\"./dual\" in={$in}/><Return value={$ctx.dual}/></Module>",
        },
    };

    var pure_parsed: [2]ParsedXml = undefined;
    const pure_items = try parseModules(alloc, &pure_roots_mods, &pure_parsed);

    defer {
        deinitParsed(&pure_parsed);
        alloc.free(pure_items);
    }

    var pure_inferred = try rx_analysis.project.infer(alloc, .{
        .entry = "genz/pure.rx",
        .modules = pure_items,
        .sources = &conv_sources,
        .project = .{ .entry = "genz/pure.rx", .root_dir = ".", .alias_roots = &roots },
    });

    defer pure_inferred.deinit();

    if (pure_inferred.value == .diagnostic) {
        std.debug.print("pure prefix rx error: {s}: {s}\n", .{ pure_inferred.value.diagnostic.path, pure_inferred.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }
}

test "unreferenced sink captures reachable RX/ZX graph and skips used RX type and named ZX imports" {
    const alloc = std.testing.allocator;

    const sources = [_]compiler.project.Source{
        .{
            .path = "types.zx",
            .source = "export type Used = { v: u64 }\n\nexport type Unused = { v: u64 }\n",
        },
        .{
            .path = "worker.zx",
            .source =
            \\export const dead_helper: u64 = 1
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 1
            \\}
            \\
            ,
        },
        .{
            .path = "orphan.zx",
            .source = "export const unreachable_const: u64 = 2\n",
        },
    };

    const mods = [_]ModuleDef{
        .{
            .path = "entry.rx",
            .source =
            \\<Module>
            \\    <Type from="types" as="T" />
            \\    <Args in={T.Used} out={u64} />
            \\    <Call fn="worker" in={$in.v} />
            \\    <Return value={$ctx.worker} />
            \\</Module>
            ,
        },
        .{
            .path = "orphan.rx",
            .source = "<Module><Args in={u64} out={u64}/><Return value={$in}/></Module>",
        },
    };

    var parsed: [2]ParsedXml = undefined;
    const items = try parseModules(alloc, &mods, &parsed);

    defer {
        deinitParsed(&parsed);
        alloc.free(items);
    }

    var collector = compiler.unreferenced.Collector.init(alloc);

    defer collector.deinit();

    var inferred = try rx_analysis.project.infer(alloc, .{
        .entry = "entry.rx",
        .modules = items,
        .sources = &sources,
        .project = .{ .entry = "entry.rx", .root_dir = "." },
        .select_reachable_rx = true,
        .unreferenced_sink = &collector,
    });

    defer inferred.deinit();

    try std.testing.expect(inferred.value == .contract);

    var report = try collector.buildReport(alloc, &.{});

    defer report.deinit();

    try std.testing.expectEqual(@as(usize, 4), report.findings.len);
    try std.testing.expectEqualStrings("orphan.rx", report.findings[0].path);
    try std.testing.expectEqualStrings("orphan.zx", report.findings[1].path);
    try std.testing.expectEqualStrings("types.zx", report.findings[2].path);
    try std.testing.expectEqualStrings("Unused", report.findings[2].name);
    try std.testing.expectEqualStrings("worker.zx", report.findings[3].path);
    try std.testing.expectEqualStrings("dead_helper", report.findings[3].name);
}
