const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const CompiledBundle = struct {
    source: [:0]u8,
    types: []u8,
    fn deinit(self: CompiledBundle, allocator: std.mem.Allocator) void {
        allocator.free(self.source);
        allocator.free(self.types);
    }
};

const RxReport = struct {
    bundle: CompiledBundle,
    fn_names: [][]const u8,
    fn count(self: RxReport, sub: []const u8) usize {
        var hits: usize = 0;

        for (self.fn_names) |name| {
            if (std.mem.indexOf(u8, name, sub) != null) hits += 1;
        }

        return hits;
    }
    fn dumpNames(self: RxReport) void {
        for (self.fn_names, 0..) |name, i| {
            std.debug.print("fn[{d}]: {s}\n", .{ i, name });
        }
    }

    fn deinit(self: RxReport, allocator: std.mem.Allocator) void {
        self.bundle.deinit(allocator);

        for (self.fn_names) |name| allocator.free(name);

        allocator.free(self.fn_names);
    }
};

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;

    var i: usize = 0;

    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) {
            return true;
        }
    }

    return false;
}

fn emitValidatedBundle(allocator: std.mem.Allocator, program: anytype) !CompiledBundle {
    if (try compiler.validateIr(allocator, program)) |issue| {
        std.debug.print("invalid IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    const zcode = try allocator.allocSentinel(u8, bundle.source.len, 0);

    errdefer allocator.free(zcode);
    @memcpy(zcode, bundle.source);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    const types_copy = try allocator.dupe(u8, bundle.types);

    return .{ .source = zcode, .types = types_copy };
}

fn compileRxMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !RxReport {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);

    defer {
        for (parsed_list) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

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
            "unexpected rx diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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
    const bundle = try emitValidatedBundle(allocator, contract.program);

    errdefer bundle.deinit(allocator);

    const names = try allocator.alloc([]const u8, contract.program.functions.files.len);
    var names_filled: usize = 0;

    errdefer {
        for (names[0..names_filled]) |name| allocator.free(name);

        allocator.free(names);
    }

    for (contract.program.functions.files, 0..) |f, i| {
        names[i] = try allocator.dupe(u8, f);
        names_filled += 1;
    }

    return .{
        .bundle = bundle,
        .fn_names = names,
    };
}

fn expectRxDiagnosticMulti(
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
        std.debug.print("expected rx diagnostic for entry '{s}', but succeeded\n", .{entry});

        return error.TestExpectedDiagnostic;
    }

    if (expected_code) |code| {
        if (!std.mem.eql(u8, code, result.value.diagnostic.code)) {
            std.debug.print(
                "rx diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
                .{ code, result.value.diagnostic.code, result.value.diagnostic.message },
            );
        }

        try std.testing.expectEqualStrings(code, result.value.diagnostic.code);
    }

    if (expected_substr) |sub| {
        if (!containsIgnoreCase(result.value.diagnostic.message, sub)) {
            std.debug.print(
                "rx diagnostic message '{s}' missing substring '{s}'\n",
                .{ result.value.diagnostic.message, sub },
            );

            return error.TestExpectedSubstring;
        }
    }
}

fn runGeneratedRunner(
    allocator: std.mem.Allocator,
    bundle: CompiledBundle,
    runner_code: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const gen_path = try std.fs.path.join(allocator, &.{ dir_path, "gen.zig" });

    defer allocator.free(gen_path);

    const abi_path = try std.fs.path.join(allocator, &.{ dir_path, "types.zig" });

    defer allocator.free(abi_path);

    const runner_arg = try std.fmt.allocPrint(allocator, "-Mroot={s}", .{runner_path});

    defer allocator.free(runner_arg);

    const gen_arg = try std.fmt.allocPrint(allocator, "-Mgen={s}", .{gen_path});

    defer allocator.free(gen_arg);

    const abi_arg = try std.fmt.allocPrint(allocator, "-Mzxc_abi={s}", .{abi_path});

    defer allocator.free(abi_arg);

    const argv = [_][]const u8{
        "zig",
        "test",
        "--dep",
        "gen",
        "--dep",
        "zxc_abi",
        runner_arg,
        "--dep",
        "zxc_abi",
        gen_arg,
        abi_arg,
    };

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &argv,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(90), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print(
            "generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n",
            .{ proc.stdout, proc.stderr, bundle.source },
        );

        return error.ChildProcessFailed;
    }
}

