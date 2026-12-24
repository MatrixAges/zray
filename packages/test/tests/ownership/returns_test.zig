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
    return runEmittedModulesWithNativeTest(allocator, sources, &.{}, null, check_source, runner_code);
}

const NativeHostModule = struct {
    name: []const u8,
    source: []const u8,
};

fn runEmittedModulesWithNativeTest(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
    host_module: ?NativeHostModule,
    check_source: ?fn (bundle: *const compiler.zig.ModuleBundle) anyerror!void,
    runner_code: []const u8,
) !void {
    var analysis = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = native_interfaces,
    });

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

    var arg_arena = std.heap.ArenaAllocator.init(allocator);

    defer arg_arena.deinit();

    const scratch = arg_arena.allocator();

    const entry_file = if (std.mem.endsWith(u8, bundle.entry.name, ".zig"))
        bundle.entry.name
    else
        try std.fmt.allocPrint(scratch, "{s}.zig", .{bundle.entry.name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = entry_file, .data = bundle.entry.source });

    const ModuleSpec = struct {
        stem: []const u8,
        file: []const u8,
        path: []const u8,
        source: []const u8,
    };

    var mod_specs = try scratch.alloc(ModuleSpec, bundle.modules.len);

    for (bundle.modules, 0..) |mod, i| {
        const stem = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name[0 .. mod.name.len - 4]

        else
            mod.name;

        const file = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name

        else
            try std.fmt.allocPrint(scratch, "{s}.zig", .{stem});
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = mod.source });

        mod_specs[i] = .{
            .stem = stem,
            .file = file,
            .path = try std.fs.path.join(scratch, &.{ dir_path, file }),
            .source = mod.source,
        };
    }

    const driver_code = try std.fmt.allocPrint(
        scratch,
        \\const entry = struct {{
        \\    pub fn callValue(alloc: @import("std").mem.Allocator) !@import("application").Output {{
        \\        var arena = @import("std").heap.ArenaAllocator.init(alloc);
        \\        defer arena.deinit();
        \\        return @import("application").executeValue(arena.allocator(), {{}});
        \\    }}
        \\    pub fn callRawValue(alloc: @import("std").mem.Allocator) !@import("application").Output {{
        \\        return @import("application").executeValue(alloc, {{}});
        \\    }}
        \\}};
        \\{s}
    ,
        .{runner_code},
    );

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = driver_code });

    const runner_path = try std.fs.path.join(scratch, &.{ dir_path, "runner.zig" });
    const entry_path = try std.fs.path.join(scratch, &.{ dir_path, entry_file });
    const abi_path = try std.fs.path.join(scratch, &.{ dir_path, "zxc_abi.zig" });
    var argv: std.ArrayList([]const u8) = .empty;
    const root_arg = try std.fmt.allocPrint(scratch, "-Mroot={s}", .{runner_path});
    const app_arg = try std.fmt.allocPrint(scratch, "-Mapplication={s}", .{entry_path});
    const abi_arg = try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}", .{abi_path});

    try argv.appendSlice(scratch, &.{ "zig", "test", "--dep", "application", root_arg, "--dep", "zxc_abi" });

    var host_arg: ?[]const u8 = null;

    if (host_module) |hm| {
        const host_file = try std.fmt.allocPrint(scratch, "{s}.zig", .{hm.name});

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = host_file, .data = hm.source });

        const host_path = try std.fs.path.join(scratch, &.{ dir_path, host_file });
        host_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ hm.name, host_path });

        try argv.appendSlice(scratch, &.{ "--dep", hm.name });
    }

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });

        if (host_module) |hm| {
            try argv.appendSlice(scratch, &.{ "--dep", hm.name });
        }

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    try argv.append(scratch, abi_arg);

    if (host_arg) |ha| {
        try argv.append(scratch, ha);
    }

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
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
    errdefer std.debug.print("--- unexpected weaken in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_weaken_") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".cap = 0") == null);
}

fn expectNoWeakenInModulesAndEntry(bundle: *const compiler.zig.ModuleBundle) !void {
    try expectNoWeakenInEntry(bundle);

    for (bundle.modules) |mod| {
        try std.testing.expect(std.mem.indexOf(u8, mod.source, "zx_weaken_") == null);
        try std.testing.expect(std.mem.indexOf(u8, mod.source, ".cap = 0") == null);
    }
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
        .{ .helper = "  const [next, _] = in.filter(x => x > 1)\n  return next.length", .expected = 2123 },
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

test "self-recursive pure read-only callee omits zx_weaken and preserves caller exclusivity" {
    const main_src =
        \\import sumTail from "./sum_tail"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  const total = sumTail({ items: xs, index: 0 })
        \\  const [next, _] = xs.push(99)
        \\  return total + next.length + next[3]
        \\}
    ;
    const sum_tail_src =
        \\export type Input = { items: u64[], index: u64 }
        \\export type Output = u64
        \\
        \\export default function self(in: Input): Output {
        \\  if (in.index >= in.items.length) {
        \\    return 0
        \\  }
        \\  return in.items[in.index] + self({ items: in.items, index: in.index + 1 })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "sum_tail.zx", .source = sum_tail_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 163), out);
        \\}
    );
}

test "mutually-recursive pure read-only callees omit zx_weaken and preserve caller exclusivity" {
    const main_src =
        \\import phaseSum from "./even_sum"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3, 4]
        \\  const total = phaseSum({ items: xs, index: 0, even: true })
        \\  const [next, _] = xs.push(7)
        \\  return total + next.length + next[4]
        \\}
    ;
    const even_sum_src =
        \\import stepTerm from "./odd_sum"
        \\
        \\export type Input = { items: u64[], index: u64, even: bool }
        \\export type Output = u64
        \\
        \\export default function self(in: Input): Output {
        \\  if (in.index >= in.items.length) {
        \\    return 0
        \\  }
        \\  const head = stepTerm({ items: in.items, index: in.index, even: in.even })
        \\  return head + self({ items: in.items, index: in.index + 1, even: !in.even })
        \\}
    ;
    const odd_sum_src =
        \\export type Input = { items: u64[], index: u64, even: bool }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.even ? in.items[in.index] * 2 : in.items[in.index]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "even_sum.zx", .source = even_sum_src },
        .{ .path = "odd_sum.zx", .source = odd_sum_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 26), out);
        \\}
    );
}

test "recursive slice-returning callee preserves original list contents under mutation" {
    const main_src =
        \\import tailView from "./tail_view"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [5, 6, 7]
        \\  const view = tailView({ items: xs, steps: 2 })
        \\  const [rev, _] = xs.reverse()
        \\  return view[0] * 100 + view.length * 10 + rev[0]
        \\}
    ;
    const tail_view_src =
        \\export type Input = { items: u64[], steps: u64 }
        \\export type Output = u64[]
        \\
        \\export default function self(in: Input): Output {
        \\  if (in.steps == 0 || in.items.length == 0) {
        \\    return in.items
        \\  }
        \\  return self({ items: in.items.slice(1, in.items.length), steps: in.steps - 1 })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "tail_view.zx", .source = tail_view_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 717), out);
        \\}
    );
}

test "pure concurrent external functions omit zx_weaken and protect slice aliases" {
    const d_zx_src =
        \\export declare function widenU32(value: u32): u64 concurrent
        \\export declare function bytesEquals(left: u8[], right: u8[]): bool concurrent
        \\export declare function bytesSlice(in: u8[], start: u64, end: u64): u8[] concurrent
    ;
    const zig_host_src =
        \\pub fn widenU32(value: u32) u64 {
        \\    return value;
        \\}
        \\pub fn bytesEquals(left: []const u8, right: []const u8) bool {
        \\    return @import("std").mem.eql(u8, left, right);
        \\}
        \\pub fn bytesSlice(in: []const u8, start: u64, end: u64) []const u8 {
        \\    return in[@intCast(start)..@intCast(end)];
        \\}
    ;
    const read_only_main =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const buf: u8[] = [10, 20]
        \\  const eq = helper({ left: buf, right: [10, 20], n: 3 })
        \\  const [next, _] = buf.push(30)
        \\  return (eq ? 100 : 0) + next.length + (next[2] == 30 ? 30 : 0)
        \\}
    ;
    const helper_src =
        \\import host from "zig:host"
        \\
        \\export type Input = { left: u8[], right: u8[], n: u32 }
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\  const n = host.widenU32(in.n)
        \\  return n == 3 && host.bytesEquals(in.left, in.right)
        \\}
    ;

    try runEmittedModulesWithNativeTest(
        std.testing.allocator,
        &.{
            .{ .path = "main.zx", .source = read_only_main },
            .{ .path = "helper.zx", .source = helper_src },
        },
        &.{.{ .specifier = "zig:host", .path = "host.d.zx", .source = d_zx_src, .module = "host" }},
        .{ .name = "host", .source = zig_host_src },
        expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 133), out);
        \\}
        ,
    );

    const slice_alias_main =
        \\import host from "zig:host"
        \\
        \\export type Input = void
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\  const buf: u8[] = [1, 2, 3, 4]
        \\  const sub = host.bytesSlice(buf, 0, 2)
        \\  const [rev, _] = buf.reverse()
        \\  return sub[0] * 100 + sub[1] * 10 + rev[0]
        \\}
    ;

    try runEmittedModulesWithNativeTest(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = slice_alias_main }},
        &.{.{ .specifier = "zig:host", .path = "host.d.zx", .source = d_zx_src, .module = "host" }},
        .{ .name = "host", .source = zig_host_src },
        null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u8, 124), out);
        \\}
        ,
    );
}

test "read-only borrowed loop field omits zx_weaken and preserves runtime output" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  return loop({ src: xs, i: 0, acc: 0 }, {
        \\    while: st => st.i < st.src.length,
        \\    next: st => {
        \\      st.acc += st.src[st.i]
        \\      st.i += 1
        \\    },
        \\    return: st => st.acc
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 60), out);
        \\}
    );
}

test "borrowed loop field passed to return_only helper inside loop body omits zx_weaken" {
    const main_src =
        \\import readAt from "./read_at"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  return loop({ src: xs, i: 0, acc: 0 }, {
        \\    while: st => st.i < st.src.length,
        \\    next: st => {
        \\      st.acc += readAt({ items: st.src, idx: st.i })
        \\      st.i += 1
        \\    },
        \\    return: st => st.acc
        \\  })
        \\}
    ;
    const read_at_src =
        \\export type Input = { items: u64[], idx: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.items[in.idx] * 2
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "read_at.zx", .source = read_at_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 12), out);
        \\}
    );
}

test "borrowed loop field mutated inside loop body preserves original contents across iterations" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  return loop({ xs, i: 0, acc: 0 }, {
        \\    while: st => st.i < 3,
        \\    next: st => {
        \\      const [rev, _] = st.xs.reverse()
        \\      st.acc += rev[0] * 10 + st.xs[0]
        \\      st.i += 1
        \\    },
        \\    return: st => st.acc
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 93), out);
        \\}
    );
}

test "borrowed loop field aliased into mutable loop field remains distinct under post-loop mutation" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const out1 = loop({ xs: [10, 20, 30], saved: [0], i: 0 }, {
        \\    while: st => st.i < 1,
        \\    next: st => {
        \\      st.saved = st.xs
        \\      st.i += 1
        \\    },
        \\    return: st => ({ xs: st.xs, saved: st.saved })
        \\  })
        \\  const [rev1, _] = out1.xs.reverse()
        \\  const out2 = loop({ xs: [10, 20, 30], saved: [0], i: 0 }, {
        \\    while: st => st.i < 2,
        \\    next: st => {
        \\      st.saved = st.xs
        \\      st.i += 1
        \\    },
        \\    return: st => ({ xs: st.xs, saved: st.saved })
        \\  })
        \\  const [rev2, _] = out2.xs.reverse()
        \\  return (out1.saved[0] * 100 + rev1[0]) * 10000 + out2.saved[0] * 100 + rev2[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 10301030), out);
        \\}
    );
}

test "borrowed loop field mutated inside while condition preserves original contents across iterations" {
    const main_src =
        \\import checkRev from "./check_rev"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  return loop({ xs, i: 0, acc: 0 }, {
        \\    while: st => st.i < 2 && checkRev(st.xs) > 0,
        \\    next: st => {
        \\      st.acc += st.xs[0]
        \\      st.i += 1
        \\    },
        \\    return: st => st.acc
        \\  })
        \\}
    ;
    const check_rev_src =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const [rev, _] = in.reverse()
        \\  return rev[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "check_rev.zx", .source = check_rev_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 20), out);
        \\}
    );
}

test "read-only loop initial field skips zx_weaken and preserves post-loop exclusive mutation" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  const empty: u64[] = []
        \\  const acc = loop({ data: xs, acc: empty, i: 0 }, {
        \\    while: s => s.i < s.data.length,
        \\    next: s => {
        \\      s.acc = s.acc.push(s.data[s.i] + 1)[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\  const [rev, _] = xs.reverse()
        \\  return acc[0] * 100 + acc[2] + rev[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 1161), out);
        \\}
    );
}

test "read-only loop initial field in spread return omits zx_weaken" {
    const main_src =
        \\import updateOwners from "./update"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const orig_ids: u64[] = [2, 4, 6]
        \\  const orig_owners: u64[] = []
        \\  const updated = updateOwners({ ids: orig_ids, owners: orig_owners })
        \\  const [rev, _] = updated.ids.reverse()
        \\  return rev[0] * 100 + updated.owners[0] + updated.owners[2]
        \\}
    ;
    const update_src =
        \\export type Input = {
        \\  ids: u64[],
        \\  owners: u64[]
        \\}
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  const owners = loop({ input: in, owners: empty, index: 0 }, {
        \\    while: s => s.index < s.input.ids.length,
        \\    next: s => {
        \\      s.owners = s.owners.push(s.input.ids[s.index] * 10)[0]
        \\      s.index += 1
        \\    },
        \\    return: s => s.owners
        \\  })
        \\  return {
        \\    ...in,
        \\    owners
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "update.zx", .source = update_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 680), out);
        \\}
    );
}

test "nested read-only inner loop capturing outer accumulator omits zx_weaken" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ acc: empty, step: 1, total: 0 }, {
        \\    while: outer => outer.step <= 3,
        \\    next: outer => {
        \\      outer.acc = outer.acc.push(outer.step * 10)[0]
        \\      const inner_sum = loop({ items: outer.acc, j: 0, sum: 0 }, {
        \\        while: inner => inner.j < inner.items.length,
        \\        next: inner => {
        \\          inner.sum += inner.items[inner.j]
        \\          inner.j += 1
        \\        },
        \\        return: inner => inner.sum
        \\      })
        \\      outer.total += inner_sum
        \\      outer.step += 1
        \\    },
        \\    return: outer => outer.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 100), out);
        \\}
    );
}

test "mutated loop initial field preserves outer post-loop read" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  const count = loop({ xs, n: 1 }, {
        \\    while: s => s.n > 0,
        \\    next: s => {
        \\      const [rev, _] = s.xs.reverse()
        \\      s.xs = rev
        \\      s.n -= 1
        \\    },
        \\    return: s => s.n
        \\  })
        \\  return xs[0] * 100 + xs[2] * 10 + count
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 130), out);
        \\}
    );
}

test "aliased read-only and mutated fields in same loop initial preserve read-only field" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  return loop({ b: xs, a: xs, n: 1, acc: 0 }, {
        \\    while: s => s.n > 0,
        \\    next: s => {
        \\      const [rev, _] = s.b.reverse()
        \\      s.b = rev
        \\      s.acc += s.b[0] * 10 + s.a[0]
        \\      s.n -= 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 31), out);
        \\}
    );
}

