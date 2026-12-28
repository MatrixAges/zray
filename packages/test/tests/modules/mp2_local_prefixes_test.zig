const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const testing = std.testing;
const ParsedXml = @typeInfo(@typeInfo(@TypeOf(rx.parseXml)).@"fn".return_type.?).error_union.payload;
const ModuleDef = struct { path: []const u8, source: []const u8 };

const helper_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in + 1
    \\}
    \\
;

const types_zx =
    \\export type Pair = {
    \\    a: u64,
    \\    b: u64
    \\}
    \\
;

const pair_helper_zx =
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
;

const ops_zx =
    \\export { default as normalize } from "./normalize"
    \\
;

const normalize_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in + 10
    \\}
    \\
;

fn parseModules(allocator: std.mem.Allocator, defs: []const ModuleDef, parsed_list: []ParsedXml) ![]rx.ModuleSource {
    const out = try allocator.alloc(rx.ModuleSource, defs.len);

    for (defs, parsed_list, out) |def, *parsed, *slot| {
        parsed.* = try rx.parseXml(allocator, def.source);

        try testing.expect(parsed.value == .node);

        slot.* = .{ .path = def.path, .node = parsed.value.node };
    }

    return out;
}

fn deinitParsed(parsed_list: []ParsedXml) void {
    for (parsed_list) |*parsed| parsed.deinit();
}

fn expectAnalyzeOk(sources: []const compiler.project.Source, options: compiler.project.Options) !compiler.AnalysisResult {
    var result = try compiler.project.analyze(testing.allocator, sources, options);

    errdefer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected analyze diagnostic ({s}): {s}\n", .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    try testing.expect(try compiler.validateIr(testing.allocator, result.value.ir) == null);

    return result;
}

