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

    if (issue.code != .module or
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

fn expectRxCompileOk(entry: []const u8, mod_defs: []const ModuleDef, sources: []const compiler.project.Source, options: compiler.project.Options) !void {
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

    const bundle = try compiler.zig.emitBundle(testing.allocator, inferred.value.contract.program);

    defer bundle.deinit(testing.allocator);

    try testing.expect(bundle.source.len > 0);

    const zcode = try testing.allocator.dupeSentinel(u8, bundle.source, 0);

    defer testing.allocator.free(zcode);

    var ast = try std.zig.Ast.parse(testing.allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(testing.allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }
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

    if ((needle1.len != 0 and std.mem.indexOf(u8, msg, needle1) == null) or
        (needle2.len != 0 and std.mem.indexOf(u8, msg, needle2) == null))
    {
        std.debug.print("unexpected rx diagnostic ({s}): {s} (expected '{s}' and '{s}')\n", .{ inferred.value.diagnostic.path, msg, needle1, needle2 });

        return error.TestUnexpectedDiagnostic;
    }
}

test "MP-1 specifier.classify routes ~scope/pkg, @prefix/, ^dir/, and ..N/ and rejects malformed specifiers" {
    const valid_cases = [_]struct { spec: []const u8, kind: compiler.project.specifier.Kind }{
        .{ .spec = "~scope/pkg", .kind = .package },
        .{ .spec = "~scope/pkg/sub", .kind = .package },
        .{ .spec = "@frontend/lexer", .kind = .file },
        .{ .spec = "^zig/partition/print", .kind = .file },
        .{ .spec = "..3/a/b", .kind = .file },
    };

    for (valid_cases) |case| {
        try testing.expectEqual(case.kind, try compiler.project.specifier.classify(case.spec));
    }

    const invalid_cases = [_][]const u8{
        "~",
        "~/foo",
        "~foo",
        "@",
        "@frontend",
        "^",
        "^single",
        "..3",
    };

    for (invalid_cases) |spec| {
        try testing.expectError(error.InvalidSpecifier, compiler.project.specifier.classify(spec));
    }
}

test "MP-1 ..N/<subpath> resolves multi-level parent paths and rejects invalid levels or package escapes" {
    const up1_main =
        \\import helper from "..1/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const up2_main =
        \\import helper from "..2/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    const up3_main =
        \\import helper from "..3/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "a/b/main.zx", .source = up1_main },
            .{ .path = "a/helper.zx", .source = helper_zx },
        };
        const opts: compiler.project.Options = .{ .entry = "a/b/main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();
    }

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "a/b/c/main.zx", .source = up2_main },
            .{ .path = "a/helper.zx", .source = helper_zx },
        };
        const opts: compiler.project.Options = .{ .entry = "a/b/c/main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();
    }

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "a/b/c/d/main.zx", .source = up3_main },
            .{ .path = "a/helper.zx", .source = helper_zx },
        };
        const opts: compiler.project.Options = .{ .entry = "a/b/c/d/main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();

        try expectCompileVerifiedOk(&sources, opts);
    }

    for ([_][]const u8{ "..0/helper", "..01/helper", "..3/../a" }) |bad_spec| {
        const bad_src = try std.fmt.allocPrint(
            testing.allocator,
            "import helper from \"{s}\"\n\nexport type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{\n    return helper(in)\n}}\n",
            .{bad_spec},
        );

        defer testing.allocator.free(bad_src);

        try expectAnalyzeFailure(&.{
            .{ .path = "a/b/c/d/main.zx", .source = bad_src },
            .{ .path = "a/helper.zx", .source = helper_zx },
            .{ .path = "a/a.zx", .source = helper_zx },
        }, .{ .entry = "a/b/c/d/main.zx", .root_dir = "/project" }, "", "");
    }

    const boundary_msg = "file import crosses a package boundary; declare and import the package dependency";

    try expectAnalyzeFailure(&.{
        .{ .path = "a/main.zx", .source = up2_main },
        .{ .path = "helper.zx", .source = helper_zx },
    }, .{ .entry = "a/main.zx", .root_dir = "/project" }, boundary_msg, "");

    const scopes = [_]compiler.project.PackageScope{
        .{ .root = "/ws/a", .packages = &.{} },
        .{ .root = "/ws/b", .packages = &.{} },
    };

    const cross_pkg_src =
        \\import helper from "..2/b/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    try expectAnalyzeFailure(&.{
        .{ .path = "/ws/a/sub/main.zx", .source = cross_pkg_src },
        .{ .path = "/ws/b/helper.zx", .source = helper_zx },
    }, .{ .entry = "/ws/a/sub/main.zx", .root_dir = "/ws", .package_scopes = &scopes }, boundary_msg, "");
}