test "loop returning read-only initial field preserves result under post-loop mutation" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [1, 2, 3]
        \\  const out = loop({ xs, n: 1 }, {
        \\    while: s => s.n > 0,
        \\    next: s => {
        \\      s.n -= 1
        \\    },
        \\    return: s => s.xs
        \\  })
        \\  const [rev, _] = xs.reverse()
        \\  return out[0] * 100 + out[2] * 10 + rev[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 133), out);
        \\}
    );
}

test "partial output projection of spread-returning callee omits zx_weaken on unused fields" {
    const main_src =
        \\import updateA from "./update_a"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [1, 2]
        \\  const b: u64[] = [10, 20, 30]
        \\  const res = updateA({ a, b })
        \\  const [rev, _] = b.reverse()
        \\  return res.a[0] * 100 + rev[0]
        \\}
    ;
    const update_a_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\  const [next_a, _] = in.a.push(9)
        \\  return {
        \\    ...in,
        \\    a: next_a
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "update_a.zx", .source = update_a_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 130), out);
        \\}
    );
}

test "partial output projection inside spread return omits zx_weaken across caller and callee" {
    const main_src =
        \\import wrapStep from "./wrap_step"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [1, 2]
        \\  const b: u64[] = [10, 20, 30]
        \\  const out = wrapStep({ a, b })
        \\  const [rev, _] = out.b.reverse()
        \\  return out.a[2] * 100 + rev[0]
        \\}
    ;
    const wrap_step_src =
        \\import step from "./step"
        \\
        \\export type State = { a: u64[], b: u64[] }
        \\export type Input = State
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\  const stepped = step({ state: in, extra: 7 })
        \\  return {
        \\    ...in,
        \\    a: stepped.state.a
        \\  }
        \\}
    ;
    const step_src =
        \\export type State = { a: u64[], b: u64[] }
        \\export type Input = { state: State, extra: u64 }
        \\export type Output = { state: State, id: u64 }
        \\
        \\export default function (in: Input): Output {
        \\  const [next_a, _] = in.state.a.push(in.extra)
        \\  return {
        \\    state: {
        \\      ...in.state,
        \\      a: next_a
        \\    },
        \\    id: in.extra
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "wrap_step.zx", .source = wrap_step_src },
        .{ .path = "step.zx", .source = step_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 730), out);
        \\}
    );
}

test "live projected output field preserves original list under post-call mutation" {
    const main_src =
        \\import updateA from "./update_a"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [1, 2]
        \\  const b: u64[] = [10, 20, 30]
        \\  const res = updateA({ a, b })
        \\  const [rev, _] = b.reverse()
        \\  return res.b[0] * 100 + rev[0]
        \\}
    ;
    const update_a_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\  const [next_a, _] = in.a.push(9)
        \\  return {
        \\    ...in,
        \\    a: next_a
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "update_a.zx", .source = update_a_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 1030), out);
        \\}
    );
}

test "out_held tracks swapped fields across spread-like returns under mutation" {
    const main_src =
        \\import swap from "./swap"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const a: u64[] = [1, 2]
        \\  const b: u64[] = [10, 20, 30]
        \\  const res = swap({ a, b })
        \\  const [rev, _] = b.reverse()
        \\  return res.a[0] * 100 + rev[0]
        \\}
    ;
    const swap_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = Input
        \\
        \\export default function (in: Input): Output {
        \\  return {
        \\    a: in.b,
        \\    b: in.a
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "swap.zx", .source = swap_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 1030), out);
        \\}
    );
}

test "text_held guard protects 0-slot string views derived from input slice" {
    const d_zx_src =
        \\export declare function asText(in: u8[]): string concurrent
    ;
    const zig_host_src =
        \\pub fn asText(in: []const u8) []const u8 {
        \\    return in;
        \\}
    ;
    const main_src =
        \\import tag from "./tag"
        \\
        \\export type Input = void
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\  const a: u8[] = [1, 2]
        \\  const b: u8[] = [65, 66, 67]
        \\  const res = tag({ a, b })
        \\  const [rev, _] = b.reverse()
        \\  return (res.label == "ABC" ? 100 : 0) + rev[0]
        \\}
    ;
    const tag_src =
        \\import host from "zig:host"
        \\
        \\export type Input = { a: u8[], b: u8[] }
        \\export type Output = { a: u8[], label: string }
        \\
        \\export default function (in: Input): Output {
        \\  return {
        \\    a: in.a,
        \\    label: host.asText(in.b)
        \\  }
        \\}
    ;

    try runEmittedModulesWithNativeTest(
        std.testing.allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "tag.zx", .source = tag_src },
        },
        &.{.{ .specifier = "zig:host", .path = "host.d.zx", .source = d_zx_src, .module = "host" }},
        .{ .name = "host", .source = zig_host_src },
        null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u8, 167), out);
        \\}
        ,
    );
}

test "same-call aliased fields protect observed field when peer field mutates" {
    const main_src =
        \\import mutatePeer from "./mutate_peer"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  return mutatePeer({ b: xs, a: xs })
        \\}
    ;
    const mutate_peer_src =
        \\export type Input = { b: u64[], a: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const [rev, _] = in.b.reverse()
        \\  return in.a[0] * 100 + rev[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "mutate_peer.zx", .source = mutate_peer_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 1030), out);
        \\}
    );
}

test "csr out_held preserves call-site exclusivity for 50-slot (>2048) structs" {
    const types_src =
        \\export type Ten = {
        \\  f0: u64[],
        \\  f1: u64[],
        \\  f2: u64[],
        \\  f3: u64[],
        \\  f4: u64[],
        \\  f5: u64[],
        \\  f6: u64[],
        \\  f7: u64[],
        \\  f8: u64[],
        \\  f9: u64[]
        \\}
        \\export type Fifty = {
        \\  g0: Ten,
        \\  g1: Ten,
        \\  g2: Ten,
        \\  g3: Ten,
        \\  g4: Ten
        \\}
        \\
        \\export type Input = void
        \\export type Output = Fifty
        \\
        \\export default function (in: Input): Output {
        \\  return {
        \\    g0: { f0: [], f1: [], f2: [], f3: [], f4: [], f5: [], f6: [], f7: [], f8: [], f9: [] },
        \\    g1: { f0: [], f1: [], f2: [], f3: [], f4: [], f5: [], f6: [], f7: [], f8: [], f9: [] },
        \\    g2: { f0: [], f1: [], f2: [], f3: [], f4: [], f5: [], f6: [], f7: [], f8: [], f9: [] },
        \\    g3: { f0: [], f1: [], f2: [], f3: [], f4: [], f5: [], f6: [], f7: [], f8: [], f9: [] },
        \\    g4: { f0: [], f1: [], f2: [], f3: [], f4: [], f5: [], f6: [], f7: [], f8: [], f9: [] }
        \\  }
        \\}
    ;
    const helper_src =
        \\import type { Fifty } from "./types"
        \\
        \\export type Input = Fifty
        \\export type Output = Fifty
        \\
        \\export default function (in: Input): Output {
        \\  const [next_f0, _] = in.g0.f0.push(7)
        \\  return {
        \\    ...in,
        \\    g0: {
        \\      ...in.g0,
        \\      f0: next_f0
        \\    }
        \\  }
        \\}
    ;
    const main_src =
        \\import emptyFifty from "./types"
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const seed = emptyFifty(in)
        \\  const head: u64[] = [1]
        \\  const tail: u64[] = [20]
        \\  const s = {
        \\    ...seed,
        \\    g0: { ...seed.g0, f0: head },
        \\    g4: { ...seed.g4, f9: tail }
        \\  }
        \\  const res = helper(s)
        \\  const [updated, _] = tail.push(30)
        \\  return res.g0.f0[res.g0.f0.length - 1] * 100 + updated[updated.length - 1]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "types.zx", .source = types_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 730), out);
        \\}
    );
}

test "dead overwritten spread field omits weaken and cap zero" {
    const types_src =
        \\export type State = {
        \\  a: u64[],
        \\  b: u64[]
        \\}
        \\export type Input = void
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\  return { a: [], b: [] }
        \\}
    ;
    const replace_src =
        \\import type { State } from "./types"
        \\
        \\export type Input = { state: State, next: u64[] }
        \\export type Output = State
        \\
        \\export default function (in: Input): Output {
        \\  return { ...in.state, a: in.next }
        \\}
    ;
    const main_src =
        \\import replaceA from "./replace"
        \\import type { State } from "./types"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s: State = { a: [1, 2], b: [10, 20] }
        \\  const [next_a, _] = s.a.reverse()
        \\  const res = replaceA({ state: s, next: next_a })
        \\  return res.a[0] * 100 + res.b[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "types.zx", .source = types_src },
        .{ .path = "replace.zx", .source = replace_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 210), out);
        \\}
    );
}

test "read-only helper ignores unread field and omits weaken" {
    const inspect_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.b[0]
        \\}
    ;
    const main_src =
        \\import inspectB from "./inspect"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2], b: [10, 20] }
        \\  const [next_a, _] = s.a.reverse()
        \\  return next_a[0] * 100 + inspectB(s)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 210), out);
        \\}
    );
}

test "spread helper that also reads overwritten field still preserves caller snapshot" {
    const helper_src =
        \\export type State = { a: u64[], b: u64[] }
        \\export type Input = { state: State, next: u64[] }
        \\export type Output = { state: State, sum: u64 }
        \\
        \\export default function (in: Input): Output {
        \\  const first = in.state.a[0]
        \\  const updated = { ...in.state, a: in.next }
        \\  return { state: updated, sum: first + updated.a[0] }
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2], b: [10] }
        \\  const [rev, _] = s.a.reverse()
        \\  const res = helper({ state: s, next: rev })
        \\  return res.sum
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 3), out);
        \\}
    );
}

test "transitive read through sub-callee in spread helper preserves caller snapshot" {
    const leaf_src =
        \\export type Input = { a: u64[], b: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.a[0]
        \\}
    ;
    const outer_src =
        \\import leaf from "./leaf"
        \\
        \\export type State = { a: u64[], b: u64[] }
        \\export type Input = { state: State, next: u64[] }
        \\export type Output = { state: State, sum: u64 }
        \\
        \\export default function (in: Input): Output {
        \\  const first = leaf(in.state)
        \\  const updated = { ...in.state, a: in.next }
        \\  return { state: updated, sum: first + updated.a[0] }
        \\}
    ;
    const main_src =
        \\import outer from "./outer"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const s = { a: [1, 2], b: [10] }
        \\  const [rev, _] = s.a.reverse()
        \\  const res = outer({ state: s, next: rev })
        \\  return res.sum
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "leaf.zx", .source = leaf_src },
        .{ .path = "outer.zx", .source = outer_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 3), out);
        \\}
    );
}

test "binary slice equality read protects caller field across earlier mutation" {
    const d_zx_src =
        \\export declare function asText(in: u8[]): string concurrent
    ;
    const zig_host_src =
        \\pub fn asText(in: []const u8) []const u8 {
        \\    return in;
        \\}
    ;
    const eq_src =
        \\export type Input = { a: string, expected: string }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.a == in.expected ? 1 : 0
        \\}
    ;
    const main_src =
        \\import host from "zig:host"
        \\import eqHelper from "./eq"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const buf: u8[] = [65, 66]
        \\  const s = { a: host.asText(buf), expected: "AB" }
        \\  const [rev, _] = buf.reverse()
        \\  return (rev[0] == 66 ? 20 : 0) + eqHelper(s)
        \\}
    ;

    try runEmittedModulesWithNativeTest(
        std.testing.allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "eq.zx", .source = eq_src },
        },
        &.{.{ .specifier = "zig:host", .path = "host.d.zx", .source = d_zx_src, .module = "host" }},
        .{ .name = "host", .source = zig_host_src },
        null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 21), out);
        \\}
        ,
    );
}

test "borrow_uses across disjoint if branches does not weaken" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const branch_src =
        \\import view from "./view"
        \\
        \\export type Input = bool
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  if (in) {
        \\    const v = view(box)
        \\    return v[0]
        \\  } else {
        \\    const [r, _] = box.a.reverse()
        \\    return r[0]
        \\  }
        \\}
    ;
    const main_src =
        \\import runBranch from "./branch"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return runBranch(false) * 100 + runBranch(true)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "branch.zx", .source = branch_src },
        .{ .path = "view.zx", .source = view_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "borrow_uses inside early-return block before later mutation does not weaken" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const branch_src =
        \\import view from "./view"
        \\
        \\export type Input = bool
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  if (in) {
        \\    const v = view(box)
        \\    return v[0]
        \\  }
        \\  const [r, _] = box.a.reverse()
        \\  return r[0]
        \\}
    ;
    const main_src =
        \\import runBranch from "./branch"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return runBranch(false) * 100 + runBranch(true)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "branch.zx", .source = branch_src },
        .{ .path = "view.zx", .source = view_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "pre-branch borrow read inside early-return branch preserves soundness" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const branch_src =
        \\import view from "./view"
        \\
        \\export type Input = bool
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  const v = view(box)
        \\  if (in) {
        \\    return v[0]
        \\  }
        \\  const [r, _] = box.a.reverse()
        \\  return r[0]
        \\}
    ;
    const main_src =
        \\import runBranch from "./branch"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return runBranch(false) * 100 + runBranch(true)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "branch.zx", .source = branch_src },
        .{ .path = "view.zx", .source = view_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "outer borrow read in one branch and mutation in else branch preserves soundness" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const branch_src =
        \\import view from "./view"
        \\
        \\export type Input = bool
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  const v = view(box)
        \\  if (in) {
        \\    return v[0]
        \\  } else {
        \\    const [r, _] = box.a.reverse()
        \\    return r[0]
        \\  }
        \\}
    ;
    const main_src =
        \\import runBranch from "./branch"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return runBranch(false) * 100 + runBranch(true)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "branch.zx", .source = branch_src },
        .{ .path = "view.zx", .source = view_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "same-arm borrow read after mutation preserves soundness" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const main_src =
        \\import view from "./view"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  const v = view(box)
        \\  const [r, _] = box.a.reverse()
        \\  return r[0] * 100 + v[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "view.zx", .source = view_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "borrow-view call with purely observed result skips argument weaken" {
    const view_src =
        \\export type Input = { a: u64[], tag: u64 }
        \\export type Output = { a: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\  return { a: in.a }
        \\}
    ;
    const inspect_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in.a[0] + in.a[1]
        \\}
    ;
    const main_src =
        \\import view from "./view"
        \\import inspect from "./inspect"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2], tag: 9 }
        \\  const v = view(box)
        \\  const n = inspect(v)
        \\  const [r, _] = box.a.reverse()
        \\  return r[0] * 100 + n
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "view.zx", .source = view_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 203), out);
        \\}
    );
}

test "chained borrow-view calls with purely observed final result skip argument weaken" {
    const view1_src =
        \\export type Input = { a: u64[], tag: u64 }
        \\export type Output = { a: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\  return { a: in.a }
        \\}
    ;
    const view2_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const inspect_src =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return in[0] + in[1]
        \\}
    ;
    const main_src =
        \\import view1 from "./view1"
        \\import view2 from "./view2"
        \\import inspect from "./inspect"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2], tag: 7 }
        \\  const v1 = view1(box)
        \\  const v2 = view2(v1)
        \\  const n = inspect(v2)
        \\  const [r, _] = box.a.reverse()
        \\  return r[0] * 100 + n
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "view1.zx", .source = view1_src },
        .{ .path = "view2.zx", .source = view2_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 203), out);
        \\}
    );
}