fn expectCompileVerifiedOk(sources: []const compiler.project.Source, options: compiler.project.Options) !void {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    const compiled = try compiler.compileProjectVerified(testing.allocator, .{
        .io = testing.io,
        .sources = sources,
        .project = options,
        .writer = &sink.writer,
        .type_output = &type_sink.writer,
    });

    defer compiled.deinit(testing.allocator);

    if (compiled == .diagnostic) {
        std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(compiled.diagnostic.code), compiled.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    const zcode = try testing.allocator.dupeSentinel(u8, compiled.source, 0);

    defer testing.allocator.free(zcode);

    var ast = try std.zig.Ast.parse(testing.allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(testing.allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }
}

fn expectAnalyzeFailure(sources: []const compiler.project.Source, options: compiler.project.Options, needle1: []const u8, needle2: []const u8) !void {
    var result = try compiler.project.analyze(testing.allocator, sources, options);

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic containing '{s}', but analysis succeeded\n", .{needle1});

        return error.TestExpectedDiagnostic;
    }

    const issue = result.value.diagnostic;
    const valid_code = issue.code == .module or issue.code == .syntax;

    if (!valid_code or
        issue.message.len == 0 or
        (needle1.len != 0 and std.mem.indexOf(u8, issue.message, needle1) == null) or
        (needle2.len != 0 and std.mem.indexOf(u8, issue.message, needle2) == null))
    {
        std.debug.print("unexpected diagnostic ({s}): {s} (expected '{s}' and '{s}')\n", .{ @tagName(issue.code), issue.message, needle1, needle2 });

        return error.TestUnexpectedDiagnostic;
    }
}

fn expectRxInferOk(entry: []const u8, mod_defs: []const ModuleDef, sources: []const compiler.project.Source, options: compiler.project.Options) !void {
    const parsed_list = try testing.allocator.alloc(ParsedXml, mod_defs.len);

    defer testing.allocator.free(parsed_list);

    const mods = try parseModules(testing.allocator, mod_defs, parsed_list);

    defer {
        deinitParsed(parsed_list);
        testing.allocator.free(mods);
    }

    var inferred = try rx_analysis.project.infer(testing.allocator, .{
        .entry = entry,
        .modules = mods,
        .sources = sources,
        .project = options,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic ({s}): {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    try testing.expect(try compiler.validateIr(testing.allocator, inferred.value.contract.program) == null);
}

fn expectRxInferFailure(entry: []const u8, mod_defs: []const ModuleDef, sources: []const compiler.project.Source, options: compiler.project.Options, needle1: []const u8, needle2: []const u8) !void {
    const parsed_list = try testing.allocator.alloc(ParsedXml, mod_defs.len);

    defer testing.allocator.free(parsed_list);

    const mods = try parseModules(testing.allocator, mod_defs, parsed_list);

    defer {
        deinitParsed(parsed_list);
        testing.allocator.free(mods);
    }

    var inferred = try rx_analysis.project.infer(testing.allocator, .{
        .entry = entry,
        .modules = mods,
        .sources = sources,
        .project = options,
    });

    defer inferred.deinit();

    if (inferred.value != .diagnostic) {
        std.debug.print("expected rx diagnostic containing '{s}', but inference succeeded\n", .{needle1});

        return error.TestExpectedDiagnostic;
    }

    const msg = inferred.value.diagnostic.message;

    if (msg.len == 0 or
        (needle1.len != 0 and std.mem.indexOf(u8, msg, needle1) == null) or
        (needle2.len != 0 and std.mem.indexOf(u8, msg, needle2) == null))
    {
        std.debug.print("unexpected rx diagnostic ({s}): {s} (expected '{s}' and '{s}')\n", .{ inferred.value.diagnostic.path, msg, needle1, needle2 });

        return error.TestUnexpectedDiagnostic;
    }
}

test "MP-2a ZX import prefix resolves file and package base targets with import, import type, export, and wildcard export" {
    const main_zx =
        \\import prefix p_root from "@/root_area/sub"
        \\import prefix p_pkg from "@pkg/sub"
        \\import prefix p_anc from "^dir/sub"
        \\import prefix p_up2 from "..2/sub"
        \\import prefix p_parent from "../sub"
        \\import prefix p_rel from "./sub"
        \\import prefix p_unscoped from "helperpkg/sub"
        \\import prefix p_scoped from "~scope/pkg/sub"
        \\
        \\import fnAnc from "@p_anc/fn"
        \\import fnParent from "@p_parent/parent_fn"
        \\import fnPkg from "@p_pkg/fn"
        \\import fnRel from "@p_rel/pair_fn"
        \\import fnRoot from "@p_root/fn"
        \\import fnScoped from "@p_scoped/fn"
        \\import fnUnscoped from "@p_unscoped/fn"
        \\import fnUp2 from "@p_up2/fn"
        \\
        \\import { extra, reexportedFn } from "./reexport"
        \\
        \\import type { Pair } from "@p_rel/types"
        \\import type { Extra } from "./reexport"
        \\
        \\export type Input = { pair: Pair, extra_val: Extra }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base = fnRel(in.pair) + in.extra_val
        \\    const step = fnUnscoped(fnScoped(fnParent(fnUp2(fnAnc(fnPkg(fnRoot(base)))))))
        \\
        \\    return extra(reexportedFn(step))
        \\}
        \\
    ;

    const reexport_zx =
        \\import prefix p from "./sub"
        \\
        \\export * from "@p/all"
        \\export { reexportedFn } from "@p/ops"
        \\
    ;

    const reexport_ops_zx =
        \\export { default as reexportedFn } from "./fn"
        \\
    ;

    const reexport_all_zx =
        \\export { default as extra } from "./extra_impl"
        \\
        \\export type Extra = u64
        \\
    ;

    const prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@pkg", .target = "pkg_area" },
    };

    const packages = [_]compiler.project.Package{
        .{ .specifier = "helperpkg/sub/fn", .entry = "deps/helperpkg/sub/fn.zx" },
        .{ .specifier = "~scope/pkg/sub/fn", .entry = "deps/scope_pkg/sub/fn.zx" },
    };

    const sources = [_]compiler.project.Source{
        .{ .path = "a/dir/deep/main.zx", .source = main_zx },
        .{ .path = "a/dir/deep/reexport.zx", .source = reexport_zx },
        .{ .path = "root_area/sub/fn.zx", .source = helper_zx },
        .{ .path = "pkg_area/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/sub/parent_fn.zx", .source = helper_zx },
        .{ .path = "a/dir/deep/sub/types.zx", .source = types_zx },
        .{ .path = "a/dir/deep/sub/pair_fn.zx", .source = pair_helper_zx },
        .{ .path = "a/dir/deep/sub/ops.zx", .source = reexport_ops_zx },
        .{ .path = "a/dir/deep/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/deep/sub/all.zx", .source = reexport_all_zx },
        .{ .path = "a/dir/deep/sub/extra_impl.zx", .source = helper_zx },
        .{ .path = "deps/helperpkg/sub/fn.zx", .source = helper_zx },
        .{ .path = "deps/scope_pkg/sub/fn.zx", .source = helper_zx },
    };

    const opts: compiler.project.Options = .{
        .entry = "a/dir/deep/main.zx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
        .packages = &packages,
    };

    var analyzed = try expectAnalyzeOk(&sources, opts);

    analyzed.deinit();

    const verified_main_zx =
        \\import prefix p_anc from "^dir/sub"
        \\import prefix p_parent from "../sub"
        \\import prefix p_pkg from "@pkg/sub"
        \\import prefix p_rel from "./sub"
        \\import prefix p_root from "@/root_area/sub"
        \\import prefix p_scoped from "~scope/pkg/sub"
        \\import prefix p_unscoped from "helperpkg/sub"
        \\import prefix p_up3 from "..3/sub"
        \\
        \\import fnAnc from "@p_anc/fn"
        \\import fnParent from "@p_parent/parent_fn"
        \\import fnPkg from "@p_pkg/fn"
        \\import fnRel from "@p_rel/pair_fn"
        \\import fnRoot from "@p_root/fn"
        \\import fnScoped from "@p_scoped/fn"
        \\import fnUnscoped from "@p_unscoped/fn"
        \\import fnUp3 from "@p_up3/fn"
        \\
        \\import { extra, reexportedFn } from "./reexport"
        \\
        \\import type { Pair } from "@p_rel/types"
        \\import type { Extra } from "./reexport"
        \\
        \\export type Input = { pair: Pair, extra_val: Extra }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base = fnRel(in.pair) + in.extra_val
        \\    const step = fnUnscoped(fnScoped(fnParent(fnUp3(fnAnc(fnPkg(fnRoot(base)))))))
        \\
        \\    return extra(reexportedFn(step))
        \\}
        \\
    ;

    const verified_sources = [_]compiler.project.Source{
        .{ .path = "a/dir/deep/main.zx", .source = verified_main_zx },
        .{ .path = "a/dir/deep/reexport.zx", .source = reexport_zx },
        .{ .path = "root_area/sub/fn.zx", .source = helper_zx },
        .{ .path = "pkg_area/sub/fn.zx", .source = helper_zx },
        .{ .path = "sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/sub/parent_fn.zx", .source = helper_zx },
        .{ .path = "a/dir/deep/sub/types.zx", .source = types_zx },
        .{ .path = "a/dir/deep/sub/pair_fn.zx", .source = pair_helper_zx },
        .{ .path = "a/dir/deep/sub/ops.zx", .source = reexport_ops_zx },
        .{ .path = "a/dir/deep/sub/fn.zx", .source = helper_zx },
        .{ .path = "a/dir/deep/sub/all.zx", .source = reexport_all_zx },
        .{ .path = "a/dir/deep/sub/extra_impl.zx", .source = helper_zx },
        .{ .path = "deps/helperpkg/sub/fn.zx", .source = helper_zx },
        .{ .path = "deps/scope_pkg/sub/fn.zx", .source = helper_zx },
    };

    try expectCompileVerifiedOk(&verified_sources, opts);
}

test "MP-2a ZX import prefix preserves backwards compatibility for default import named prefix" {
    const compat_main_zx =
        \\import prefix from "./prefix"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return prefix(in)
        \\}
        \\
    ;

    const mixed_main_zx =
        \\import prefix local_p from "./sub"
        \\
        \\import helper from "@local_p/fn"
        \\
        \\import prefix from "./prefix"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(prefix(in))
        \\}
        \\
    ;

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "main.zx", .source = compat_main_zx },
            .{ .path = "prefix.zx", .source = helper_zx },
        };

        const opts: compiler.project.Options = .{ .entry = "main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();

        try expectCompileVerifiedOk(&sources, opts);
    }

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "main.zx", .source = mixed_main_zx },
            .{ .path = "prefix.zx", .source = helper_zx },
            .{ .path = "sub/fn.zx", .source = helper_zx },
        };

        const opts: compiler.project.Options = .{ .entry = "main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();

        try expectCompileVerifiedOk(&sources, opts);
    }
}