test "MP-1 ^<dir>/<subpath> resolves single and multi-segment ancestor anchors and rejects ambiguous or missing anchors" {
    const single_main =
        \\import helper from "^zig/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "backends/zig/partition/print/main.zx", .source = single_main },
            .{ .path = "backends/zig/helper.zx", .source = helper_zx },
        };
        const opts: compiler.project.Options = .{ .entry = "backends/zig/partition/print/main.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();

        try expectCompileVerifiedOk(&sources, opts);
    }

    const disambig_main =
        \\import helper from "^tree/output/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "src/output/tree/output/leaf.zx", .source = disambig_main },
            .{ .path = "src/output/tree/output/helper.zx", .source = helper_zx },
            .{ .path = "src/output/helper.zx", .source = helper_zx },
        };
        const opts: compiler.project.Options = .{ .entry = "src/output/tree/output/leaf.zx", .root_dir = "/project" };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        defer analyzed.deinit();

        const main_mod = analyzed.modules[analyzed.modules.len - 1];

        try testing.expectEqualStrings("/project/src/output/tree/output/helper.zx", main_mod.imports[0].target.path);
        try expectCompileVerifiedOk(&sources, opts);
    }

    const ambiguous_main =
        \\import helper from "^output/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    try expectAnalyzeFailure(&.{
        .{ .path = "src/output/tree/output/leaf.zx", .source = ambiguous_main },
        .{ .path = "src/output/tree/output/helper.zx", .source = helper_zx },
        .{ .path = "src/output/helper.zx", .source = helper_zx },
    }, .{ .entry = "src/output/tree/output/leaf.zx", .root_dir = "/project" }, "ambiguous ancestor anchor", "");

    const missing_main =
        \\import helper from "^missing/helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    try expectAnalyzeFailure(&.{
        .{ .path = "src/sub/leaf.zx", .source = missing_main },
        .{ .path = "src/helper.zx", .source = helper_zx },
    }, .{ .entry = "src/sub/leaf.zx", .root_dir = "/project" }, "unknown ancestor anchor", "");
}

test "MP-1 @<prefix>/<subpath> resolves via Options.path_prefixes in ZX and RX and reports unknown prefix" {
    const prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@front", .target = "frontend" },
    };
    const zx_main =
        \\import helper from "@front/helper"
        \\
        \\import type { Pair } from "@front/types"
        \\
        \\export type Input = Pair
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
    ;

    {
        const sources = [_]compiler.project.Source{
            .{ .path = "main.zx", .source = zx_main },
            .{ .path = "frontend/helper.zx", .source = pair_helper_zx },
            .{ .path = "frontend/types.zx", .source = types_zx },
        };

        const opts: compiler.project.Options = .{ .entry = "main.zx", .root_dir = "/project", .path_prefixes = &prefixes };
        var analyzed = try expectAnalyzeOk(&sources, opts);

        analyzed.deinit();

        try expectCompileVerifiedOk(&sources, opts);
    }

    const rx_sources = [_]compiler.project.Source{
        .{ .path = "/project/frontend/types.zx", .source = types_zx },
        .{ .path = "/project/frontend/helper.zx", .source = pair_helper_zx },
        .{ .path = "/project/frontend/step.zx", .source = helper_zx },
    };

    const rx_mods = [_]ModuleDef{
        .{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Type from="@front/types" as="T" />
            \\
            \\    <Args in={T.Pair} out={u64} />
            \\
            \\    <Call fn="@front/helper" in={$in} />
            \\
            \\    <Call module="@front/mod" in={$ctx.helper} />
            \\
            \\    <Return value={$ctx.mod} />
            \\</Module>
            ,
        },
        .{
            .path = "frontend/mod.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="@front/step" in={$in} />
            \\
            \\    <Return value={$ctx.step} />
            \\</Module>
            ,
        },
    };

    try expectRxInferOk("main.rx", &rx_mods, &rx_sources, .{
        .entry = "main.rx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
    });

    const missing_zx =
        \\import bad from "@missing/foo"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
    ;

    try expectAnalyzeFailure(&.{
        .{ .path = "main.zx", .source = missing_zx },
    }, .{ .entry = "main.zx", .root_dir = "/project", .path_prefixes = &prefixes }, "unknown path prefix \"@missing\"", "~missing/");

    const missing_rx = [_]ModuleDef{
        .{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="@missing/foo" in={$in} />
            \\
            \\    <Return value={$ctx.foo} />
            \\</Module>
            ,
        },
    };

    try expectRxInferFailure("main.rx", &missing_rx, &.{}, .{
        .entry = "main.rx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
    }, "unknown path prefix \"@missing\"", "~missing/");
}