test "borrow-view call whose result is mutated downstream still protects source" {
    const view_src =
        \\export type Input = { a: u64[] }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  return in.a
        \\}
    ;
    const main_src =
        \\import view from "./view"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const box = { a: [1, 2] }
        \\  const v = view(box)
        \\  const [rv, _] = v.reverse()
        \\  return rv[0] * 100 + box.a[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "view.zx", .source = view_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 201), out);
        \\}
    );
}

test "last-use omit projection detaches non-omitted fields without weaken" {
    const step_src =
        \\export type Input = {
        \\  keep: u64[],
        \\  drop: u64[]
        \\}
        \\export type Output = {
        \\  keep: u64[],
        \\  drop: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const [next, _] = in.drop.push(30)
        \\  return {
        \\    ...in.omit("drop"),
        \\    drop: next
        \\  }
        \\}
    ;
    const main_src =
        \\import step from "./step"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const out = step({
        \\    keep: [10, 20],
        \\    drop: [1, 2]
        \\  })
        \\  const [rev, _] = out.keep.reverse()
        \\  return rev[0] * 10 + out.drop.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "step.zx", .source = step_src },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 203), out);
        \\}
    );
}

fn checkNonStoreIterationScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- missing iteration scratch in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".Arena).init(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".reset(.retain_capacity)") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zxc_context") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_scratch_arena") == null);
}

fn checkNonStoreTemplateScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    try checkNonStoreIterationScratch(bundle);

    errdefer std.debug.print("--- missing template iteration scratch in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "concat(zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "allocPrint(zx_iteration_allocator,") != null);
}

fn checkNonStoreListScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    try checkNonStoreIterationScratch(bundle);

    errdefer std.debug.print("--- missing list iteration scratch in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "(zx_iteration_allocator).dupe(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "(allocator).dupe(") == null);
}

fn checkEscapingTemplateAndListSplit(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- unexpected template/list escape split in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".Arena).init(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".reset(.retain_capacity)") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "concat(zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "concat(allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "(zx_iteration_allocator).dupe(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "(allocator).dupe(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zxc_context") == null);
}

fn checkEscapingAndScratchSplit(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- unexpected escape placement in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".Arena).init(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".reset(.retain_capacity)") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "callValue(allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "callValue(zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zxc_context") == null);
}

test "non-store loop scratch arena reuses O(1) memory across 200 non-escaping calls" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 128,
        \\    next: s => {
        \\      s.items = s.items.push(in + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const main_src =
        \\import makeTemp from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const tmp = makeTemp(s.i)
        \\      s.total += tmp.length + tmp[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkNonStoreIterationScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    alloc_count: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        self.alloc_count += 1;
        \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime O(1) iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 45500), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try std.testing.expect(counting.peak_live_bytes <= 32 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 32 * 1024);
        \\}
    );
}

test "non-store loop ZxArena does not leak chunks into bump parent arena" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 128,
        \\    next: s => {
        \\      s.items = s.items.push(in + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const main_src =
        \\import makeTemp from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const tmp = makeTemp(s.i)
        \\      s.total += tmp.length + tmp[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkNonStoreIterationScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime zero bump-parent leak" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var outer = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer outer.deinit();
        \\    const out = try entry.callRawValue(outer.allocator());
        \\    try std.testing.expectEqual(@as(u64, 45500), out);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "non-store loop scratch arena reuses O(1) memory across 200 non-escaping mapped-helper calls" {
    const map_shift_src =
        \\export type Input = {
        \\  base: u64[],
        \\  delta: u64
        \\}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const [mapped, _] = in.base.map(x => x + in.delta)
        \\  return mapped
        \\}
    ;
    const main_src =
        \\import mapShift from "./map_shift"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  const base = loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 128,
        \\    next: s => {
        \\      s.items = s.items.push(s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\  return loop({ base, i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const mapped = mapShift({ base: s.base, delta: s.i })
        \\      s.total += mapped[0] + mapped[127] + mapped.length
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "map_shift.zx", .source = map_shift_src },
    }, checkNonStoreIterationScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime O(1) map iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 90800), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 32 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 32 * 1024);
        \\}
    );
}

test "loop scratch arena keeps escaping call result in durable allocator" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 128,
        \\    next: s => {
        \\      s.items = s.items.push(in + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const main_src =
        \\import makeTemp from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ i: 0, total: 0, saved: empty }, {
        \\    while: s => s.i < 50,
        \\    next: s => {
        \\      if (s.i == 10) {
        \\        s.saved = makeTemp(1000)
        \\      } else {
        \\        const tmp = makeTemp(s.i)
        \\        s.total += tmp[0]
        \\      }
        \\      s.i += 1
        \\    },
        \\    return: s => s.saved[0] + s.saved[127] + s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkEscapingAndScratchSplit,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 3342), out);
        \\}
    );
}

test "nested loops suspend outer scratch arena so outer temporaries survive inner resets" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 128,
        \\    next: s => {
        \\      s.items = s.items.push(in + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const main_src =
        \\import makeTemp from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: outer => outer.i < 10,
        \\    next: outer => {
        \\      const outer_tmp = makeTemp(outer.i * 100)
        \\      const inner_sum = loop({ j: 0, sum: 0 }, {
        \\        while: inner => inner.j < 20,
        \\        next: inner => {
        \\          const inner_tmp = makeTemp(inner.j)
        \\          inner.sum += inner_tmp[0]
        \\          inner.j += 1
        \\        },
        \\        return: inner => inner.sum
        \\      })
        \\      outer.total += outer_tmp[0] + outer_tmp[127] + inner_sum
        \\      outer.i += 1
        \\    },
        \\    return: outer => outer.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkEscapingAndScratchSplit,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 12170), out);
        \\}
    );
}

test "non-store loop scratch arena reuses O(1) memory for non-escaping template strings" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const f: f64 = s.i == 0 ? 1.5 : 2.5
        \\      const text = `item-${s.i}-${f}`
        \\      s.total += text.length
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNonStoreTemplateScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime O(1) template iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 2290), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "non-store loop scratch arena reuses O(1) memory for non-escaping dynamic list literals" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 1000,
        \\    next: s => {
        \\      const xs: u64[] = [s.i, s.i + 1, s.i + 2, s.i + 3, s.i + 4, s.i + 5, s.i + 6, s.i + 7]
        \\      s.total += xs[0] + xs[7]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNonStoreListScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime O(1) list literal iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 1006000), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "scratch dynamic list literal passed to mutating callee does not free scratch memory on durable allocator" {
    const grow_sum_src =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const [grown, _] = in.push(99)
        \\  return grown[0] + grown[1] + grown[2] + grown.length
        \\}
    ;
    const main_src =
        \\import growSum from "./grow_sum"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const xs: u64[] = [s.i, s.i + 1]
        \\      s.total += growSum(xs)
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "grow_sum.zx", .source = grow_sum_src },
    }, checkNonStoreListScratch,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 60400), out);
        \\}
    );
}

test "loop scratch arena keeps escaping template and list literal in durable allocator" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_list: u64[] = []
        \\  return loop({ i: 0, total: 0, saved_text: "", saved_list: empty_list }, {
        \\    while: s => s.i < 50,
        \\    next: s => {
        \\      if (s.i == 10) {
        \\        const f: f64 = 1.5
        \\        s.saved_text = `keep-${s.i}-${f}`
        \\        s.saved_list = [s.i, s.i + 100, s.i + 200]
        \\      } else {
        \\        const f: f64 = 2.5
        \\        const tmp_text = `drop-${s.i}-${f}`
        \\        const tmp_list: u64[] = [s.i, s.i + 1]
        \\        s.total += tmp_text.length + tmp_list[0] + tmp_list[1]
        \\      }
        \\      s.i += 1
        \\    },
        \\    return: s => s.saved_text.length + s.saved_list[0] + s.saved_list[1] + s.saved_list[2] + s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkEscapingTemplateAndListSplit,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 3349), out);
        \\}
    );
}

fn checkCopyScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    try checkNonStoreIterationScratch(bundle);

    errdefer std.debug.print("--- missing copy iteration scratch in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
}

fn checkEscapingCopySplit(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- unexpected copy escape split in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ", allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ", zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ", true)") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ", false)") != null);
}

test "explicit copy(list) yields independent snapshot without zx_weaken" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [10, 20, 30]
        \\  const snap = copy(xs)
        \\  const [orig_next, _] = xs.push(40)
        \\  const [snap_next, _] = snap.reverse()
        \\  return orig_next.length * 1000 + orig_next[3] * 10 + snap_next[0]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 4430), out);
        \\}
    );
}

test "explicit copy(expr) deep-copies nested struct, tuple, map, set, union, optional, string, and scalar" {
    const types_src =
        \\export enum Tag {
        \\  Empty,
        \\  Box(u64[])
        \\}
        \\
        \\export type Bundle = {
        \\  pair: [u64[], string],
        \\  map: Map<string, u64[]>,
        \\  set: Set<string>,
        \\  tag: Tag,
        \\  opt?: u64[],
        \\  count: u64
        \\}
    ;
    const main_src =
        \\import { Tag } from "./types"
        \\
        \\import type { Bundle, Tag as TagType } from "./types"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const base_nums: u64[] = [1, 2]
        \\  const m0: Map<string, u64[]> = Map.empty()
        \\  const [m1, _] = m0.set("k", [7, 8])
        \\  const s0: Set<string> = Set.empty()
        \\  const [s1, _] = s0.add("alpha")
        \\  const label = `hi-${base_nums.length}`
        \\  const src: Bundle = {
        \\    pair: [base_nums, label],
        \\    map: m1,
        \\    set: s1,
        \\    tag: Tag.Box([9, 10]),
        \\    opt: [5, 6],
        \\    count: copy(42)
        \\  }
        \\  const cloned = copy(src)
        \\  const [orig_nums, _] = src.pair[0].push(99)
        \\  const [m2, _] = src.map.set("k", [100])
        \\  const [s2, _] = src.set.delete("alpha")
        \\  const opt_val = cloned.opt ?? [0]
        \\  const map_vals = cloned.map.get("k") ?? [0]
        \\  const tag_val = match cloned.tag {
        \\    Tag.Empty => 0,
        \\    Tag.Box(vs) => vs[0]
        \\  }
        \\  return (
        \\    cloned.pair[0][0] * 100000 +
        \\    map_vals[0] * 10000 +
        \\    (cloned.set.has("alpha") ? 1000 : 0) +
        \\    tag_val * 100 +
        \\    opt_val[0] * 10 +
        \\    cloned.count +
        \\    (orig_nums.length == 3 && (m2.get("k") ?? [0])[0] == 100 && !s2.has("alpha") && cloned.pair[1] == "hi-2" ? 1 : 0)
        \\  )
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = types_src },
        .{ .path = "main.zx", .source = main_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 171993), out);
        \\}
    );
}

test "non-escaping copy(list) in loop routes to ZxArena with O(1) memory reuse" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [3, 4, 5, 6]
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 2000,
        \\    next: s => {
        \\      const tmp = copy(xs)
        \\      s.total += tmp[0] + tmp[3]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkCopyScratch,
        \\const std = @import("std");
        \\const CountingAllocator = struct {
        \\    child: std.mem.Allocator,
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\    total_alloc_bytes: usize = 0,
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
        \\    }
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        \\        self.live_bytes += len;
        \\        self.total_alloc_bytes += len;
        \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        return ptr;
        \\    }
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const delta = new_len - buf.len;
        \\            self.live_bytes += delta;
        \\            self.total_alloc_bytes += delta;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else {
        \\            self.live_bytes -= buf.len - new_len;
        \\        }
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\test "runtime O(1) copy(list) iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 18000), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "escaping copy(list) uses durable allocator with writable=true while non-escaping copy uses scratch with writable=false" {
    const grow_sum_src =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const [grown, _] = in.push(99)
        \\  return grown[3] + grown.length
        \\}
    ;
    const main_src =
        \\import growSum from "./grow_sum"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [7, 8, 9]
        \\  const empty: u64[] = []
        \\  const res = loop({ i: 0, total: 0, saved: empty }, {
        \\    while: s => s.i < 10,
        \\    next: s => {
        \\      if (s.i == 5) {
        \\        s.saved = copy(xs)
        \\      } else {
        \\        const tmp = copy(xs)
        \\        s.total += growSum(tmp)
        \\      }
        \\      s.i += 1
        \\    },
        \\    return: s => ({ saved: s.saved, total: s.total })
        \\  })
        \\  const [saved_pushed, _] = res.saved.push(99)
        \\  return saved_pushed[3] * 1000 + res.total
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "grow_sum.zx", .source = grow_sum_src },
        .{ .path = "main.zx", .source = main_src },
    }, checkEscapingCopySplit,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 99927), out);
        \\}
    );
}

test "copy identifier can be shadowed by variables and fields and checks arity" {
    const helper_src =
        \\export type Input = { copy: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const copy = in.copy + 10
        \\  return copy
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return helper({ copy: 5 })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 15), out);
        \\}
    );

    const empty_args_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs = copy()
        \\  return 0
        \\}
    ;
    var empty_res = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = empty_args_src },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer empty_res.deinit();

    try std.testing.expect(empty_res.value == .diagnostic);
    try std.testing.expectEqualStrings("copy expects exactly one argument", empty_res.value.diagnostic.message);

    const two_args_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs = copy([1], [2])
        \\  return 0
        \\}
    ;
    var two_res = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = two_args_src },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer two_res.deinit();

    try std.testing.expect(two_res.value == .diagnostic);
    try std.testing.expectEqualStrings("copy expects exactly one argument", two_res.value.diagnostic.message);
}

fn collectOwnershipConflictsForEntry(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    entry: []const u8,
) ![]compiler.loop_copy.Warning {
    var analysis = try compiler.project.analyze(allocator, sources, .{
        .entry = entry,
        .root_dir = "/project",
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (analysis.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    return compiler.loop_copy.analyzeOwnershipConflicts(allocator, allocator, analysis.value.ir, exported.items);
}

fn formatOwnershipConflictText(
    allocator: std.mem.Allocator,
    path: []const u8,
    src_text: []const u8,
    conflicts: []const compiler.loop_copy.Warning,
) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(allocator);

    errdefer aw.deinit();

    for (conflicts) |c| {
        try compiler.loop_copy.formatConflict(&aw.writer, path, src_text, c);
    }

    return aw.toOwnedSlice();
}

test "ownership conflicts detect straight-line subsequent live reference with exact line" {
    const allocator = std.testing.allocator;

    const src_text =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const b = a.push(3)[0]
        \\    return a[0] + b[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = src_text },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 1), conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Kind.list_push, conflicts[0].kind);
    try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, conflicts[0].reason);
    try std.testing.expect(!conflicts[0].in_loop);
    try std.testing.expectEqualStrings("a", conflicts[0].alias_name.?);

    const formatted = try formatOwnershipConflictText(allocator, "main.zx", src_text, conflicts);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "error[ownership-conflict]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "still live at line 7") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "copy(a)") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "<State>") == null);
}