test "MP-2a ZX import prefix rejects invalid syntax, duplicates, shadow conflicts, chaining, protocol bases, and zero-import invalid prefixes" {
    const pkg_prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@frontend", .target = "zx/frontend" },
    };

    const invalid_type_prefix =
        \\import type prefix foo from "./sub"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const invalid_export_prefix =
        \\export prefix foo from "./sub"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const duplicate_prefix_with_import =
        \\import prefix p from "./sub_a"
        \\import prefix p from "./sub_b"
        \\
        \\import fn from "@p/fn"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return fn(in)
        \\}
        \\
    ;

    const shadow_conflict_with_import =
        \\import prefix frontend from "./sub"
        \\
        \\import fn from "@frontend/fn"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return fn(in)
        \\}
        \\
    ;

    const chained_prefix_with_import =
        \\import prefix a from "./sub"
        \\import prefix b from "@a/nested"
        \\
        \\import fn from "@b/fn"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return fn(in)
        \\}
        \\
    ;

    const protocol_std_zero_imports =
        \\import prefix sys from "std:fs"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const protocol_zig_zero_imports =
        \\import prefix zsys from "zig:builtin"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const shadow_conflict_zero_imports =
        \\import prefix frontend from "./sub"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const chained_prefix_zero_imports =
        \\import prefix a from "./sub"
        \\import prefix b from "@a/nested"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const duplicate_prefix_zero_imports =
        \\import prefix p from "./sub_a"
        \\import prefix p from "./sub_b"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const base_sources = [_]compiler.project.Source{
        .{ .path = "sub/fn.zx", .source = helper_zx },
        .{ .path = "sub/nested/fn.zx", .source = helper_zx },
        .{ .path = "sub_a/fn.zx", .source = helper_zx },
        .{ .path = "sub_b/fn.zx", .source = helper_zx },
        .{ .path = "zx/frontend/fn.zx", .source = helper_zx },
    };

    for ([_][]const u8{
        invalid_type_prefix,
        invalid_export_prefix,
        duplicate_prefix_with_import,
        chained_prefix_with_import,
        protocol_std_zero_imports,
        protocol_zig_zero_imports,
        chained_prefix_zero_imports,
        duplicate_prefix_zero_imports,
    }) |bad_main| {
        const sources = [_]compiler.project.Source{.{ .path = "main.zx", .source = bad_main }} ++ base_sources;

        try expectAnalyzeFailure(&sources, .{
            .entry = "main.zx",
            .root_dir = "/project",
        }, "", "");
    }

    for ([_][]const u8{ shadow_conflict_with_import, shadow_conflict_zero_imports }) |bad_main| {
        const sources = [_]compiler.project.Source{.{ .path = "main.zx", .source = bad_main }} ++ base_sources;

        try expectAnalyzeFailure(&sources, .{
            .entry = "main.zx",
            .root_dir = "/project",
            .path_prefixes = &pkg_prefixes,
        }, "", "");
    }
}