test "MP-1 equivalent ./, ..2/, ^shared/, @/, and @shared/ paths share exact nominal type identity" {
    const model_zx =
        \\export enum Mode {
        \\    Fast,
        \\    Safe
        \\}
        \\
        \\export type Packet = {
        \\    mode: Mode,
        \\    value: u64
        \\}
        \\
    ;

    const dot_user_zx =
        \\import { Mode } from "./model"
        \\
        \\import type { Packet } from "./model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = Packet
        \\
        \\export default function (in: Input): Output {
        \\    return { mode: Mode.Fast, value: in.value + 1 }
        \\}
        \\
    ;

    const up2_user_zx =
        \\import type { Packet } from "..2/shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = Packet
        \\
        \\export default function (in: Input): Output {
        \\    return { mode: in.mode, value: in.value + 2 }
        \\}
        \\
    ;

    const anc_user_zx =
        \\import type { Packet } from "^shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = Packet
        \\
        \\export default function (in: Input): Output {
        \\    return { mode: in.mode, value: in.value + 3 }
        \\}
        \\
    ;

    const root_user_zx =
        \\import type { Packet } from "@/src/shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = Packet
        \\
        \\export default function (in: Input): Output {
        \\    return { mode: in.mode, value: in.value + 4 }
        \\}
        \\
    ;

    const prefix_user_zx =
        \\import { Mode } from "@shared/model"
        \\
        \\import type { Packet } from "@shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in.mode {
        \\        Mode.Fast => in.value + 10,
        \\        Mode.Safe => in.value + 20
        \\    }
        \\}
        \\
    ;

    const main_zx =
        \\import up2User from "./src/a/b/up2_user"
        \\import ancUser from "./src/shared/deep/anc_user"
        \\import dotUser from "./src/shared/dot_user"
        \\import prefixUser from "./src/sub/prefix_user"
        \\import rootUser from "./src/sub/root_user"
        \\
        \\import type { Packet } from "./src/shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return prefixUser(rootUser(ancUser(up2User(dotUser(in)))))
        \\}
        \\
    ;

    const prefixes = [_]compiler.project.PathPrefix{
        .{ .name = "@shared", .target = "src/shared" },
    };

    const sources = [_]compiler.project.Source{
        .{ .path = "main.zx", .source = main_zx },
        .{ .path = "src/shared/model.zx", .source = model_zx },
        .{ .path = "src/shared/dot_user.zx", .source = dot_user_zx },
        .{ .path = "src/a/b/up2_user.zx", .source = up2_user_zx },
        .{ .path = "src/shared/deep/anc_user.zx", .source = anc_user_zx },
        .{ .path = "src/sub/root_user.zx", .source = root_user_zx },
        .{ .path = "src/sub/prefix_user.zx", .source = prefix_user_zx },
    };

    const opts: compiler.project.Options = .{
        .entry = "main.zx",
        .root_dir = "/project",
        .path_prefixes = &prefixes,
    };

    var analyzed = try expectAnalyzeOk(&sources, opts);

    defer analyzed.deinit();

    try testing.expectEqual(@as(usize, 7), analyzed.modules.len);

    var enum_count: usize = 0;

    for (0..analyzed.value.ir.types.count()) |type_index| {
        if (analyzed.value.ir.types.at(type_index) == .enumeration) enum_count += 1;
    }

    try testing.expectEqual(@as(usize, 1), enum_count);

    const up3_user_zx =
        \\import type { Packet } from "..3/shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = Packet
        \\
        \\export default function (in: Input): Output {
        \\    return { mode: in.mode, value: in.value + 2 }
        \\}
        \\
    ;

    const verified_main_zx =
        \\import up3User from "./src/a/b/c/up3_user"
        \\import ancUser from "./src/shared/deep/anc_user"
        \\import dotUser from "./src/shared/dot_user"
        \\import prefixUser from "./src/sub/prefix_user"
        \\import rootUser from "./src/sub/root_user"
        \\
        \\import type { Packet } from "./src/shared/model"
        \\
        \\export type Input = Packet
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return prefixUser(rootUser(ancUser(up3User(dotUser(in)))))
        \\}
        \\
    ;

    const verified_sources = [_]compiler.project.Source{
        .{ .path = "main.zx", .source = verified_main_zx },
        .{ .path = "src/shared/model.zx", .source = model_zx },
        .{ .path = "src/shared/dot_user.zx", .source = dot_user_zx },
        .{ .path = "src/a/b/c/up3_user.zx", .source = up3_user_zx },
        .{ .path = "src/shared/deep/anc_user.zx", .source = anc_user_zx },
        .{ .path = "src/sub/root_user.zx", .source = root_user_zx },
        .{ .path = "src/sub/prefix_user.zx", .source = prefix_user_zx },
    };

    try expectCompileVerifiedOk(&verified_sources, opts);
}