test "ownership conflicts detect aliased binding across straight-line reverse" {
    const allocator = std.testing.allocator;

    const dep_src =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    ;
    const main_src =
        \\import dependency from "./dependency"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const view = dependency(a)
        \\    const [next, _] = a.reverse()
        \\    return view[0] + next[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "dependency.zx", .source = dep_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 1), conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Kind.list_reverse, conflicts[0].kind);
    try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, conflicts[0].reason);
    try std.testing.expectEqualStrings("view", conflicts[0].alias_name.?);

    const formatted = try formatOwnershipConflictText(allocator, "main.zx", main_src, conflicts);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "still live at line 10") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "'view'") != null);
}

test "explicit copy(expr) clears straight-line ownership conflict" {
    const allocator = std.testing.allocator;

    const src_text =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const b = copy(a).push(3)[0]
        \\    return a[0] + b[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = src_text },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "ownership conflicts detect mutating callee argument and explicit copy clears it" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.push(1)[0]
        \\}
    ;
    const conflict_main =
        \\import appendOne from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const b = appendOne(a)
        \\    return a[0] + b[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = conflict_main },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var found_call = false;

    for (conflicts) |c| {
        if (c.kind == .mutating_call) {
            found_call = true;

            try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, c.reason);
            try std.testing.expectEqualStrings("a", c.target_name);
            try std.testing.expectEqualStrings("a", c.alias_name.?);
        }
    }

    try std.testing.expect(found_call);

    const resolved_main =
        \\import appendOne from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const b = appendOne(copy(a))
        \\    return a[0] + b[0]
        \\}
    ;

    const resolved = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = resolved_main },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, resolved);

    for (resolved) |c| {
        try std.testing.expect(c.kind != .mutating_call);
    }
}

test "ownership conflicts detect ZX loop outer capture and explicit copy clears it" {
    const allocator = std.testing.allocator;

    const conflict_src =
        \\export type Input = { n: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [1, 2]
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const grown = base.push(s.i)[0]
        \\            s.acc += grown.length
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = conflict_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expect(conflicts.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Kind.list_push, conflicts[0].kind);
    try std.testing.expectEqual(compiler.loop_copy.Reason.loop_capture, conflicts[0].reason);
    try std.testing.expect(conflicts[0].in_loop);
    try std.testing.expectEqualStrings("base", conflicts[0].target_name);

    const resolved_src =
        \\export type Input = { n: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [1, 2]
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const grown = copy(base).push(s.i)[0]
        \\            s.acc += grown.length
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const resolved = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = resolved_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, resolved);

    try std.testing.expectEqual(@as(usize, 0), resolved.len);
}

test "ownership conflicts detect ZX loop aliased state field" {
    const allocator = std.testing.allocator;

    const src_text =
        \\export type Input = { n: u64, items: u64[] }
        \\export type Output = { items: u64[], snap: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, items: in.items.push(1)[0], snap: in.items }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const snap = s.items
        \\            s.items = s.items.push(s.i)[0]
        \\            s.snap = snap
        \\            s.i += 1
        \\        },
        \\        return: s => ({ items: s.items, snap: s.snap })
        \\    })
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = src_text },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var found_loop_snap = false;

    for (conflicts) |c| {
        if (c.in_loop and c.kind == .list_push and c.alias_name != null and std.mem.eql(u8, c.alias_name.?, "snap")) {
            found_loop_snap = true;
        }
    }

    try std.testing.expect(found_loop_snap);
}

test "ownership conflicts detect aliased mutation inside RX Loop" {
    const allocator = std.testing.allocator;
    const rx = @import("rx");
    const rx_analysis = @import("rx_analysis");

    const step_src =
        \\export type Input = {
        \\    i: u64,
        \\    n: u64,
        \\    items: u64[],
        \\    snap: u64[]
        \\}
        \\
        \\export type Output = {
        \\    i: u64,
        \\    n: u64,
        \\    items: u64[],
        \\    snap: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const snap = in.items
        \\    const items = in.items.push(in.i)[0]
        \\
        \\    return {
        \\        i: in.i + 1,
        \\        n: in.n,
        \\        items,
        \\        snap
        \\    }
        \\}
    ;
    const main_rx =
        \\<Module>
        \\    <Type from="step" as="Step" />
        \\
        \\    <Args in={Step.Input} out={Step.Output} />
        \\
        \\    <Loop on={$in.i < $in.n}>
        \\        <Call fn="step" in={$in} />
        \\    </Loop>
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    var parsed = try rx.parseXml(allocator, main_rx);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = &.{.{ .path = "step.zx", .source = step_src }},
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, allocator, inferred.value.contract.program, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expect(conflicts.len >= 1);

    var saw_snap = false;

    for (conflicts) |c| {
        if (c.alias_name != null and std.mem.eql(u8, c.alias_name.?, "snap")) {
            saw_snap = true;
        }
    }

    try std.testing.expect(saw_snap);
}

fn checkZxStructMembers(src: []const u8, expect_pub_zx: bool) !void {
    const header = if (expect_pub_zx) "pub const zx = struct {" else "const zx = struct {";

    try std.testing.expect(std.mem.indexOf(u8, src, header) != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub fn Slice(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub fn convert(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub inline fn reserve(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub fn copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "fn copySlice(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "fn convertFields(") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub fn copySlice(") == null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub fn convertFields(") == null);

    for ([_][]const u8{ "ZxSlice", "ZxMap", "ZxSet", "ZxArena", "zxCopy", "zxConvert", "zxReserve", "zxAllocate", "zxRenew" }) |legacy| {
        try std.testing.expect(std.mem.indexOf(u8, src, legacy) == null);
    }
}

fn checkSingleModuleZxNamespace(bundle: *const compiler.zig.ModuleBundle) !void {
    try checkZxStructMembers(bundle.types, true);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".reserve(") != null);
}

test "single-module local const zx and field zx coexist with zx runtime namespace" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const zx: u64[] = [1, 2, 3]
        \\    const snap = copy(zx)
        \\    const next = zx.push(4)[0]
        \\    const box = { zx: snap.length + next.length }
        \\
        \\    return box.zx + snap[0] + next[3]
        \\}
    ;

    var single = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = main_src }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer single.deinit();

    try std.testing.expect(single.value == .ir);

    const emitted = try compiler.zig.emit(std.testing.allocator, single.value.ir);

    defer std.testing.allocator.free(emitted);

    try checkZxStructMembers(emitted, false);

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkSingleModuleZxNamespace,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 12), out);
        \\}
    );
}

test "chained 6-step ternary list push keeps zero ownership conflicts without fork-arm eviction" {
    const allocator = std.testing.allocator;

    const main_src =
        \\export type Input = { c1: bool, c2: bool, c3: bool, c4: bool, c5: bool, c6: bool }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const s0: u64[] = []
        \\    const s1 = in.c1 ? s0.push(1)[0] : s0
        \\    const s2 = in.c2 ? s1.push(2)[0] : s1
        \\    const s3 = in.c3 ? s2.push(3)[0] : s2
        \\    const s4 = in.c4 ? s3.push(4)[0] : s3
        \\    const s5 = in.c5 ? s4.push(5)[0] : s4
        \\    return in.c6 ? s5.push(6)[0] : s5
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{.{ .path = "main.zx", .source = main_src }}, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "mutating call conflict blames exact written object slot rather than first aggregate field" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = { readonly_list: u64[], written_list: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const updated = in.written_list.push(9)[0]
        \\
        \\    return in.readonly_list[0] + updated[0]
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [1, 2]
        \\    const b: u64[] = [3, 4]
        \\    const total = helper({ readonly_list: a, written_list: b })
        \\
        \\    return total + a[0] + b[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var saw_b = false;

    for (conflicts) |c| {
        try std.testing.expect(!std.mem.eql(u8, c.target_name, "a"));

        if (c.kind == .mutating_call and std.mem.eql(u8, c.target_name, "b")) {
            saw_b = true;
        }
    }

    try std.testing.expect(saw_b);
}

test "outer container mutation after helper call does not falsely taint nested element input as written" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = { list: u8[][], elem: u8[] }
        \\export type Output = u8[][]
        \\
        \\export default function (in: Input): Output {
        \\    return in.list.push(in.elem)[0]
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\export type Input = u8[]
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u8[][] = []
        \\    const step1 = helper({ list: empty, elem: in })
        \\    const step2 = step1.push([9])[0]
        \\
        \\    return in[0] + step2[0][0] + step2[1][0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "same-type buffer passthrough mutation after helper call still reports mutating call conflict" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = { a: u8[], b: u8[] }
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.a.push(1)[0]
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\export type Input = void
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const a: u8[] = [2]
        \\    const b: u8[] = [3]
        \\    const res = helper({ a, b })
        \\    const res2 = res.push(4)[0]
        \\
        \\    return a[0] + b[0] + res2[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var saw_a = false;

    for (conflicts) |c| {
        try std.testing.expect(!std.mem.eql(u8, c.target_name, "b"));

        if (c.kind == .mutating_call and std.mem.eql(u8, c.target_name, "a")) {
            saw_a = true;
        }
    }

    try std.testing.expect(saw_a);
}

test "same-type nested container element borrow does not falsely taint source container as written" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = { source: u8[][], dst: u8[][] }
        \\export type Output = u8[][]
        \\
        \\export default function (in: Input): Output {
        \\    return in.dst.push(in.source[0])[0]
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\export type Input = u8[][]
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u8[][] = []
        \\    const step1 = helper({ source: in, dst: empty })
        \\    const step2 = step1.push([9])[0]
        \\
        \\    return in[0][0] + step2[0][0] + step2[1][0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "same-type nested container direct passthrough still reports mutating call conflict" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = { source: u8[][], dst: u8[][] }
        \\export type Output = u8[][]
        \\
        \\export default function (in: Input): Output {
        \\    return in.source.push([1])[0]
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\export type Input = void
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const src: u8[][] = [[2]]
        \\    const empty: u8[][] = []
        \\    const res = helper({ source: src, dst: empty })
        \\    const res2 = res.push([9])[0]
        \\
        \\    return src[0][0] + res2[0][0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var saw_src = false;

    for (conflicts) |c| {
        try std.testing.expect(!std.mem.eql(u8, c.target_name, "dst"));
        try std.testing.expect(!std.mem.eql(u8, c.target_name, "empty"));

        if (c.kind == .mutating_call and std.mem.eql(u8, c.target_name, "src")) {
            saw_src = true;
        }
    }

    try std.testing.expect(saw_src);
}

test "temporary wrapper struct consumed by read-only callee before later mutating call does not conflict" {
    const allocator = std.testing.allocator;

    const wrap_src =
        \\export type Input = u64[]
        \\export type Output = { items: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return { items: in }
        \\}
    ;
    const inspect_src =
        \\export type Input = { items: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.items[0] + in.items.length
        \\}
    ;
    const main_src =
        \\import inspect from "./inspect"
        \\import wrap from "./wrap"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [10, 20]
        \\    const req = wrap(xs)
        \\    const total = inspect(req)
        \\    const [next, _] = xs.push(9)
        \\
        \\    return total + next.length + next[2]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "wrap.zx", .source = wrap_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "wrap.zx", .source = wrap_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 24), out);
        \\}
    );
}

test "temporary wrapper struct read after mutating call still reports ownership conflict" {
    const allocator = std.testing.allocator;

    const wrap_src =
        \\export type Input = u64[]
        \\export type Output = { items: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return { items: in }
        \\}
    ;
    const inspect_src =
        \\export type Input = { items: u64[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.items[0] + in.items.length
        \\}
    ;
    const main_src =
        \\import inspect from "./inspect"
        \\import wrap from "./wrap"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [10, 20]
        \\    const req = wrap(xs)
        \\    const [next, _] = xs.push(9)
        \\    const total = inspect(req)
        \\
        \\    return total + next.length
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "wrap.zx", .source = wrap_src },
        .{ .path = "inspect.zx", .source = inspect_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var saw_xs = false;

    for (conflicts) |c| {
        if (std.mem.eql(u8, c.target_name, "xs")) {
            saw_xs = true;
        }
    }

    try std.testing.expect(saw_xs);
}

test "temporary wrapper struct held by another callee across mutating call still reports ownership conflict" {
    const allocator = std.testing.allocator;

    const wrap_src =
        \\export type Input = u64[]
        \\export type Output = { items: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return { items: in }
        \\}
    ;
    const keep_src =
        \\export type Input = { items: u64[] }
        \\export type Output = { saved: u64[], tag: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return { saved: in.items, tag: 1 }
        \\}
    ;
    const main_src =
        \\import keep from "./keep"
        \\import wrap from "./wrap"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [10, 20]
        \\    const req = wrap(xs)
        \\    const kept = keep(req)
        \\    const [next, _] = xs.push(9)
        \\
        \\    return kept.saved[0] + next.length
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "wrap.zx", .source = wrap_src },
        .{ .path = "keep.zx", .source = keep_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    var saw_xs = false;

    for (conflicts) |c| {
        if (std.mem.eql(u8, c.target_name, "xs")) {
            saw_xs = true;
        }
    }

    try std.testing.expect(saw_xs);
}

test "compileProjectVerified and compileProjectModulesVerified reject implicit COW conflicts by default" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const push_conflict_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const ys = xs.push(3)[0]
        \\
        \\    return xs[0] + ys[0]
        \\}
    ;
    const helper_mut_src =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.push(1)[0]
        \\}
    ;
    const call_conflict_src =
        \\import pushOne from "./push_one"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const ys = pushOne(xs)
        \\
        \\    return xs[0] + ys[0]
        \\}
    ;
    const loop_capture_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    return loop({
        \\        i: 0,
        \\        sum: 0
        \\    }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const pushed = xs.push(s.i)[0]
        \\
        \\            s.sum += pushed.length
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    ;

    var sink: std.Io.Writer.Discarding = .init(&.{});

    const cases = [_][]const compiler.project.Source{
        &.{.{ .path = "main.zx", .source = push_conflict_src }},
        &.{
            .{ .path = "main.zx", .source = call_conflict_src },
            .{ .path = "push_one.zx", .source = helper_mut_src },
        },
        &.{.{ .path = "main.zx", .source = loop_capture_src }},
    };

    for (cases, 0..) |sources, ci| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .source) {
            std.debug.print("case {d} compileProjectVerified unexpectedly succeeded!\n", .{ci});
        } else if (compiled.diagnostic.code != .ownership) {
            std.debug.print("case {d} compileProjectVerified unexpected diagnostic: {s}: {s}\n", .{ ci, @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        }

        try std.testing.expect(compiled == .diagnostic);
        try std.testing.expectEqual(.ownership, compiled.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, compiled.diagnostic.message, "error[ownership-conflict]") != null);

        var mod_res = try compiler.compileProjectModulesVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer mod_res.deinit();

        if (mod_res == .bundle) {
            std.debug.print("case {d} compileProjectModulesVerified unexpectedly succeeded!\n", .{ci});
        } else if (mod_res.diagnostic.code != .ownership) {
            std.debug.print("case {d} compileProjectModulesVerified unexpected diagnostic: {s}: {s}\n", .{ ci, @tagName(mod_res.diagnostic.code), mod_res.diagnostic.message });
        }

        try std.testing.expect(mod_res == .diagnostic);
        try std.testing.expectEqual(.ownership, mod_res.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, mod_res.diagnostic.message, "error[ownership-conflict]") != null);
    }
}

test "explicit copy and exclusive consumption succeed under default compileProjectVerified" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const explicit_copy_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const ys = copy(xs).push(3)[0]
        \\
        \\    return xs.length + ys.length
        \\}
    ;
    const exclusive_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const ys = xs.push(3)[0]
        \\
        \\    return ys.length
        \\}
    ;

    var sink: std.Io.Writer.Discarding = .init(&.{});

    for ([_][]const u8{ explicit_copy_src, exclusive_src }) |src| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = &.{.{ .path = "main.zx", .source = src }},
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .diagnostic) std.debug.print("unexpected compiled diagnostic: {s}: {s}\n", .{ @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        try std.testing.expect(compiled == .source);
    }
}