test "MP-2a RX <Prefix> resolves ^dir/, ..2/, @pkg/, ./sub, ~scope/pkg/, and <pkg>/ with Type, Call module, and dot-member Call fn" {
    const prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@pkg", .target = "pkg_area" },
    };

    const packages = [_]compiler.project.Package{
        .{ .specifier = "helperpkg/sub/unscoped_step", .entry = "deps/helperpkg/sub/unscoped_step.zx" },
        .{ .specifier = "helperpkg/sub/ops", .entry = "deps/helperpkg/sub/ops.zx" },
        .{ .specifier = "~scope/pkg/sub/scoped_step", .entry = "deps/scope_pkg/sub/scoped_step.zx" },
        .{ .specifier = "~scope/pkg/sub/ops", .entry = "deps/scope_pkg/sub/ops.zx" },
    };

    const rx_sources = [_]compiler.project.Source{
        .{ .path = "/project/a/dir/deep/sub/types.zx", .source = types_zx },
        .{ .path = "/project/a/dir/deep/sub/ops.zx", .source = ops_zx },
        .{ .path = "/project/a/dir/deep/sub/normalize.zx", .source = normalize_zx },
        .{ .path = "/project/a/dir/deep/sub/flow_step.zx", .source = helper_zx },
        .{ .path = "/project/a/dir/sub/anc_step.zx", .source = helper_zx },
        .{ .path = "/project/a/sub/up2_step.zx", .source = helper_zx },
        .{ .path = "/project/pkg_area/sub/pkg_step.zx", .source = helper_zx },
        .{ .path = "/project/deps/helperpkg/sub/unscoped_step.zx", .source = helper_zx },
        .{ .path = "/project/deps/helperpkg/sub/ops.zx", .source = ops_zx },
        .{ .path = "/project/deps/helperpkg/sub/normalize.zx", .source = normalize_zx },
        .{ .path = "/project/deps/scope_pkg/sub/scoped_step.zx", .source = helper_zx },
        .{ .path = "/project/deps/scope_pkg/sub/ops.zx", .source = ops_zx },
        .{ .path = "/project/deps/scope_pkg/sub/normalize.zx", .source = normalize_zx },
    };
    const rx_mods = [_]ModuleDef{
        .{
            .path = "a/dir/deep/main.rx",
            .source =
            \\<Module>
            \\    <Prefix as="anc" from="^dir/sub" />
            \\    <Prefix as="up2" from="..2/sub" />
            \\    <Prefix as="pkgp" from="@pkg/sub" />
            \\    <Prefix as="p" from="./sub" />
            \\    <Prefix as="sp" from="~scope/pkg/sub" />
            \\    <Prefix as="hp" from="helperpkg/sub" />
            \\
            \\    <Type from="@p/types" as="T" />
            \\
            \\    <Args in={T.Pair} out={u64} />
            \\
            \\    <Call fn="@anc/anc_step" in={$in.a} />
            \\    <Call fn="@up2/up2_step" in={$ctx.anc_step} />
            \\    <Call fn="@pkgp/pkg_step" in={$ctx.up2_step} />
            \\    <Call fn="@p/ops.normalize" in={$ctx.pkg_step} />
            \\    <Call module="@p/flow" in={$ctx.normalize + $in.b} />
            \\    <Call fn="@sp/scoped_step" in={$ctx.flow} />
            \\    <Call fn="@hp/unscoped_step" in={$ctx.scoped_step} />
            \\
            \\    <Return value={$ctx.unscoped_step} />
            \\</Module>
            ,
        },
        .{
            .path = "a/dir/deep/sub/flow.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="./flow_step" in={$in} />
            \\
            \\    <Return value={$ctx.flow_step} />
            \\</Module>
            ,
        },
    };

    try expectRxInferOk("a/dir/deep/main.rx", &rx_mods, &rx_sources, .{
        .entry = "a/dir/deep/main.rx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
        .packages = &packages,
    });

    const cross_pkg_scoped_mods = [_]ModuleDef{
        .{
            .path = "a/dir/deep/main.rx",
            .source =
            \\<Module>
            \\    <Prefix as="sp" from="~scope/pkg/sub" />
            \\
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="@sp/ops.normalize" in={$in} />
            \\
            \\    <Return value={$ctx.normalize} />
            \\</Module>
            ,
        },
    };

    try expectRxInferOk("a/dir/deep/main.rx", &cross_pkg_scoped_mods, &rx_sources, .{
        .entry = "a/dir/deep/main.rx",
        .root_dir = "/project",
        .packages = &packages,
    });

    const cross_pkg_unscoped_mods = [_]ModuleDef{
        .{
            .path = "a/dir/deep/main.rx",
            .source =
            \\<Module>
            \\    <Prefix as="hp" from="helperpkg/sub" />
            \\
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="@hp/ops.normalize" in={$in} />
            \\
            \\    <Return value={$ctx.normalize} />
            \\</Module>
            ,
        },
    };

    try expectRxInferOk("a/dir/deep/main.rx", &cross_pkg_unscoped_mods, &rx_sources, .{
        .entry = "a/dir/deep/main.rx",
        .root_dir = "/project",
        .packages = &packages,
    });
}

