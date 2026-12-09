const std = @import("std");
const compiler = @import("compiler");

fn source(allocator: std.mem.Allocator, input: []const u8, output: []const u8, body: []const u8, imported: bool) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{s}export type Input = {s}\n\nexport type Output = {s}\n\nexport default function (in: Input): Output {{\n{s}\n}}\n", .{
        if (imported) "import dependency from \"./dependency\"\n\n" else "",
        input,
        output,
        body,
    });
}

test "function return ownership distinguishes new data and borrowed views" {
    const cases = [_]struct { input: []const u8, output: []const u8, dependency: []const u8, body: []const u8, borrowed: bool }{
        .{ .input = "u64", .output = "u64[]", .dependency = "  return [in]\n", .body = "  const values = dependency(in)\n  const [next, _] = values.reverse()\n\n  return next\n", .borrowed = false },
        .{ .input = "u64[]", .output = "u64[]", .dependency = "  return in\n", .body = "  const values = dependency(in)\n  const [next, _] = values.reverse()\n\n  return next\n", .borrowed = true },
        .{ .input = "{ choose: bool\n items: u64[] }", .output = "u64[]", .dependency = "  if (in.choose) {\n    return [1]\n  }\n\n  return in.items\n", .body = "  const values = dependency(in)\n  const [next, _] = values.reverse()\n\n  return next\n", .borrowed = true },
    };

    for (cases) |case| {
        const main = try source(std.testing.allocator, case.input, case.output, case.body, true);

        defer std.testing.allocator.free(main);

        const dependency = try source(std.testing.allocator, case.input, case.output, case.dependency, false);

        defer std.testing.allocator.free(dependency);

        var result = try compiler.project.analyze(std.testing.allocator, &.{ .{ .path = "main.zx", .source = main }, .{ .path = "dependency.zx", .source = dependency } }, .{ .entry = "main.zx", .root_dir = "/project" });

        defer result.deinit();

        try std.testing.expect(result.value == .ir);
        try std.testing.expectEqual(.owned, result.value.ir.output_ownership);
        try std.testing.expectEqual(@as(compiler.ir.Ownership, if (case.borrowed) .borrowed else .owned), result.value.ir.functions.at(0).output_ownership);
        try std.testing.expect(try compiler.validateIr(std.testing.allocator, result.value.ir) == null);
    }
}

test "borrowed return cannot be forged into an owned IR contract" {
    const text = try source(std.testing.allocator, "u64[]", "u64[]", "  return in\n", false);

    defer std.testing.allocator.free(text);

    var parsed = try compiler.parse(std.testing.allocator, text, "main.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);
    try std.testing.expectEqual(.borrowed, analyzed.value.ir.output_ownership);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analyzed.value.ir) == null);

    var forged = analyzed.value.ir;
    forged.output_ownership = .owned;

    const diagnostic = (try compiler.validateIr(std.testing.allocator, forged)).?;

    try std.testing.expectEqual(.contract, diagnostic.code);
}

test "a returned read-only view remains valid alongside a reversed copy" {
    const main = try source(std.testing.allocator, "void", "u64", "  const values: u64[] = [1, 2]\n  const view = dependency(values)\n  const [next, _] = values.reverse()\n\n  return view.length + next.length\n", true);

    defer std.testing.allocator.free(main);

    const dependency = try source(std.testing.allocator, "u64[]", "u64[]", "  return in\n", false);

    defer std.testing.allocator.free(dependency);

    var result = try compiler.project.analyze(std.testing.allocator, &.{ .{ .path = "main.zx", .source = main }, .{ .path = "dependency.zx", .source = dependency } }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, result.value.ir) == null);
}

fn runEmittedModulesTest(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    check_source: ?fn (bundle: *const compiler.zig.ModuleBundle) anyerror!void,
    runner_code: []const u8,
) !void {
    var analysis = try compiler.project.analyze(allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    if (check_source) |check_fn| {
        try check_fn(&bundle);
    }

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = bundle.entry.name, .data = bundle.entry.source });

    for (bundle.modules) |mod| {
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = mod.name, .data = mod.source });
    }

    const driver_code = try std.fmt.allocPrint(allocator, "const entry = @import(\"{s}\");\n{s}", .{ bundle.entry.name, runner_code });

    defer allocator.free(driver_code);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = driver_code });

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
        std.debug.print("emitted runner failed:\n{s}\n{s}\n--- entry ---\n{s}\n", .{ proc.stdout, proc.stderr, bundle.entry.source });

        return error.ChildProcessFailed;
    }
}

fn expectNoWeakenInEntry(bundle: *const compiler.zig.ModuleBundle) !void {
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_weaken_") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".cap = 0") == null);
}

fn expectOnlyFieldAWeakenedInEntry(bundle: *const compiler.zig.ModuleBundle) !void {
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ").b).cap = 0") == null);
}