test "Store-mutating RX helper reading unrelated input list reports zero ownership conflicts" {
    const allocator = std.testing.allocator;
    const rx = @import("rx");
    const rx_analysis = @import("rx_analysis");
    const state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type AccState = {
        \\    entries: u64[]
        \\}
        \\
        \\export default createState<AccState>({
        \\    name: "state",
        \\    initialState: {
        \\        entries: []
        \\    }
        \\})
    ;
    const record_src =
        \\import { useState } from "std:state"
        \\
        \\import state from "./state.state"
        \\
        \\export type Req = {
        \\    count: u64,
        \\    items: u64[]
        \\}
        \\
        \\export type Input = {
        \\    entries: u64[],
        \\    delta: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [_, set_state] = useState(state)
        \\
        \\    set_state({
        \\        entries: in.entries.push(in.delta)[0]
        \\    })
        \\
        \\    return in.delta
        \\}
    ;
    const step_rx =
        \\<Module>
        \\    <Type from="record" as="Rec" />
        \\    <Args in={Rec.Req} out={u64} />
        \\    <State from="state" as="acc" />
        \\    <Call fn="record" in={{ entries: $state.acc.entries, delta: $in.items.length }} />
        \\    <Return value={$ctx.record} />
        \\</Module>
    ;
    const main_rx =
        \\<Module>
        \\    <Type from="record" as="Rec" />
        \\    <Args in={Rec.Req} out={u64} />
        \\    <Call module="step" in={$in} />
        \\    <Return value={$ctx.step + $in.items.length} />
        \\</Module>
    ;

    var parsed_step = try rx.parseXml(allocator, step_rx);

    defer parsed_step.deinit();

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = parsed_main.value.node },
            .{ .path = "step.rx", .node = parsed_step.value.node },
        },
        .stores = &.{},
        .sources = &.{
            .{ .path = "record.zx", .source = record_src },
            .{ .path = "state.state.zx", .source = state_zx },
        },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("store infer diagnostic: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });
    }

    try std.testing.expect(inferred.value == .contract);

    var audit_program = inferred.value.contract.program;
    audit_program.types = inferred.value.contract.types;
    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, allocator, audit_program, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "aliased struct return stays sound without zx_weaken and direct alias conflict is rejected" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const make_pair_src =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    a: u64[],
        \\    b: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        in,
        \\        2
        \\    ]
        \\
        \\    return {
        \\        a: x,
        \\        b: x
        \\    }
        \\}
    ;
    const push_main_src =
        \\import makePair from "./make_pair"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = makePair(1)
        \\    const next = r.a.push(3)[0]
        \\
        \\    return next.length * 100 + next[2] * 10 + r.b.length
        \\}
    ;
    const rev_main_src =
        \\import makePair from "./make_pair"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = makePair(1)
        \\    const next = r.a.reverse()[0]
        \\
        \\    return next[0] * 100 + r.b[0] * 10 + r.b[1]
        \\}
    ;
    const direct_alias_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const alias = x
        \\    const next = x.push(3)[0]
        \\
        \\    return next[0] + alias[0]
        \\}
    ;

    var sink: std.Io.Writer.Discarding = .init(&.{});

    const compiled = try compiler.compileProjectVerified(allocator, .{
        .io = io,
        .sources = &.{.{ .path = "main.zx", .source = direct_alias_src }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });

    defer compiled.deinit(allocator);

    try std.testing.expect(compiled == .diagnostic);
    try std.testing.expectEqual(.ownership, compiled.diagnostic.code);

    const emitted_sources = [_][]const compiler.project.Source{
        &.{
            .{ .path = "main.zx", .source = push_main_src },
            .{ .path = "make_pair.zx", .source = make_pair_src },
        },
        &.{
            .{ .path = "main.zx", .source = rev_main_src },
            .{ .path = "make_pair.zx", .source = make_pair_src },
        },
    };

    try runEmittedModulesTest(allocator, emitted_sources[0], expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 332), out);
        \\}
    );

    try runEmittedModulesTest(allocator, emitted_sources[1], expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 212), out);
        \\}
    );
}

test "shared list passed to push or concat callee stays sound without zx_weaken" {
    const allocator = std.testing.allocator;

    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [
        \\        1,
        \\        2,
        \\        3
        \\    ]
        \\    const count = helper(xs)
        \\
        \\    return count * 1000 + xs[0] * 100 + xs[1] * 10 + xs[2]
        \\}
    ;
    const cases = [_]struct { helper: []const u8, expected: u64 }{
        .{ .helper = "    const next = in.push(99)[0]\n\n    return next.length\n", .expected = 4123 },
        .{ .helper = "    const next = in.concat([99])[0]\n\n    return next.length\n", .expected = 4123 },
    };

    for (cases) |case| {
        const helper_src = try source(allocator, "u64[]", "u64", case.helper, false);

        defer allocator.free(helper_src);

        const runner = try std.fmt.allocPrint(allocator,
            \\const std = @import("std");
            \\test "runtime output" {{
            \\    const out = try entry.callValue(std.testing.allocator);
            \\    try std.testing.expectEqual(@as(u64, {d}), out);
            \\}}
        , .{case.expected});

        defer allocator.free(runner);

        try runEmittedModulesTest(allocator, &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "helper.zx", .source = helper_src },
        }, expectNoWeakenInModulesAndEntry, runner);
    }
}

test "cross-call borrowed return conflict is rejected while last-use move, read-before-call, and disjoint field succeed" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const dep_src =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    ;
    const wrap_src =
        \\export type Pair = {
        \\    a: u64[],
        \\    b: u64[]
        \\}
        \\
        \\export type Input = Pair
        \\
        \\export type Output = Pair
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: in.a,
        \\        b: []
        \\    }
        \\}
    ;
    const dep_map_src =
        \\export type Input = Map<u64, u64>
        \\
        \\export type Output = Map<u64, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    ;

    const reject_dep =
        \\import dep from "./dep"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const v = dep(x)
        \\    const y = v.push(3)[0]
        \\
        \\    return y[0] + x[0]
        \\}
    ;
    const reject_wrap_a =
        \\import wrap from "./wrap"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const y: u64[] = [
        \\        3,
        \\        4
        \\    ]
        \\
        \\    const r = wrap({
        \\        a: x,
        \\        b: y
        \\    })
        \\
        \\    const next = r.a.push(5)[0]
        \\
        \\    return next.length + x[0]
        \\}
    ;
    const reject_same_literal_alias =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const r = {
        \\        a: x,
        \\        b: x
        \\    }
        \\
        \\    const next = r.a.push(3)[0]
        \\
        \\    return next.length + r.b[0]
        \\}
    ;
    const reject_dep_map =
        \\import depMap from "./dep_map"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<u64, u64> = Map.empty()
        \\    const m = m0.set(1, 10)[0]
        \\    const v = depMap(m)
        \\    const next = v.set(1, 2)[0]
        \\
        \\    return (next.get(1) ?? 0) + (m.get(1) ?? 0)
        \\}
    ;

    const allow_dep_last_use =
        \\import dep from "./dep"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const v = dep(x)
        \\    const y = v.push(3)[0]
        \\
        \\    return y[0]
        \\}
    ;
    const allow_dep_read_before =
        \\import dep from "./dep"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const n = x[0]
        \\    const v = dep(x)
        \\    const y = v.push(3)[0]
        \\
        \\    return y[0] + n
        \\}
    ;
    const allow_wrap_b =
        \\import wrap from "./wrap"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const y: u64[] = [
        \\        3,
        \\        4
        \\    ]
        \\
        \\    const r = wrap({
        \\        a: x,
        \\        b: y
        \\    })
        \\
        \\    const next = r.b.push(5)[0]
        \\
        \\    return next.length + x[0]
        \\}
    ;

    var sink: std.Io.Writer.Discarding = .init(&.{});

    const rejected_cases = [_][]const compiler.project.Source{
        &.{ .{ .path = "main.zx", .source = reject_dep }, .{ .path = "dep.zx", .source = dep_src } },
        &.{ .{ .path = "main.zx", .source = reject_wrap_a }, .{ .path = "wrap.zx", .source = wrap_src } },
        &.{.{ .path = "main.zx", .source = reject_same_literal_alias }},
        &.{ .{ .path = "main.zx", .source = reject_dep_map }, .{ .path = "dep_map.zx", .source = dep_map_src } },
    };

    for (rejected_cases, 0..) |sources, ci| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .source) {
            std.debug.print("cross-call reject case {d} unexpectedly succeeded!\n", .{ci});
        } else if (compiled.diagnostic.code != .ownership) {
            std.debug.print("cross-call reject case {d} diagnostic ({s}): {s}\n", .{ ci, @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        }

        try std.testing.expect(compiled == .diagnostic);
        try std.testing.expectEqual(.ownership, compiled.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, compiled.diagnostic.message, "error[ownership-conflict]") != null);
    }

    const allowed_cases = [_][]const compiler.project.Source{
        &.{ .{ .path = "main.zx", .source = allow_dep_last_use }, .{ .path = "dep.zx", .source = dep_src } },
        &.{ .{ .path = "main.zx", .source = allow_dep_read_before }, .{ .path = "dep.zx", .source = dep_src } },
        &.{ .{ .path = "main.zx", .source = allow_wrap_b }, .{ .path = "wrap.zx", .source = wrap_src } },
    };

    for (allowed_cases, 0..) |sources, ci| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .diagnostic) {
            std.debug.print("cross-call allow case {d} unexpected diagnostic: {s}: {s}\n", .{ ci, @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        }

        try std.testing.expect(compiled == .source);
    }
}

test "internally aliased multi-slot return conflicts are rejected with zero false positives" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const make_pair_src =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    a: u64[],
        \\    b: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        in,
        \\        2
        \\    ]
        \\
        \\    return {
        \\        a: x,
        \\        b: x
        \\    }
        \\}
    ;
    const make_pair_chain_src =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    a: u64[],
        \\    b: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        in,
        \\        2
        \\    ]
        \\
        \\    const y = x
        \\
        \\    return {
        \\        a: x,
        \\        b: y
        \\    }
        \\}
    ;
    const make_pair_copy_src =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    a: u64[],
        \\    b: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        in,
        \\        2
        \\    ]
        \\
        \\    return {
        \\        a: x,
        \\        b: copy(x)
        \\    }
        \\}
    ;
    const list_with_head_src =
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    list: u64[],
        \\    first: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        list: in,
        \\        first: in[0]
        \\    }
        \\}
    ;
    const init_src =
        \\export type Input = void
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return [
        \\        1,
        \\        2
        \\    ]
        \\}
    ;

    const reject_field_access =
        \\import makePair from "./make_pair"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = makePair(1)
        \\    const next = r.a.reverse()[0]
        \\
        \\    return next[0] + r.b[0]
        \\}
    ;
    const reject_destructured =
        \\import makePair from "./make_pair"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const { a, b } = makePair(1)
        \\
        \\    const next = a.reverse()[0]
        \\
        \\    return next[0] + b[0]
        \\}
    ;
    const reject_chain =
        \\import makePair from "./make_pair_chain"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = makePair(1)
        \\    const next = r.a.reverse()[0]
        \\
        \\    return next[0] + r.b[0]
        \\}
    ;

    const allow_copy =
        \\import makePair from "./make_pair_copy"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = makePair(1)
        \\    const next = r.a.reverse()[0]
        \\
        \\    return next[0] + r.b[0]
        \\}
    ;
    const allow_list_head =
        \\import listWithHead from "./list_with_head"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64[] = [
        \\        1,
        \\        2
        \\    ]
        \\
        \\    const r = listWithHead(x)
        \\    const next = r.list.push(3)[0]
        \\
        \\    return next.length + r.first
        \\}
    ;
    const allow_init =
        \\import initList from "./init_list"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const next = initList().push(3)[0]
        \\
        \\    return next.length
        \\}
    ;

    var sink: std.Io.Writer.Discarding = .init(&.{});

    const rejected_cases = [_][]const compiler.project.Source{
        &.{ .{ .path = "main.zx", .source = reject_field_access }, .{ .path = "make_pair.zx", .source = make_pair_src } },
        &.{ .{ .path = "main.zx", .source = reject_destructured }, .{ .path = "make_pair.zx", .source = make_pair_src } },
        &.{ .{ .path = "main.zx", .source = reject_chain }, .{ .path = "make_pair_chain.zx", .source = make_pair_chain_src } },
    };

    for (rejected_cases, 0..) |sources, ci| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .source) {
            std.debug.print("aliased-return reject case {d} unexpectedly succeeded!\n", .{ci});
        } else if (compiled.diagnostic.code != .ownership) {
            std.debug.print("aliased-return reject case {d} diagnostic ({s}): {s}\n", .{ ci, @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        }

        try std.testing.expect(compiled == .diagnostic);
        try std.testing.expectEqual(.ownership, compiled.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, compiled.diagnostic.message, "error[ownership-conflict]") != null);
    }

    const allowed_cases = [_][]const compiler.project.Source{
        &.{ .{ .path = "main.zx", .source = allow_copy }, .{ .path = "make_pair_copy.zx", .source = make_pair_copy_src } },
        &.{ .{ .path = "main.zx", .source = allow_list_head }, .{ .path = "list_with_head.zx", .source = list_with_head_src } },
        &.{ .{ .path = "main.zx", .source = allow_init }, .{ .path = "init_list.zx", .source = init_src } },
    };

    for (allowed_cases, 0..) |sources, ci| {
        const compiled = try compiler.compileProjectVerified(allocator, .{
            .io = io,
            .sources = sources,
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &sink.writer,
        });

        defer compiled.deinit(allocator);

        if (compiled == .diagnostic) {
            std.debug.print("aliased-return allow case {d} unexpected diagnostic: {s}: {s}\n", .{ ci, @tagName(compiled.diagnostic.code), compiled.diagnostic.message });
        }

        try std.testing.expect(compiled == .source);
    }
}

fn checkEscapingPushAndFilterSplit(bundle: *const compiler.zig.ModuleBundle) !void {
    try checkNonStoreIterationScratch(bundle);

    errdefer std.debug.print("--- unexpected push/filter escape split in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "allocator,") != null);
}

const counting_allocator_prefix =
    \\const std = @import("std");
    \\const CountingAllocator = struct {
    \\    child: std.mem.Allocator,
    \\    live_bytes: usize = 0,
    \\    peak_live_bytes: usize = 0,
    \\    total_alloc_bytes: usize = 0,
    \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
    \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    \\    }
    \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
    \\        self.live_bytes += len;
    \\        self.total_alloc_bytes += len;
    \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        return ptr;
    \\    }
    \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
    \\        if (new_len >= buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.live_bytes += delta;
    \\            self.total_alloc_bytes += delta;
    \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        } else {
    \\            self.live_bytes -= buf.len - new_len;
    \\        }
    \\        return true;
    \\    }
    \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
    \\        if (new_len >= buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.live_bytes += delta;
    \\            self.total_alloc_bytes += delta;
    \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        } else {
    \\            self.live_bytes -= buf.len - new_len;
    \\        }
    \\        return ptr;
    \\    }
    \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        self.live_bytes -= buf.len;
    \\        self.child.rawFree(buf, alignment, ret_addr);
    \\    }
    \\};
;