test "MP-2a RX <Prefix> rejects ordering violations, duplicates, shadow conflicts, chaining, and invalid attributes" {
    const pkg_prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@frontend", .target = "zx/frontend" },
    };

    const rx_sources = [_]compiler.project.Source{
        .{ .path = "/project/helper.zx", .source = helper_zx },
        .{ .path = "/project/sub/fn.zx", .source = helper_zx },
        .{ .path = "/project/sub_a/fn.zx", .source = helper_zx },
        .{ .path = "/project/sub_b/fn.zx", .source = helper_zx },
        .{ .path = "/project/sub/nested/fn.zx", .source = helper_zx },
    };
    const invalid_rx_cases = [_][]const u8{
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Prefix as="p" from="./sub" />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="./helper" in={$in} />
        \\    <Prefix as="p" from="./sub" />
        \\    <Return value={$ctx.helper} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="p" from="./sub_a" />
        \\    <Prefix as="p" from="./sub_b" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="a" from="./sub" />
        \\    <Prefix as="b" from="@a/nested" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="@bad" from="./sub" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="a/b" from="./sub" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="fs" from="std:fs" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
        \\<Module>
        \\    <Prefix as="zsys" from="zig:builtin" />
        \\    <Args in={u64} out={u64} />
        \\    <Return value={$in} />
        \\</Module>
        ,
    };

    for (invalid_rx_cases) |bad_rx| {
        const defs = [_]ModuleDef{.{ .path = "main.rx", .source = bad_rx }};

        try expectRxInferFailure("main.rx", &defs, &rx_sources, .{
            .entry = "main.rx",
            .root_dir = "/project",
        }, "", "");
    }

    const shadow_rx = [_]ModuleDef{
        .{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Prefix as="frontend" from="./sub" />
            \\    <Args in={u64} out={u64} />
            \\    <Return value={$in} />
            \\</Module>
            ,
        },
    };

    try expectRxInferFailure("main.rx", &shadow_rx, &rx_sources, .{
        .entry = "main.rx",
        .root_dir = "/project",
        .path_prefixes = &pkg_prefixes,
    }, "", "");
}