const default_encode_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 1
    \\}
;

const default_tag_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 2
    \\}
;

const codec_zx =
    \\import encode from "./default_encode"
    \\import tag from "./default_tag"
    \\
    \\export capability Codec {
    \\    encode,
    \\    tag
    \\}
;

const step_zx =
    \\import codec from "./codec"
    \\
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return codec.encode(in * 2)
    \\}
;

const pipeline_zx =
    \\import step from "./step"
    \\
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return step(in) + 3
    \\}
;

const fast_encode_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 100
    \\}
;

const fast_tag_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 200
    \\}
;

const fast_codec_zx =
    \\export { default as encode } from "./fast_encode"
    \\export { default as tag } from "./fast_tag"
;

const alt_encode_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 500
    \\}
;

const alt_tag_zx =
    \\export type Input = u32
    \\
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    return in + 600
    \\}
;

const alt_codec_zx =
    \\export { default as encode } from "./alt_encode"
    \\export { default as tag } from "./alt_tag"
;

test "M4-light 1: custom export capability monomorphizes two implementations through 2-hop transitive ZX chain" {
    const allocator = std.testing.allocator;

    const fast_branch_rx =
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\    <Provider capability="Codec" with="fast_codec" />
        \\    <Call fn="pipeline" in={$in} />
        \\    <Return value={$ctx.pipeline} />
        \\</Module>
    ;

    const alt_branch_rx =
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\    <Provider capability="Codec" with="alt_codec" />
        \\    <Call fn="pipeline" in={$in} />
        \\    <Return value={$ctx.pipeline} />
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u32} out={{ fast: u32, alt: u32, default_out: u32 }} />
        \\    <Call fn="pipeline" in={$in} />
        \\    <Parallel>
        \\        <Task name="fast_branch">
        \\            <Call module="fast_branch.rx" in={$in} />
        \\            <Return value={$ctx.fast_branch} />
        \\        </Task>
        \\        <Task name="alt_branch">
        \\            <Call module="alt_branch.rx" in={$in} />
        \\            <Return value={$ctx.alt_branch} />
        \\        </Task>
        \\    </Parallel>
        \\    <Return value={{
        \\        fast: $ctx.task.fast_branch,
        \\        alt: $ctx.task.alt_branch,
        \\        default_out: $ctx.pipeline
        \\    }} />
        \\</Module>
    ;

    const report = try compileRxMulti(
        allocator,
        "app/main.rx",
        &.{
            .{ .path = "app/fast_branch.rx", .text = fast_branch_rx },
            .{ .path = "app/alt_branch.rx", .text = alt_branch_rx },
            .{ .path = "app/main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "app/default_encode.zx", .source = default_encode_zx },
            .{ .path = "app/default_tag.zx", .source = default_tag_zx },
            .{ .path = "app/codec.zx", .source = codec_zx },
            .{ .path = "app/step.zx", .source = step_zx },
            .{ .path = "app/pipeline.zx", .source = pipeline_zx },
            .{ .path = "app/fast_encode.zx", .source = fast_encode_zx },
            .{ .path = "app/fast_tag.zx", .source = fast_tag_zx },
            .{ .path = "app/fast_codec.zx", .source = fast_codec_zx },
            .{ .path = "app/alt_encode.zx", .source = alt_encode_zx },
            .{ .path = "app/alt_tag.zx", .source = alt_tag_zx },
            .{ .path = "app/alt_codec.zx", .source = alt_codec_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("step.zx::__cap_") < 2 or report.count("pipeline.zx::__cap_") < 2) {
        report.dumpNames();
    }

    try std.testing.expect(report.count("step.zx::__cap_") >= 2);
    try std.testing.expect(report.count("pipeline.zx::__cap_") >= 2);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "two custom capability implementations execute distinct static clones" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), 10);
        \\
        \\    try std.testing.expectEqual(@as(u32, 123), out.fast);
        \\    try std.testing.expectEqual(@as(u32, 523), out.alt);
        \\    try std.testing.expectEqual(@as(u32, 24), out.default_out);
        \\}
    ;

    try runGeneratedRunner(allocator, report.bundle, runner_code);
}