test "non-store loop scratch arena reuses O(1) memory for non-escaping push and concat" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 500,
        \\    next: s => {
        \\      const a: u64[] = [1, 2]
        \\      const p = a.push(s.i)[0]
        \\      const q = [s.i, 2].push(3)[0]
        \\      const c = q.concat([4, 5])[0]
        \\      s.total += p[2] + c[0] + c[4]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNonStoreIterationScratch, counting_allocator_prefix ++
        \\
        \\test "runtime O(1) push and concat iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 252000), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "non-store loop scratch arena reuses O(1) memory for non-escaping reverse, sort, and splice" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 500,
        \\    next: s => {
        \\      const a: u64[] = [s.i + 3, s.i + 1, s.i + 2]
        \\      const r = a.reverse()[0]
        \\      const sorted = r.sort()[0]
        \\      const [sp, rem] = sorted.splice(1, 1, [s.i + 10])
        \\      s.total += sp[0] + sp[1] + sp[2] + rem[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNonStoreIterationScratch, counting_allocator_prefix ++
        \\
        \\test "runtime O(1) reverse sort splice iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 507000), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "non-store loop scratch arena reuses O(1) memory for non-escaping filter" {
    const filter_above_src =
        \\export type Input = {
        \\  base: u64[],
        \\  threshold: u64
        \\}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const [filtered, _] = in.base.filter(x => x > in.threshold)
        \\  return filtered
        \\}
    ;
    const main_src =
        \\import filterAbove from "./filter_above"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const base: u64[] = [1, 2, 3, 4]
        \\  return loop({ base, i: 0, total: 0 }, {
        \\    while: s => s.i < 500,
        \\    next: s => {
        \\      const filtered = filterAbove({ base: s.base, threshold: s.i % 3 })
        \\      s.total += filtered.length + filtered[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "filter_above.zx", .source = filter_above_src },
    }, checkNonStoreIterationScratch, counting_allocator_prefix ++
        \\
        \\test "runtime O(1) filter iteration reuse" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 2500), out);
        \\    try std.testing.expect(counting.peak_live_bytes <= 16 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 16 * 1024);
        \\}
    );
}

test "scratch loop list operation and filter passed to mutating callee never free arena memory on durable allocator" {
    const grow_sum_src =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const [grown, _] = in.push(99)
        \\  return grown[0] + grown.length
        \\}
    ;
    const main_src =
        \\import growSum from "./grow_sum"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const pushed = [s.i, 2].push(3)[0]
        \\      const rev = [s.i, 5].reverse()[0]
        \\      const base: u64[] = [1, 2, 3, 4]
        \\      const filt = base.filter(x => x > 2)[0]
        \\      s.total += growSum(pushed) + growSum(rev) + growSum(filt)
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "grow_sum.zx", .source = grow_sum_src },
    }, checkNonStoreIterationScratch,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 23500), out);
        \\}
    );
}

test "loop scratch arena keeps escaping push and filter in durable allocator" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_list: u64[] = []
        \\  return loop({ i: 0, total: 0, acc: empty_list, saved: empty_list }, {
        \\    while: s => s.i < 50,
        \\    next: s => {
        \\      const tmp = [s.i, 1].push(2)[0]
        \\      s.total += tmp[0] + tmp[2]
        \\      s.acc = s.acc.push(s.i)[0]
        \\      if (s.i == 10) {
        \\        const src: u64[] = [s.i, 100, 200]
        \\        s.saved = src.filter(x => x >= 100)[0]
        \\      }
        \\      s.i += 1
        \\    },
        \\    return: s => s.total + s.acc.length + s.acc[49] + s.saved.length + s.saved[0] + s.saved[1]
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkEscapingPushAndFilterSplit,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 1726), out);
        \\}
    );
}

test "uniqueness prebuild keeps memory bounded on multi-list multi-arm loop state" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Peak = struct {
        live: usize = 0,
        peak: usize = 0,
        fn allocFn(self: *@This()) std.mem.Allocator {
            return .{ .ptr = self, .vtable = &.{ .alloc = allocate, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = free } };
        }
        fn allocate(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(context));
            const result = std.testing.allocator.rawAlloc(len, alignment, ret_addr) orelse return null;

            self.live += len;
            self.peak = @max(self.peak, self.live);

            return result;
        }
        fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(context));

            self.live -= memory.len;

            std.testing.allocator.rawFree(memory, alignment, ret_addr);
        }
    };

    const scan_shape_src =
        \\export type Input = { tokens: u64[], flags: bool[] }
        \\
        \\export type Output = {
        \\    a: u64[],
        \\    b: bool[],
        \\    c: u64[],
        \\    d: bool[],
        \\    e: bool[],
        \\    f: bool[],
        \\    g: u64[],
        \\    h: u64[],
        \\    k: bool[],
        \\    l: bool[],
        \\    m: u64?[],
        \\    n: u64?[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const empty_bool: bool[] = []
        \\    const empty_opt: u64?[] = []
        \\
        \\    const out = loop({
        \\        input: in,
        \\        a: empty_u64,
        \\        b: empty_bool,
        \\        c: empty_u64,
        \\        d: empty_bool,
        \\        e: empty_bool,
        \\        f: empty_bool,
        \\        g: empty_u64,
        \\        h: empty_u64,
        \\        k: empty_bool,
        \\        l: empty_bool,
        \\        m: empty_opt,
        \\        n: empty_opt,
        \\        stack: empty_u64,
        \\        index: 0,
        \\        depth: 0,
        \\        vcount: 0
        \\    }, {
        \\        while: cur => cur.index < cur.input.tokens.length,
        \\        next: cur => {
        \\            const tok = cur.input.tokens[cur.index]
        \\            const closing = cur.input.flags[cur.index]
        \\            const parent: u64? = match {
        \\                cur.stack.length == 0 => null,
        \\                _ => cur.stack[cur.stack.length - 1]
        \\            }
        \\
        \\            if (tok == 1) {
        \\                cur.vcount += 1
        \\            }
        \\
        \\            cur.a = cur.a.push(tok)[0]
        \\            cur.b = cur.b.push(closing)[0]
        \\            cur.c = cur.c.push(cur.index)[0]
        \\            cur.d = cur.d.push(false)[0]
        \\            cur.e = cur.e.push(false)[0]
        \\            cur.f = cur.f.push(false)[0]
        \\            cur.g = cur.g.push(cur.vcount)[0]
        \\            cur.h = cur.h.push(0)[0]
        \\            cur.k = cur.k.push(false)[0]
        \\            cur.l = cur.l.push(false)[0]
        \\            cur.m = cur.m.push(null)[0]
        \\            cur.n = cur.n.push(parent)[0]
        \\
        \\            if (parent != null && !closing) {
        \\                if (tok == 2) {
        \\                    cur.l[parent] = true
        \\                } else if (tok == 3) {
        \\                    cur.k[parent] = false
        \\                } else if (!cur.k[parent]) {
        \\                    cur.h[parent] += 1
        \\                    cur.k[parent] = true
        \\                }
        \\            }
        \\
        \\            const cond2 = tok == 4 && parent != null && !cur.d[parent]
        \\
        \\            if (cond2) {
        \\                cur.d[parent] = true
        \\                cur.depth += 1
        \\            }
        \\
        \\            if (closing && cur.stack.length != 0) {
        \\                const popped = cur.stack.pop()
        \\                const first = popped[1]
        \\
        \\                if (first != null) {
        \\                    cur.m[first] = cur.index
        \\                    cur.m[cur.index] = first
        \\                    cur.depth -= cur.d[first] ? 1 : 0
        \\                    cur.e[first] = cur.g[cur.index] > cur.g[first]
        \\
        \\                    if (cur.e[first]) {
        \\                        cur.vcount += 1
        \\                    }
        \\                }
        \\
        \\                cur.stack = popped[0]
        \\            }
        \\
        \\            if (!closing) {
        \\                cur.stack = cur.stack.push(cur.index)[0]
        \\            }
        \\
        \\            cur.index += 1
        \\        }
        \\    })
        \\
        \\    return {
        \\        a: out.a,
        \\        b: out.b,
        \\        c: out.c,
        \\        d: out.d,
        \\        e: out.e,
        \\        f: out.f,
        \\        g: out.g,
        \\        h: out.h,
        \\        k: out.k,
        \\        l: out.l,
        \\        m: out.m,
        \\        n: out.n
        \\    }
        \\}
    ;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = scan_shape_src },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    var owner_arena = std.heap.ArenaAllocator.init(allocator);

    defer owner_arena.deinit();

    const Uniqueness = compiler.function_analysis.Uniqueness;
    const basis = try Uniqueness.Basis.create(owner_arena.allocator(), owner_arena.allocator(), analysis.value.ir, null);
    var peak: Peak = .{};
    _ = try Uniqueness.analyzeEntry(owner_arena.allocator(), peak.allocFn(), analysis.value.ir, &basis);

    try std.testing.expectEqual(@as(usize, 0), peak.live);

    if (peak.peak >= 16 * 1024 * 1024) {
        std.debug.print("unexpected prebuild peak: {d} bytes\n", .{peak.peak});

        return error.TestUnexpectedResult;
    }

    var sink: std.Io.Writer.Discarding = .init(&.{});

    const compiled = try compiler.compileProjectVerified(allocator, .{
        .io = io,
        .sources = &.{.{ .path = "main.zx", .source = scan_shape_src }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });

    defer compiled.deinit(allocator);

    if (compiled == .diagnostic) {
        std.debug.print("unexpected compileProjectVerified diagnostic: {s}: {s}\n", .{ @tagName(compiled.diagnostic.code), compiled.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }
}

test "sequential ifs updating distinct loop lists avoid false loop_capture" {
    const allocator = std.testing.allocator;

    const s4_flat_src =
        \\export type Input = { tokens: u64[], flags: bool[] }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const empty_bool: bool[] = []
        \\
        \\    const out = loop({
        \\        input: in,
        \\        item_counts: empty_u64,
        \\        has_pending: empty_bool,
        \\        direct_comments: empty_bool,
        \\        selections: empty_bool,
        \\        stack: empty_u64,
        \\        index: 0,
        \\        depth: 0
        \\    }, {
        \\        while: current => current.index < current.input.tokens.length,
        \\        next: current => {
        \\            const tok = current.input.tokens[current.index]
        \\            const closing = current.input.flags[current.index]
        \\            const parent: u64? = match {
        \\                current.stack.length == 0 => null,
        \\                _ => current.stack[current.stack.length - 1]
        \\            }
        \\
        \\            current.item_counts = current.item_counts.push(0)[0]
        \\            current.has_pending = current.has_pending.push(false)[0]
        \\            current.direct_comments = current.direct_comments.push(false)[0]
        \\            current.selections = current.selections.push(false)[0]
        \\
        \\            if (parent != null && !closing) {
        \\                const is_comment = tok == 2
        \\                const is_comma = tok == 3
        \\
        \\                if (is_comment) {
        \\                    current.direct_comments[parent] = true
        \\                }
        \\
        \\                if (!is_comment && is_comma) {
        \\                    current.has_pending[parent] = false
        \\                }
        \\
        \\                if (!is_comment && !is_comma && !current.has_pending[parent]) {
        \\                    current.item_counts[parent] += 1
        \\                    current.has_pending[parent] = true
        \\                }
        \\            }
        \\
        \\            if (!closing) {
        \\                current.stack = current.stack.push(current.index)[0]
        \\            } else if (current.stack.length != 0) {
        \\                current.stack = current.stack.pop()[0]
        \\            }
        \\
        \\            current.index += 1
        \\        }
        \\    })
        \\
        \\    return out.item_counts[0] + (out.direct_comments[0] ? 10 : 0) + (out.has_pending[0] ? 100 : 0)
        \\}
    ;

    const s4_main_src =
        \\import run from "./s4_flat"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return run({ tokens: [0, 2, 0, 3, 0, 1], flags: [false, false, true, false, true, false] })
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = s4_flat_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = s4_main_src },
        .{ .path = "s4_flat.zx", .source = s4_flat_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 111), out);
        \\}
    );
}

test "loop_capture still rejects outer capture alias while local alias reports subsequent_ref" {
    const allocator = std.testing.allocator;

    const outer_alias_src =
        \\export type Input = { outer: { xs: u64[] } }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const alias = in.outer.xs
        \\            const grown = alias.push(s.i)[0]
        \\            s.acc += grown.length
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const outer_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = outer_alias_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, outer_conflicts);

    try std.testing.expect(outer_conflicts.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Reason.loop_capture, outer_conflicts[0].reason);

    const local_alias_src =
        \\export type Input = { flag: bool }
        \\export type Output = { a: u64[], b: u64[], acc: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const a0: u64[] = [1]
        \\    const b0: u64[] = [2]
        \\    const r = loop({ i: 0, flag: in.flag, a: a0, b: b0, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (s.flag) {
        \\                s.a[0] = 7
        \\            }
        \\            const grown = s.b.push(s.i)[0]
        \\            s.acc += s.b[0] + grown.length
        \\            s.i += 1
        \\        }
        \\    })
        \\    return { a: r.a, b: r.b, acc: r.acc }
        \\}
    ;

    const local_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = local_alias_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, local_conflicts);

    try std.testing.expect(local_conflicts.len >= 1);

    for (local_conflicts) |c| {
        try std.testing.expect(c.reason != .loop_capture);
    }

    try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, local_conflicts[0].reason);
}

test "cross-field loop initial-state alias rejects aliased fields and allows copy decoupling" {
    const allocator = std.testing.allocator;

    const aliased_direct_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const zeros: u64[] = [0, 0]
        \\    const res = loop({ i: 0, first: zeros, next: zeros }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.first[s.i] = s.i + 1
        \\            s.next[s.i] = (s.i + 1) * 10
        \\            s.i += 1
        \\        }
        \\    })
        \\    return res.first[0] + res.first[1] * 10 + res.next[0] * 100 + res.next[1] * 1000
        \\}
    ;

    const direct_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = aliased_direct_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, direct_conflicts);

    try std.testing.expect(direct_conflicts.len >= 1);

    const aliased_links_src =
        \\export type Input = { count: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\    const zeros = loop({ i: 0, values: empty }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.values = s.values.push(0)[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.values
        \\    })
        \\    const res = loop({ i: 0, first: zeros, next: zeros }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.first[s.i] = s.i + 1
        \\            s.next[s.i] = s.i + 10
        \\            s.i += 1
        \\        }
        \\    })
        \\    return res.first[0] + res.next[0] * 10
        \\}
    ;

    const links_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = aliased_links_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, links_conflicts);

    try std.testing.expect(links_conflicts.len >= 1);

    const decoupled_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const zeros: u64[] = [0, 0]
        \\    const res = loop({ i: 0, first: copy(zeros), next: zeros }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.first[s.i] = s.i + 1
        \\            s.next[s.i] = s.i + 3
        \\            s.i += 1
        \\        }
        \\    })
        \\    return res.first[0] + res.first[1] * 10 + res.next[0] * 100 + res.next[1] * 1000
        \\}
    ;

    const ok_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = decoupled_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, ok_conflicts);

    try std.testing.expectEqual(@as(usize, 0), ok_conflicts.len);

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = decoupled_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 4321), out);
        \\}
    );
}