test "MP-2a local @p/, pkg.yaml @pkg/, ^dir/, ..2/, and ./ imports share unique module and nominal type identity" {
    const model_zx =
        \\export enum Kind {
        \\    Alpha,
        \\    Beta
        \\}
        \\
        \\export type Item = {
        \\    kind: Kind,
        \\    value: u64
        \\}
        \\
    ;

    const shared_helper_zx =
        \\import { Kind } from "./model"
        \\
        \\import type { Item } from "./model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        kind: in.kind == Kind.Alpha ? Kind.Beta : Kind.Alpha,
        \\        value: in.value + 1
        \\    }
        \\}
        \\
    ;

    const local_user_zx =
        \\import prefix p from "../shared"
        \\
        \\import helper from "@p/helper"
        \\
        \\import type { Item } from "@p/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const pkg_user_zx =
        \\import helper from "@pkg/helper"
        \\
        \\import type { Item } from "@pkg/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const anc_user_zx =
        \\import helper from "^dir/shared/helper"
        \\
        \\import type { Item } from "^dir/shared/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const up2_user_zx =
        \\import helper from "..2/shared/helper"
        \\
        \\import type { Item } from "..2/shared/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const rel_user_zx =
        \\import helper from "./helper"
        \\
        \\import type { Item } from "./model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const main_zx =
        \\import up2User from "./src/dir/a/b/up2_user"
        \\import ancUser from "./src/dir/deep/anc_user"
        \\import { Kind } from "./src/dir/shared/model"
        \\import relUser from "./src/dir/shared/rel_user"
        \\import localUser from "./src/dir/sub/local_user"
        \\import pkgUser from "./src/dir/sub/pkg_user"
        \\
        \\import type { Item } from "./src/dir/shared/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = relUser(up2User(ancUser(pkgUser(localUser(in)))))
        \\
        \\    return match out.kind {
        \\        Kind.Alpha => out.value + 10,
        \\        Kind.Beta => out.value + 20
        \\    }
        \\}
        \\
    ;

    const prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@pkg", .target = "src/dir/shared" },
    };

    const sources = [_]compiler.project.Source{
        .{ .path = "main.zx", .source = main_zx },
        .{ .path = "src/dir/shared/model.zx", .source = model_zx },
        .{ .path = "src/dir/shared/helper.zx", .source = shared_helper_zx },
        .{ .path = "src/dir/sub/local_user.zx", .source = local_user_zx },
        .{ .path = "src/dir/sub/pkg_user.zx", .source = pkg_user_zx },
        .{ .path = "src/dir/deep/anc_user.zx", .source = anc_user_zx },
        .{ .path = "src/dir/a/b/up2_user.zx", .source = up2_user_zx },
        .{ .path = "src/dir/shared/rel_user.zx", .source = rel_user_zx },
    };

    const opts: compiler.project.Options = .{
        .entry = "main.zx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
    };

    var analyzed = try expectAnalyzeOk(&sources, opts);

    defer analyzed.deinit();

    try testing.expectEqual(@as(usize, 8), analyzed.modules.len);
    try testing.expectEqual(@as(usize, 6), analyzed.value.ir.functions.count());

    var model_mod_count: usize = 0;
    var helper_mod_count: usize = 0;

    for (analyzed.modules) |mod| {
        if (std.mem.eql(u8, mod.path, "/project/src/dir/shared/model.zx")) model_mod_count += 1;
        if (std.mem.eql(u8, mod.path, "/project/src/dir/shared/helper.zx")) helper_mod_count += 1;

        if (std.mem.endsWith(u8, mod.path, "_user.zx")) {
            try testing.expectEqual(@as(usize, 2), mod.imports.len);
            try testing.expectEqualStrings("/project/src/dir/shared/helper.zx", mod.imports[0].target.path);
            try testing.expectEqualStrings("/project/src/dir/shared/model.zx", mod.imports[1].target.path);
        }
    }

    try testing.expectEqual(@as(usize, 1), model_mod_count);
    try testing.expectEqual(@as(usize, 1), helper_mod_count);

    var enum_count: usize = 0;

    for (0..analyzed.value.ir.types.count()) |type_index| {
        if (analyzed.value.ir.types.at(type_index) == .enumeration) enum_count += 1;
    }

    try testing.expectEqual(@as(usize, 1), enum_count);

    const up3_user_zx =
        \\import helper from "..3/shared/helper"
        \\
        \\import type { Item } from "..3/shared/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = Item
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const verified_main_zx =
        \\import up3User from "./src/dir/a/b/c/up3_user"
        \\import ancUser from "./src/dir/deep/anc_user"
        \\import { Kind } from "./src/dir/shared/model"
        \\import relUser from "./src/dir/shared/rel_user"
        \\import localUser from "./src/dir/sub/local_user"
        \\import pkgUser from "./src/dir/sub/pkg_user"
        \\
        \\import type { Item } from "./src/dir/shared/model"
        \\
        \\export type Input = Item
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = relUser(up3User(ancUser(pkgUser(localUser(in)))))
        \\
        \\    return match out.kind {
        \\        Kind.Alpha => out.value + 10,
        \\        Kind.Beta => out.value + 20
        \\    }
        \\}
        \\
    ;

    const verified_sources = [_]compiler.project.Source{
        .{ .path = "main.zx", .source = verified_main_zx },
        .{ .path = "src/dir/shared/model.zx", .source = model_zx },
        .{ .path = "src/dir/shared/helper.zx", .source = shared_helper_zx },
        .{ .path = "src/dir/sub/local_user.zx", .source = local_user_zx },
        .{ .path = "src/dir/sub/pkg_user.zx", .source = pkg_user_zx },
        .{ .path = "src/dir/deep/anc_user.zx", .source = anc_user_zx },
        .{ .path = "src/dir/a/b/c/up3_user.zx", .source = up3_user_zx },
        .{ .path = "src/dir/shared/rel_user.zx", .source = rel_user_zx },
    };

    try expectCompileVerifiedOk(&verified_sources, opts);
}