test "M4-light 2: unused custom export capability wrapped in Provider compiles and runs without hardcoded std whitelist" {
    const allocator = std.testing.allocator;

    const unused_ping_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 9
        \\}
    ;

    const unused_cap_zx =
        \\import ping from "./unused_ping"
        \\
        \\export capability UnusedCap {
        \\    ping
        \\}
    ;

    const mock_unused_zx =
        \\export { default as ping } from "./unused_ping"
    ;

    const pure_calc_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in * 4
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\    <Provider capability="UnusedCap" with="mock_unused" />
        \\    <Call fn="pure_calc" in={$in} />
        \\    <Return value={$ctx.pure_calc} />
        \\</Module>
    ;

    const report = try compileRxMulti(
        allocator,
        "app/main.rx",
        &.{.{ .path = "app/main.rx", .text = main_rx }},
        &.{
            .{ .path = "app/unused_ping.zx", .source = unused_ping_zx },
            .{ .path = "app/unused_cap.zx", .source = unused_cap_zx },
            .{ .path = "app/mock_unused.zx", .source = mock_unused_zx },
            .{ .path = "app/pure_calc.zx", .source = pure_calc_zx },
        },
    );

    defer report.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), report.count("pure_calc.zx::__cap_"));

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "unused custom capability provider executes pure body" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u32, 28), try gen.executeIn(arena.allocator(), 7));
        \\}
    ;

    try runGeneratedRunner(allocator, report.bundle, runner_code);
}

test "M4-light 3: nested Provider shadows outer custom capability and restores it after scope exit" {
    const allocator = std.testing.allocator;

    const branch_rx =
        \\<Module>
        \\    <If on={$in > 0}>
        \\        <Provider capability="Codec" with="alt_codec" />
        \\        <Call fn="pipeline" in={$in} />
        \\        <Return value={$ctx.pipeline} />
        \\        <Else>
        \\            <Call fn="pipeline" in={$in} />
        \\            <Return value={$ctx.pipeline} />
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u32} out={{ before: u32, inner: u32, restored: u32 }} />
        \\    <Provider capability="Codec" with="fast_codec" />
        \\    <Call fn="step" in={$in} />
        \\    <Call module="branch.rx" in={$in} />
        \\    <Call fn="pipeline" in={$in} />
        \\    <Return value={{
        \\        before: $ctx.step,
        \\        inner: $ctx.branch,
        \\        restored: $ctx.pipeline
        \\    }} />
        \\</Module>
    ;

    const report = try compileRxMulti(
        allocator,
        "app/main.rx",
        &.{
            .{ .path = "app/branch.rx", .text = branch_rx },
            .{ .path = "app/main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "app/default_encode.zx", .source = default_encode_zx },
            .{ .path = "app/default_tag.zx", .source = default_tag_zx },
            .{ .path = "app/codec.zx", .source = codec_zx },
            .{ .path = "app/step.zx", .source = step_zx },
            .{ .path = "app/pipeline.zx", .source = pipeline_zx },
            .{ .path = "app/fast_encode.zx", .source = fast_encode_zx },
            .{ .path = "app/fast_tag.zx", .source = fast_tag_zx },
            .{ .path = "app/fast_codec.zx", .source = fast_codec_zx },
            .{ .path = "app/alt_encode.zx", .source = alt_encode_zx },
            .{ .path = "app/alt_tag.zx", .source = alt_tag_zx },
            .{ .path = "app/alt_codec.zx", .source = alt_codec_zx },
        },
    );

    defer report.deinit(allocator);

    try std.testing.expect(report.count("step.zx::__cap_") >= 2);
    try std.testing.expect(report.count("pipeline.zx::__cap_") >= 2);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "nested Provider overrides outer custom capability and restores outer on exit" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const pos = try gen.executeIn(arena.allocator(), 10);
        \\    try std.testing.expectEqual(@as(u32, 120), pos.before);
        \\    try std.testing.expectEqual(@as(u32, 523), pos.inner);
        \\    try std.testing.expectEqual(@as(u32, 123), pos.restored);
        \\
        \\    const zero = try gen.executeIn(arena.allocator(), 0);
        \\    try std.testing.expectEqual(@as(u32, 100), zero.before);
        \\    try std.testing.expectEqual(@as(u32, 103), zero.inner);
        \\    try std.testing.expectEqual(@as(u32, 103), zero.restored);
        \\}
    ;

    try runGeneratedRunner(allocator, report.bundle, runner_code);
}