test "constant empty collections in loop fields, multi-branch describe shape, and captures pass ownership audit" {
    const allocator = std.testing.allocator;

    const empty_shapes_src =
        \\export type Input = { limit: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\    const outer = loop({ i: 0, acc: 0, none: empty, table: { a: empty, b: empty } }, {
        \\        while: s => s.i < in.limit,
        \\        next: s => {
        \\            const inner = loop({ j: 0, values: s.none, bodies: s.table.a }, {
        \\                while: items => items.j < 3,
        \\                next: items => {
        \\                    if (items.j == 0) {
        \\                        items.values = items.values.push(s.i + 1)[0]
        \\                    } else if (items.j == 1) {
        \\                        items.values = items.values.push(s.i + 2)[0]
        \\                    } else {
        \\                        items.bodies = items.bodies.push(s.i + 3)[0]
        \\                    }
        \\                    items.j += 1
        \\                }
        \\            })
        \\            const cap_res = loop({ k: 0, out: empty }, {
        \\                while: c => c.k < 2,
        \\                next: c => {
        \\                    c.out = c.out.push(c.k + 1)[0]
        \\                    c.k += 1
        \\                },
        \\                return: c => c.out
        \\            })
        \\            s.acc += inner.values.length + inner.bodies.length + cap_res.length
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\    return outer
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = empty_shapes_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);

    const caller_src =
        \\import run from "./inner"
        \\export type Input = void
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return run({ limit: 2 })
        \\}
    ;

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = caller_src },
        .{ .path = "inner.zx", .source = empty_shapes_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 10), out);
        \\}
    );
}

test "read-only shared loop fields pass while mixed read-only and mutated fields reject" {
    const allocator = std.testing.allocator;

    const readonly_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [2, 5]
        \\    return loop({ i: 0, a: xs, b: xs, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.acc += s.a[s.i] + s.b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const ro_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = readonly_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, ro_conflicts);

    try std.testing.expectEqual(@as(usize, 0), ro_conflicts.len);

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = readonly_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 14), out);
        \\}
    );

    const mixed_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [2, 5]
        \\    return loop({ i: 0, a: xs, b: xs, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.a[s.i] = 99
        \\            s.acc += s.b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const mixed_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = mixed_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, mixed_conflicts);

    try std.testing.expect(mixed_conflicts.len >= 1);
}

test "outer-live loop seed rejects implicit COW sharing" {
    const allocator = std.testing.allocator;

    const outer_live_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [1, 2]
        \\    const out = loop({ i: 0, buf: xs }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.buf[s.i] = s.i + 10
        \\            s.i += 1
        \\        },
        \\        return: s => s.buf
        \\    })
        \\    return out[0] + xs[0]
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = outer_live_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expect(conflicts.len >= 1);
}

test "loop-body introduced alias rejects when source stays live and passes when source is replaced" {
    const allocator = std.testing.allocator;

    const body_alias_live_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, a: [1, 2], b: [3, 4], acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.a = s.b
        \\            s.a[0] = 9
        \\            s.acc += s.b[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const live_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = body_alias_live_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, live_conflicts);

    try std.testing.expect(live_conflicts.len >= 1);

    const body_alias_dead_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\    return loop({ i: 0, a: [1, 2], b: [3, 4], acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (s.i == 0) {
        \\                s.a = s.b
        \\                s.b = empty
        \\            }
        \\            s.a[0] = 9 + s.i
        \\            s.acc += s.a[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const dead_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = body_alias_dead_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, dead_conflicts);

    try std.testing.expectEqual(@as(usize, 0), dead_conflicts.len);

    try runEmittedModulesTest(allocator, &.{
        .{ .path = "main.zx", .source = body_alias_dead_src },
    }, null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 19), out);
        \\}
    );
}

test "unreachable barrel caller does not poison shared helper uniqueness" {
    const allocator = std.testing.allocator;

    const helper_src =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.push(1).value
        \\}
    ;
    const reachable_src =
        \\import appendOne from "./helper"
        \\
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return appendOne(in.slice())
        \\}
    ;
    const dead_src =
        \\import appendOne from "./helper"
        \\
        \\export type Input = u64[]
        \\export type Output = {
        \\    res: u64[],
        \\    kept: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        res: appendOne(in),
        \\        kept: in
        \\    }
        \\}
    ;
    const barrel_src =
        \\export { default as deadCaller } from "./dead"
        \\export { default as reachableCaller } from "./reachable"
    ;
    const main_src =
        \\import { reachableCaller } from "./barrel"
        \\
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return reachableCaller(in)
        \\}
    ;

    const sources = [_]compiler.project.Source{
        .{ .path = "helper.zx", .source = helper_src },
        .{ .path = "reachable.zx", .source = reachable_src },
        .{ .path = "dead.zx", .source = dead_src },
        .{ .path = "barrel.zx", .source = barrel_src },
        .{ .path = "main.zx", .source = main_src },
    };

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &sources, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "pure concurrent external functions returning Vec preserve return_only readonly borrow" {
    const d_zx_src =
        \\export declare function loadVec(data: u8[], offset: u64): Vec<u8, 4> concurrent
    ;
    const zig_host_src =
        \\pub fn loadVec(data: []const u8, offset: u64) @Vector(4, u8) {
        \\    const i: usize = @intCast(offset);
        \\    return .{ data[i], data[i + 1], data[i + 2], data[i + 3] };
        \\}
    ;
    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = [1, 2, 3, 4]
        \\    const total = helper(buf)
        \\    const [next, _] = buf.push(5)
        \\
        \\    return total + next.length + next[4]
        \\}
    ;
    const helper_src =
        \\import host from "zig:host"
        \\
        \\export type Input = u8[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v = host.loadVec(in, 0)
        \\    const sum: u8 = v.reduce_add
        \\
        \\    return sum
        \\}
    ;

    try runEmittedModulesWithNativeTest(
        std.testing.allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "helper.zx", .source = helper_src },
        },
        &.{.{ .specifier = "zig:host", .path = "host.d.zx", .source = d_zx_src, .module = "host" }},
        .{ .name = "host", .source = zig_host_src },
        expectNoWeakenInEntry,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 20), out);
        \\}
        ,
    );
}

test "abi_state entry with capacity list and large record input calls helper with input" {
    const main_src =
        \\import compute from "./compute"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = compute({
        \\        a: [1, 2],
        \\        b: [3],
        \\        c: [4, 5, 6],
        \\        d: [7],
        \\        tag: 10,
        \\        flag: true
        \\    })
        \\
        \\    return out.length * 100 + out[0] + out[1]
        \\}
    ;
    const compute_src =
        \\import helper from "./helper"
        \\
        \\export type Input = {
        \\    a: u64[],
        \\    b: u64[],
        \\    c: u64[],
        \\    d: u64[],
        \\    tag: u64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const base = helper(in)
        \\    const out: u64[] = Array.withCapacity(in.a.length)
        \\
        \\    return loop({ i: 0, out }, {
        \\        while: s => s.i < in.a.length,
        \\        next: s => {
        \\            s.out = s.out.appendAssumeCapacity(in.a[s.i] + base)
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
    ;
    const helper_src =
        \\export type Input = {
        \\    a: u64[],
        \\    b: u64[],
        \\    c: u64[],
        \\    d: u64[],
        \\    tag: u64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return (in.flag ? in.tag : 0) + in.a.length + in.b.length + in.c.length + in.d.length
        \\}
    ;

    try runEmittedModulesTest(
        std.testing.allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "compute.zx", .source = compute_src },
            .{ .path = "helper.zx", .source = helper_src },
        },
        null,
        \\const std = @import("std");
        \\test "runtime output" {
        \\    const out = try entry.callValue(std.testing.allocator);
        \\    try std.testing.expectEqual(@as(u64, 237), out);
        \\}
        ,
    );
}

test "ownership conflict reports real nested tagged union field path and callee file" {
    const allocator = std.testing.allocator;
    const rx = @import("rx");
    const rx_analysis = @import("rx_analysis");

    const types_src =
        \\export type Inner = {
        \\    items: u64[]
        \\}
        \\
        \\export type Payload = {
        \\    inner?: Inner
        \\}
        \\
        \\export enum Request {
        \\    Empty,
        \\    Patch(Payload)
        \\}
    ;
    const mutate_src =
        \\import type { Payload } from "./types"
        \\
        \\export type Input = Payload
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    if (in.inner.is_not_null) {
        \\        return in.inner.items.push(1).value
        \\    }
        \\
        \\    return []
        \\}
    ;
    const wrap_src =
        \\import type { Payload } from "./types"
        \\
        \\export type Input = {
        \\    payload: Payload
        \\}
        \\
        \\export type Output = Payload
        \\
        \\export default function (in: Input): Output {
        \\    return in.payload
        \\}
    ;
    const linear_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Type from="mutate" as="M" />
        \\
        \\    <Args in={T.Request} out={M.Output} />
        \\
        \\    <Switch on={$in}>
        \\        <Case value={T.Request.Empty}>
        \\            <Return value={[]} />
        \\        </Case>
        \\
        \\        <Case value={T.Request.Patch}>
        \\            <Call fn="mutate" in={$in.Patch} />
        \\
        \\            <Return value={$ctx.mutate} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;
    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Type from="mutate" as="M" />
        \\
        \\    <Args in={T.Request} out={[T.Payload, M.Output]} />
        \\
        \\    <Switch on={$in}>
        \\        <Case value={T.Request.Empty}>
        \\            <Return value={[{ inner: null }, []]} />
        \\        </Case>
        \\
        \\        <Case value={T.Request.Patch}>
        \\            <Call fn="wrap" in={{ payload: $in.Patch }} />
        \\            <Call fn="mutate" in={$in.Patch} />
        \\
        \\            <Return value={[$ctx.wrap, $ctx.mutate]} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;

    var linear_parsed = try rx.parseXml(allocator, linear_rx);

    defer linear_parsed.deinit();

    try std.testing.expect(linear_parsed.value == .node);

    var linear_inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "linear.rx",
        .modules = &.{.{ .path = "linear.rx", .node = linear_parsed.value.node }},
        .sources = &.{
            .{ .path = "types.zx", .source = types_src },
            .{ .path = "mutate.zx", .source = mutate_src },
        },
    });

    defer linear_inferred.deinit();

    try std.testing.expect(linear_inferred.value == .contract);

    const linear_conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, allocator, linear_inferred.value.contract.program, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, linear_conflicts);

    try std.testing.expectEqual(@as(usize, 0), linear_conflicts.len);

    var parsed = try rx.parseXml(allocator, main_rx);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = &.{
            .{ .path = "types.zx", .source = types_src },
            .{ .path = "wrap.zx", .source = wrap_src },
            .{ .path = "mutate.zx", .source = mutate_src },
        },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, allocator, inferred.value.contract.program, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expect(conflicts.len >= 1);

    const formatted = try formatOwnershipConflictText(allocator, "main.rx", main_rx, conflicts);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "error[ownership-conflict]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "Patch") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "items") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "$in.field") == null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "(mutated inside '") != null);
}

test "ownership conflict reports real field name for optional struct projection" {
    const allocator = std.testing.allocator;

    const main_src =
        \\export type Inner = {
        \\    items: u64[]
        \\}
        \\
        \\export type Input = {
        \\    inner?: Inner
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.inner.is_not_null) {
        \\        const next = in.inner.items.push(1).value
        \\
        \\        return next[0] + in.inner.items[0]
        \\    }
        \\
        \\    return 0
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expect(conflicts.len >= 1);

    const formatted = try formatOwnershipConflictText(allocator, "main.zx", main_src, conflicts);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "error[ownership-conflict]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "items") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, ".field") == null);
}

comptime {
    _ = @import("loans/root.zig");
    _ = @import("reduce/root.zig");
    _ = @import("reduce/tuple.zig");
    _ = @import("reduce/receiver.zig");
}

test "a returned list snapshot survives with and push, including explicit copy" {
    const caller =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const res = pair(xs)
        \\    const updated = res.a.with(0, 99).push(4).value
        \\    const old = res.b[0]
        \\
        \\    const preserved = old[0] == 1 && old[1] == 2 && old[2] == 3
        \\    const changed = updated[0] == 99 && updated[3] == 4
        \\
        \\    return changed && old.length == 3 && preserved
        \\}
        \\
        \\function pair(xs: u64[]): { a: u64[], b: u64[][] } {
    ;

    const runner =
        \\const std = @import("std");
        \\test "original and updated contents" {
        \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = caller ++ "\n    return { a: xs, b: [xs] }\n}\n" },
    }, null, runner);

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = caller ++ "\n    return { a: xs, b: [copy(xs)] }\n}\n" },
    }, expectNoWeakenInEntry, runner);

    const deep =
        \\
        \\    const x1 = xs
        \\    const x2 = x1
        \\    const x3 = x2
        \\    const x4 = x3
        \\    const x5 = x4
        \\    const x6 = x5
        \\    const x7 = x6
        \\    const x8 = x7
        \\    const x9 = x8
        \\    const x10 = x9
        \\    const x11 = x10
        \\    const x12 = x11
        \\    const x13 = x12
        \\    const x14 = x13
        \\    const x15 = x14
        \\    const x16 = x15
        \\    const x17 = x16
        \\    const x18 = x17
        \\    const x19 = x18
        \\    const x20 = x19
        \\    return { a: x20, b: [x20] }
        \\}
        \\
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = caller ++ deep },
    }, null, runner);
}

test "a loop update preserves the state captured by a helper in an earlier iteration" {
    const prefix =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export type Snapshot = { xs: u64[], other: u64[] }
        \\export type Work = { state: Snapshot, frames: { snap: Snapshot[] }[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const work: Work = { state: { xs, other: [5] }, frames: [] }
        \\
        \\    return loop({ i: 0, w: work }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (s.i.is_zero) {
    ;

    const suffix =
        \\            } else {
        \\                s.w.state.xs = s.w.state.xs.with(0, 99)
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => {
        \\            const old = s.w.frames[0].snap[0].xs
        \\
        \\            const preserved = old[0] == 1 && old[1] == 2 && old[2] == 3
        \\
        \\            return s.w.state.xs[0] == 99 && old.length == 3 && preserved
        \\        }
        \\    })
        \\}
        \\
        \\function enter(w: Work): Work {
        \\    const frame = { snap: [w.state] }
        \\
        \\    return { ...w, frames: w.frames.push(frame).value }
        \\}
    ;

    const direct = prefix ++ "\n                s.w = enter(s.w)\n" ++ suffix;
    const wrapped = prefix ++ "\n                s.w = outer(s.w)\n" ++ suffix;
    const outer = "\nfunction outer(w: Work): Work { return enter(w) }\n";

    inline for (.{ direct, wrapped ++ outer }) |program| {
        try runEmittedModulesTest(std.testing.allocator, &.{
            .{ .path = "main.zx", .source = program },
        }, null,
            \\const std = @import("std");
            \\test "saved state" {
            \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
            \\}
        );
    }
}

test "a zero-argument constructor returns a list shared with its snapshot" {
    const program =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const res = make()
        \\    const updated = res.a.with(0, 99).push(4).value
        \\    const old = res.b[0]
        \\
        \\    return updated[0] == 99 && updated[3] == 4 && old.length == 3 && old[0] == 1
        \\}
        \\
        \\function make(): { a: u64[], b: u64[][] } {
        \\    const w: u64[] = Array.withCapacity(8)
        \\    const xs = w.appendSliceAssumeCapacity([1, 2, 3])
        \\
        \\    return { a: xs, b: [xs] }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = program },
    }, null,
        \\const std = @import("std");
        \\test "saved contents" {
        \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
        \\}
    );
}