test "DX-81 RX dependency graph preserves exact unknown prefix and ambiguous ancestor diagnostics" {
    const empty_sources = [_]compiler.project.Source{};

    const dummy_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Return value={$in} />
        \\</Module>
        \\
    ;
    const unknown_prefix_mods = [_]ModuleDef{
        .{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call module="@unknown/mod" in={$in} />
            \\
            \\    <Return value={$ctx.mod} />
            \\</Module>
            ,
        },
        .{ .path = "mod.rx", .source = dummy_rx },
    };

    try expectRxInferFailure(
        "main.rx",
        &unknown_prefix_mods,
        &empty_sources,
        .{ .entry = "main.rx", .root_dir = "/project" },
        "unknown path prefix",
        "@unknown",
    );

    const ambiguous_ancestor_mods = [_]ModuleDef{
        .{
            .path = "dup/mid/dup/main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call module="^dup/mod" in={$in} />
            \\
            \\    <Return value={$ctx.mod} />
            \\</Module>
            ,
        },
        .{ .path = "dup/mod.rx", .source = dummy_rx },
        .{ .path = "dup/mid/dup/mod.rx", .source = dummy_rx },
    };

    try expectRxInferFailure(
        "dup/mid/dup/main.rx",
        &ambiguous_ancestor_mods,
        &empty_sources,
        .{ .entry = "dup/mid/dup/main.rx", .root_dir = "/project" },
        "ambiguous ancestor anchor",
        "^dup",
    );
}