test "M4-light 4: negative diagnostics for undeclared capability, missing method, and signature mismatch" {
    const allocator = std.testing.allocator;

    // 1. Genuinely undeclared capability
    try expectRxDiagnosticMulti(
        allocator,
        "app/main.rx",
        &.{.{
            .path = "app/main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="DoesNotExist" with="fast_codec" />
            \\    <Call fn="pipeline" in={1} />
            \\    <Return value={$ctx.pipeline} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "app/default_encode.zx", .source = default_encode_zx },
            .{ .path = "app/default_tag.zx", .source = default_tag_zx },
            .{ .path = "app/codec.zx", .source = codec_zx },
            .{ .path = "app/step.zx", .source = step_zx },
            .{ .path = "app/pipeline.zx", .source = pipeline_zx },
            .{ .path = "app/fast_encode.zx", .source = fast_encode_zx },
            .{ .path = "app/fast_tag.zx", .source = fast_tag_zx },
            .{ .path = "app/fast_codec.zx", .source = fast_codec_zx },
        },
        "capability",
        "unknown capability",
    );

    // 2. Missing called method
    try expectRxDiagnosticMulti(
        allocator,
        "app/main.rx",
        &.{.{
            .path = "app/main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="Codec" with="incomplete_codec" />
            \\    <Call fn="pipeline" in={1} />
            \\    <Return value={$ctx.pipeline} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "app/default_encode.zx", .source = default_encode_zx },
            .{ .path = "app/default_tag.zx", .source = default_tag_zx },
            .{ .path = "app/codec.zx", .source = codec_zx },
            .{ .path = "app/step.zx", .source = step_zx },
            .{ .path = "app/pipeline.zx", .source = pipeline_zx },
            .{ .path = "app/fast_tag.zx", .source = fast_tag_zx },
            .{
                .path = "app/incomplete_codec.zx",
                .source = "export { default as tag } from \"./fast_tag\"\n",
            },
        },
        "capability",
        "missing method 'encode'",
    );

    // 3. Incompatible method signature
    try expectRxDiagnosticMulti(
        allocator,
        "app/main.rx",
        &.{.{
            .path = "app/main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="Codec" with="bad_sig_codec" />
            \\    <Call fn="pipeline" in={1} />
            \\    <Return value={$ctx.pipeline} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "app/default_encode.zx", .source = default_encode_zx },
            .{ .path = "app/default_tag.zx", .source = default_tag_zx },
            .{ .path = "app/codec.zx", .source = codec_zx },
            .{ .path = "app/step.zx", .source = step_zx },
            .{ .path = "app/pipeline.zx", .source = pipeline_zx },
            .{
                .path = "app/bad_encode.zx",
                .source =
                \\export type Input = u32
                \\
                \\export type Output = string
                \\
                \\export default function (in: Input): Output {
                \\    return "bad"
                \\}
                ,
            },
            .{ .path = "app/fast_tag.zx", .source = fast_tag_zx },
            .{
                .path = "app/bad_sig_codec.zx",
                .source =
                \\export { default as encode } from "./bad_encode"
                \\export { default as tag } from "./fast_tag"
                ,
            },
        },
        "type_mismatch",
        "incompatible type signature",
    );
}