test "saving and resetting state keeps the active list exclusive across loop iterations" {
    const program =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export type Snapshot = { xs: u64[], other: u64[] }
        \\export type Work = { state: Snapshot, frames: { snap: Snapshot[] }[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const work: Work = { state: { xs, other: [5] }, frames: [] }
        \\
        \\    return loop({ i: 0, w: work }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.w = maybeSave(s.w, s.i.is_zero)
        \\            s.w.state.xs = s.w.state.xs.push(99).value
        \\            s.i += 1
        \\        },
        \\        return: s => {
        \\            const old = s.w.frames[0].snap[0].xs
        \\
        \\            return old[0] == 1 && s.w.state.xs.length == 2 && s.w.state.xs[1] == 99
        \\        }
        \\    })
        \\}
        \\
        \\function maybeSave(w: Work, save: bool): Work {
        \\    if (save) {
        \\        const frame = { snap: [w.state] }
        \\
        \\        return { state: { xs: [], other: [] }, frames: w.frames.push(frame).value }
        \\    }
        \\
        \\    return w
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = program },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "saved contents" {
        \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
        \\}
    );
}

test "linear loop appends reuse transferred capacity and isolate shared callers" {
    const extend =
        \\export type Input = { state: { offsets: u64[] }, count: u64 }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, offsets: in.state.offsets }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.offsets = s.offsets.push(s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.offsets
        \\    })
        \\}
    ;

    const caller =
        \\import extend from "./extend"
        \\
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8192)
        \\    const offsets = buf.appendAssumeCapacity(42)
        \\
    ;

    const exclusive =
        \\    const result = extend({ state: { offsets }, count: 8191 })
        \\
        \\    return result.length == 8192 && result[0] == 42 && result[8191] == 8190
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = caller ++ exclusive },
        .{ .path = "extend.zx", .source = extend },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "room for the seed but not another 8192 elements" {
        \\    var storage: [120 * 1024]u8 = undefined;
        \\    var pool = std.heap.FixedBufferAllocator.init(&storage);
        \\
        \\    try std.testing.expect(try entry.callRawValue(pool.allocator()));
        \\}
    );

    const shared =
        \\    const result = extend({ state: { offsets }, count: 2 })
        \\    const sibling = offsets.push(99).value
        \\
        \\    const intact = sibling.length == 2 && sibling[0] == 42 && sibling[1] == 99
        \\
        \\    return intact && result[1] == 0 && result[2] == 1
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = caller ++ shared },
        .{ .path = "extend.zx", .source = extend },
    }, null,
        \\const std = @import("std");
        \\test "both append results survive" {
        \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
        \\}
    );
}

test "nested stack pushes retain the buffer returned by pop" {
    const program =
        \\export type Input = void
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const ids: u64[] = [1]
        \\
        \\    return loop({ ids, i: 0 }, {
        \\        while: s => s.i < 3 && s.ids.is_not_empty,
        \\        next: s => {
        \\            const popped = s.ids.pop()
        \\            const id = popped.part
        \\
        \\            s.ids = popped.value
        \\
        \\            if (id.is_not_null) {
        \\                const first = id + 1
        \\                const pushed = loop({ ids: s.ids, k: 0 }, {
        \\                    while: p => p.k < 2,
        \\                    next: p => {
        \\                        p.ids = p.ids.push(first + p.k).value
        \\                        p.k += 1
        \\                    }
        \\                })
        \\
        \\                s.ids = pushed.ids
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.ids
        \\    })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = program },
    }, expectNoWeakenInModulesAndEntry,
        \\const std = @import("std");
        \\test "stack order" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try entry.callRawValue(arena.allocator());
        \\    try std.testing.expectEqualSlices(u64, &.{ 2, 4, 6, 7 }, out);
        \\}
    );
}

test "snapshot before a loop append keeps the previous contents" {
    const program =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendAssumeCapacity(42)
        \\    const snap: u64[] = []
        \\
        \\    return loop({ xs, snap, i: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.snap = s.xs
        \\            s.xs = s.xs.push(s.i).value
        \\            s.xs = s.xs.with(0, s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => {
        \\            const saved = s.snap.length == 2 && s.snap[0] == 0 && s.snap[1] == 0
        \\
        \\            return saved && s.xs.length == 3 && s.xs[0] == 1
        \\        }
        \\    })
        \\}
    ;

    const Check = struct {
        fn snapshot(bundle: *const compiler.zig.ModuleBundle) !void {
            try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".xs).cap = 0") != null);
        }
    };

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = program },
    }, Check.snapshot,
        \\const std = @import("std");
        \\test "saved prefix" {
        \\    try std.testing.expect(try entry.callValue(std.testing.allocator));
        \\}
    );
}

test "spread overwriting a field does not report false subsequent-ref conflicts" {
    const allocator = std.testing.allocator;

    const owned_src =
        \\export type Box = { a: u64[], b: u64 }
        \\export type Input = void
        \\export type Output = Box
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(4)
        \\    const box: Box = { a: buf.appendAssumeCapacity(2), b: 3 }
        \\
        \\    return { ...box, a: box.a.push(1).value }
        \\}
    ;

    const owned_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = owned_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, owned_conflicts);

    try std.testing.expectEqual(@as(usize, 0), owned_conflicts.len);

    const borrowed_src =
        \\export type Box = { a: u64[], b: u64 }
        \\export type Input = { box: Box }
        \\export type Output = Box
        \\
        \\export default function (in: Input): Output {
        \\    return { ...in.box, a: in.box.a.appendAssumeCapacity(1) }
        \\}
    ;

    const borrowed_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = borrowed_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, borrowed_conflicts);

    try std.testing.expectEqual(@as(usize, 1), borrowed_conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Reason.borrowed_input, borrowed_conflicts[0].reason);

    const live_spread_src =
        \\export type Box = { a: u64[], b: u64 }
        \\export type Input = void
        \\export type Output = Box
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(4)
        \\    const box: Box = { a: buf.appendAssumeCapacity(2), b: 3 }
        \\    const pushed = box.a.push(1).value
        \\
        \\    return { ...box, b: pushed.length }
        \\}
    ;

    const live_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = live_spread_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, live_conflicts);

    try std.testing.expectEqual(@as(usize, 1), live_conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, live_conflicts[0].reason);
}

test "same-type map on borrowed input and spread struct passes strict ownership without copy" {
    const allocator = std.testing.allocator;

    const strict_src =
        \\export type Body = { types: u32[], lhs: u32[] }
        \\export type Input = { body: Body, symbols: u32[], mapped: u32?[] }
        \\export type Output = { body: Body, symbol_types: u32[] }
        \\
        \\export default function (in: Input): Output {
        \\    const { body, symbols, mapped } = in
        \\    const types = body.types.map(id => mapped[id] ?? id).value
        \\    const symbol_types = symbols.map(id => mapped[id] ?? id).value
        \\
        \\    return { body: { ...body, types }, symbol_types }
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = strict_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "imported recursive JsonMember slice parameter compiles without ownership panic" {
    const allocator = std.testing.allocator;

    const json_src =
        \\import json from "std:json"
        \\import { JsonValue } from "std:json"
        \\
        \\import type { JsonMember } from "std:json"
        \\
        \\export type Input = string
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const val = json.parse(in)
        \\
        \\    return match val {
        \\        JsonValue.Object(members) => extractDomRec(members),
        \\        _ => 0
        \\    }
        \\}
        \\
        \\function extractDomRec(members: JsonMember[]): u64 {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < members.length,
        \\        next: s => {
        \\            const item = members[s.i].value
        \\
        \\            s.acc += match item {
        \\                JsonValue.Null => 1,
        \\                JsonValue.Bool(b) => b ? 2 : 1,
        \\                JsonValue.Number(n) => n.is_finite ? 3 : 0,
        \\                JsonValue.String(str) => str.length,
        \\                JsonValue.Array(xs) => xs.length,
        \\                JsonValue.Object(inner) => inner.length
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = json_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "polonius early-exit borrow release via non-inlined view helper" {
    const allocator = std.testing.allocator;

    const pos_src =
        \\import bytes from "std:bytes"
        \\
        \\export type Input = { flag: bool }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const init: u64[] = Array.withCapacity(4)
        \\    const buf = init.appendAssumeCapacity(1)
        \\    const tag = "ok@".bytes
        \\    const view = getSlice(buf, tag)
        \\
        \\    if (in.flag) {
        \\        return view
        \\    }
        \\
        \\    return buf.appendAssumeCapacity(2)
        \\}
        \\
        \\function getSlice(xs: u64[], tag: u8[]): u64[] {
        \\    const count = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < tag.length,
        \\        next: s => {
        \\            const hit = bytes.indexOfScalar([tag, s.i, '@'])
        \\
        \\            if (hit.is_not_null) {
        \\                s.acc += 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const end = count < xs.length ? count : xs.length
        \\
        \\    return xs.slice(0, end)
        \\}
    ;

    const pos_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = pos_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, pos_conflicts);

    try std.testing.expectEqual(@as(usize, 0), pos_conflicts.len);

    const neg_src =
        \\import bytes from "std:bytes"
        \\
        \\export type Input = { flag: bool }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const init: u64[] = Array.withCapacity(4)
        \\    const buf = init.appendAssumeCapacity(1)
        \\    const tag = "ok@".bytes
        \\    const view = getSlice(buf, tag)
        \\
        \\    if (in.flag) {
        \\        return view
        \\    }
        \\
        \\    const next = buf.appendAssumeCapacity(2)
        \\
        \\    return next.push(view[0]).value
        \\}
        \\
        \\function getSlice(xs: u64[], tag: u8[]): u64[] {
        \\    const count = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < tag.length,
        \\        next: s => {
        \\            const hit = bytes.indexOfScalar([tag, s.i, '@'])
        \\
        \\            if (hit.is_not_null) {
        \\                s.acc += 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const end = count < xs.length ? count : xs.length
        \\
        \\    return xs.slice(0, end)
        \\}
    ;

    const neg_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = neg_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, neg_conflicts);

    try std.testing.expectEqual(@as(usize, 1), neg_conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Reason.shared_storage, neg_conflicts[0].reason);
}

test "field-disjoint non-inlined helper mutation allows sibling read without copy" {
    const allocator = std.testing.allocator;

    const pos_src =
        \\import bytes from "std:bytes"
        \\
        \\export type Pair = { a: u64[], b: u64[], tag: u8[] }
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a0: u64[] = Array.withCapacity(4)
        \\    const b0: u64[] = Array.withCapacity(4)
        \\    const p: Pair = {
        \\        a: a0.appendAssumeCapacity(10),
        \\        b: b0.appendAssumeCapacity(20),
        \\        tag: "a@".bytes
        \\    }
        \\    const next_b = bumpB(p)
        \\    const a_view = p.a
        \\
        \\    return a_view[0] + next_b.length
        \\}
        \\
        \\function bumpB(p: Pair): u64[] {
        \\    return loop({ i: 0, out: p.b }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const idx = bytes.indexOfScalar([p.tag, 0, '@'])
        \\            const v: u64 = idx ?? s.i
        \\
        \\            s.out = s.out.push(v).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
    ;

    const pos_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = pos_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, pos_conflicts);

    try std.testing.expectEqual(@as(usize, 0), pos_conflicts.len);

    const neg_src =
        \\import bytes from "std:bytes"
        \\
        \\export type Pair = { a: u64[], b: u64[], tag: u8[] }
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a0: u64[] = Array.withCapacity(4)
        \\    const b0: u64[] = Array.withCapacity(4)
        \\    const p: Pair = {
        \\        a: a0.appendAssumeCapacity(10),
        \\        b: b0.appendAssumeCapacity(20),
        \\        tag: "a@".bytes
        \\    }
        \\    const next_a = bumpB(p)
        \\    const a_view = p.a
        \\
        \\    return a_view[0] + next_a.length
        \\}
        \\
        \\function bumpB(p: Pair): u64[] {
        \\    return loop({ i: 0, out: p.a }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const idx = bytes.indexOfScalar([p.tag, 0, '@'])
        \\            const v: u64 = idx ?? s.i
        \\
        \\            s.out = s.out.push(v).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
    ;

    const neg_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = neg_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, neg_conflicts);

    try std.testing.expectEqual(@as(usize, 1), neg_conflicts.len);
}

test "cross-private-helper linear exclusivity loop passthrough without copy" {
    const allocator = std.testing.allocator;

    const scan_src =
        \\import bytes from "std:bytes"
        \\
        \\export type Hit = {
        \\    doc: u64,
        \\    offset: u64,
        \\    length: u64
        \\}
        \\export type Input = {
        \\    docs: u8[][],
        \\    pat: u8[]
        \\}
        \\export type Output = Hit[]
        \\
        \\export default function (in: Input): Output {
        \\    return scanAll(in.docs, in.pat)
        \\}
        \\
        \\function scanAll(docs: u8[][], pat: u8[]): Hit[] {
        \\    const out0: Hit[] = []
        \\
        \\    if (pat.is_empty) {
        \\        return out0
        \\    }
        \\
        \\    return loop({ i: 0, out: out0 }, {
        \\        while: s => s.i < docs.length,
        \\        next: s => {
        \\            s.out = scanExact(
        \\                docs[s.i],
        \\                s.i,
        \\                pat,
        \\                s.out
        \\            )
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
        \\
        \\function scanExact(
        \\    txt: u8[],
        \\    doc: u64,
        \\    pat: u8[],
        \\    hits0: Hit[]
        \\): Hit[] {
        \\    if (pat.is_empty) {
        \\        return hits0
        \\    }
        \\
        \\    return loop({ at: 0, hits: hits0, done: false }, {
        \\        while: s => !s.done && pat.length <= txt.length - s.at,
        \\        next: s => {
        \\            const found = bytes.indexOfSlice([txt, s.at, pat])
        \\
        \\            if (found.is_null) {
        \\                s.done = true
        \\            } else {
        \\                const f: u64 = found
        \\
        \\                s.hits = s.hits.push({
        \\                    doc,
        \\                    offset: f,
        \\                    length: pat.length
        \\                }).value
        \\                s.at = f + pat.length
        \\            }
        \\        },
        \\        return: s => s.hits
        \\    })
        \\}
    ;

    const conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = scan_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    try std.testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "DX-38: aliased struct spread overwriting mutated field passes and whole-struct escape fails" {
    const allocator = std.testing.allocator;

    const pos_src =
        \\export type Box = { a: u64[], b: u64 }
        \\export type Input = void
        \\export type Output = Box
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(4)
        \\    const box: Box = { a: buf.appendAssumeCapacity(2), b: 3 }
        \\    const r = box
        \\    const next = r.a.push(1).value
        \\
        \\    return { ...r, a: next }
        \\}
    ;

    const pos_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = pos_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, pos_conflicts);

    try std.testing.expectEqual(@as(usize, 0), pos_conflicts.len);

    const neg_src =
        \\export type Box = { a: u64[], b: u64 }
        \\export type Input = void
        \\export type Output = { orig: Box, next: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(4)
        \\    const box: Box = { a: buf.appendAssumeCapacity(2), b: 3 }
        \\    const next = box.a.push(1).value
        \\
        \\    return { orig: box, next }
        \\}
    ;

    const neg_conflicts = try collectOwnershipConflictsForEntry(allocator, &.{
        .{ .path = "main.zx", .source = neg_src },
    }, "main.zx");

    defer compiler.loop_copy.deinitWarnings(allocator, neg_conflicts);

    try std.testing.expectEqual(@as(usize, 1), neg_conflicts.len);
    try std.testing.expectEqual(compiler.loop_copy.Reason.subsequent_ref, neg_conflicts[0].reason);
}