test "read-only non-escaping calls omit zx_weaken and preserve caller exclusivity" {
    const main_src =
        \\import inspect from "./inspect"
        \\import label from "./label"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [10, 20]
        \\  const b: u64[] = [30, 40]
        \\  const state = { a, b }
        \\  const sum = inspect(state)
        \\  const tag = label(state)
        \\  const [pushed, _] = state.a.push(5)
        \\  return sum + tag.length + pushed.length + state.b.length + pushed[2]
        \\}
    ;
    const inspect_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.a[0] + in.a[1] + in.b[0] + in.b[1]
        \\}
    ;
    const label_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\  return in.a.length + in.b.length > 0 ? "ok" : "empty"
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "inspect.zx", .source = inspect_src },
        .{ .path = "label.zx", .source = label_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 112), out);
        \\}
    );
}

test "partial struct borrow weakens only returned field without polluting read-only sibling" {
    const main_src =
        \\import takeA from "./take_a"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [1, 2]
        \\  const b: u64[] = [3, 4]
        \\  const state = { a, b }
        \\  const view = takeA(state)
        \\  const [next_b, _] = state.b.reverse()
        \\  return view.length + next_b[0] + next_b[1] + state.a[0]
        \\}
    ;
    const take_a_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "take_a.zx", .source = take_a_src },
    }, expectOnlyFieldAWeakenedInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 10), out);
        \\}
    );
}

test "callee buffer reuse operations do not corrupt caller owned list" {
    const cases = [_]struct { helper: []const u8, expected: u64 }{
        .{ .helper = "  const [next, _] = in.map(x => x + 10)\n  return next.length", .expected = 3123 },
        .{ .helper = "  const next = in.filter(x => x > 1)\n  return next.length", .expected = 2123 },
        .{ .helper = "  const [next, _] = in.splice(1, 1, [99])\n  return next.length", .expected = 3123 },
        .{ .helper = "  const [next, _] = in.push(99)\n  return next.length", .expected = 4123 },
        .{ .helper = "  const [next, _] = in.concat([99])\n  return next.length", .expected = 4123 },
    };

    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  const count = helper(xs)
        \\  return count * 1000 + xs[0] * 100 + xs[1] * 10 + xs[2]
        \\}
    ;

    for (cases) |case| {
        const helper_src = try source(std.testing.allocator, "u64[]", "u64", case.helper, false);

        defer std.testing.allocator.free(helper_src);

        const runner = try std.fmt.allocPrint(std.testing.allocator,
            \\const std = @import("std");
            \\test "runtime output" {{
            \\    const out = try entry.callValue(std.testing.allocator);
            \\    try std.testing.expectEqual(@as(u64, {d}), out);
            \\}}
        , .{case.expected});

        defer std.testing.allocator.free(runner);

        try runEmittedModulesTest(std.testing.allocator, &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "helper.zx", .source = helper_src },
        }, null, runner);
    }
}

test "partial destructuring preserves sibling field exclusivity and emits no zx_weaken" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2], b: [3, 4] }
        \\  const { a } = s
        \\  const [a2, _] = a.push(5)
        \\  const [b2, _] = s.b.push(6)
        \\  return a2.length + b2.length + a2[2] + b2[2]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 17), out);
        \\}
    );
}

test "last-use destructuring with object spread override omits zx_weaken" {
    const main_src =
        \\import update from "./update"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2], b: [3, 4] }
        \\  const out = update(s)
        \\  return out.a.length + out.b.length + out.a[2]
        \\}
    ;
    const update_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: in.a, b: in.b }
        \\  const { a } = s
        \\  const [a2, _] = a.push(9)
        \\  return { ...s, a: a2 }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "update.zx", .source = update_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 14), out);
        \\}
    );
}

test "destructured part aliased with later source field read preserves original contents" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2, 3], b: [4, 5] }
        \\  const { a } = s
        \\  const [next_a, _] = s.a.reverse()
        \\  return a[0] * 100 + next_a[0] * 10 + s.b.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 132), out);
        \\}
    );
}

test "loop-captured destructured part is protected across iterations" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2, 3], b: [4, 5] }
        \\  const { a } = s
        \\  return loop({ i: 0, acc: 0 }, {
        \\    while: st => st.i < 3,
        \\    next: st => {
        \\      const [rev, _] = a.reverse()
        \\      st.acc += rev[0] * 10 + a[0]
        \\      st.i += 1
        \\    },
        \\    return: st => st.acc + s.b.length
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 95), out);
        \\}
    );
}

comptime {
    _ = @import("loans/root.zig");
    _ = @import("reduce/root.zig");
    _ = @import("reduce/tuple.zig");
    _ = @import("reduce/receiver.zig");
}