test "MP-4 RX <Call fn=\"pkg/...\" /> resolves workspace package exports and package aliases end-to-end" {
    const packages = [_]compiler.project.Package{
        .{ .specifier = "helper_pkg/ops/add", .entry = "deps/helper_pkg/src/ops/add.zx" },
        .{ .specifier = "helper_pkg/ops/flow", .entry = "deps/helper_pkg/src/ops/flow.rx" },
    };

    const scopes = [_]compiler.project.PackageScope{
        .{ .root = "/ws/app", .packages = &packages },
        .{ .root = "/ws/deps/helper_pkg", .packages = &.{} },
    };

    const ws_sources = [_]compiler.project.Source{
        .{ .path = "/ws/deps/helper_pkg/src/ops/add.zx", .source = helper_zx },
        .{ .path = "/ws/deps/helper_pkg/src/ops/step.zx", .source = helper_zx },
    };

    const ws_mods = [_]ModuleDef{
        .{
            .path = "app/src/main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="helper_pkg/ops/add" in={$in} />
            \\
            \\    <Call module="helper_pkg/ops/flow" in={$ctx.add} />
            \\
            \\    <Return value={$ctx.flow} />
            \\</Module>
            ,
        },
        .{
            .path = "deps/helper_pkg/src/ops/flow.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="./step" in={$in} />
            \\
            \\    <Return value={$ctx.step} />
            \\</Module>
            ,
        },
    };

    try expectRxCompileOk("app/src/main.rx", &ws_mods, &ws_sources, .{
        .entry = "app/src/main.rx",
        .root_dir = "/ws",
        .package_scopes = &scopes,
    });

    const alias_roots = [_][]const u8{"helper_pkg"};

    const alias_sources = [_]compiler.project.Source{
        .{ .path = "helper_pkg/ops/add.zx", .source = helper_zx },
    };

    const alias_mods = [_]ModuleDef{
        .{
            .path = "app/main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="helper_pkg/ops/add" in={$in} />
            \\
            \\    <Return value={$ctx.add} />
            \\</Module>
            ,
        },
    };

    try expectRxCompileOk("app/main.rx", &alias_mods, &alias_sources, .{
        .entry = "app/main.rx",
        .root_dir = ".",
        .alias_roots = &alias_roots,
    });
}
