const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const options = @import("options");
const Code = @FieldType(compiler.Diagnostic, "code");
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
    entry_effects: [][]const u8,
    fn count(self: RxReport, sub: []const u8) usize {
        var hits: usize = 0;

        for (self.fn_names) |name| {
            if (std.mem.indexOf(u8, name, sub) != null) hits += 1;
        }

        return hits;
    }
    fn hasEffect(self: RxReport, want: []const u8) bool {
        for (self.entry_effects) |got| {
            if (std.mem.eql(u8, want, got)) return true;
        }

        return false;
    }

    fn dumpNames(self: RxReport) void {
        for (self.fn_names, 0..) |name, i| {
            std.debug.print("fn[{d}]: {s}\n", .{ i, name });
        }
    }

    fn dumpEffects(self: RxReport) void {
        std.debug.print("entry effects:", .{});

        for (self.entry_effects) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n", .{});
    }

    fn deinit(self: RxReport, allocator: std.mem.Allocator) void {
        self.bundle.deinit(allocator);

        for (self.fn_names) |name| allocator.free(name);

        allocator.free(self.fn_names);
        for (self.entry_effects) |name| allocator.free(name);

        allocator.free(self.entry_effects);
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

fn matchesAnyIgnoreCase(haystack: []const u8, needles: []const []const u8) bool {
    for (needles) |needle| {
        if (containsIgnoreCase(haystack, needle)) return true;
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

fn checkEffectRow(
    entry: []const u8,
    actual: []const []const u8,
    expected: []const []const u8,
) !void {
    if (expected.len != actual.len) {
        std.debug.print("effect count mismatch for {s}: expected {d}, got {d}\n", .{
            entry,
            expected.len,
            actual.len,
        });

        std.debug.print("  expected:", .{});

        for (expected) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n  actual:", .{});

        for (actual) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n", .{});
    }

    try std.testing.expectEqual(expected.len, actual.len);

    for (expected) |want| {
        var found = false;

        for (actual) |got| {
            if (std.mem.eql(u8, want, got)) {
                found = true;

                break;
            }
        }

        if (!found) std.debug.print("missing expected effect '{s}' in {s}\n", .{ want, entry });

        try std.testing.expect(found);
    }
}

fn compileAndCheckEffects(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
    expected_entry_effects: []const []const u8,
) !CompiledBundle {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = entry,
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected compile diagnostic ({s} at {s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), entry, result.value.diagnostic.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(result.value == .ir);

    const bundle = try emitValidatedBundle(allocator, result.value.ir);

    errdefer bundle.deinit(allocator);

    var effects = try compiler.inferEffects(allocator, result.value.ir);

    defer effects.deinit();

    try checkEffectRow(entry, effects.entry, expected_entry_effects);

    return bundle;
}

fn expectProjectDiagnostic(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
    expected_code: ?Code,
    expected_any_substrs: []const []const u8,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = entry,
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic for entry '{s}', but compiled cleanly\n", .{entry});

        return error.TestExpectedDiagnostic;
    }

    const issue = result.value.diagnostic;

    if (expected_code) |code| {
        if (issue.code != code) {
            std.debug.print("diagnostic code mismatch for '{s}': expected {s}, got {s} ({s})\n", .{
                entry,
                @tagName(code),
                @tagName(issue.code),
                issue.message,
            });
        }

        try std.testing.expectEqual(code, issue.code);
    }

    if (expected_any_substrs.len != 0 and !matchesAnyIgnoreCase(issue.message, expected_any_substrs)) {
        std.debug.print("diagnostic message mismatch for '{s}': expected one of {any}, got '{s}' ({s})\n", .{
            entry,
            expected_any_substrs,
            issue.message,
            @tagName(issue.code),
        });

        return error.TestExpectedDiagnosticMessage;
    }
}

fn runGeneratedRunner(
    allocator: std.mem.Allocator,
    bundle: CompiledBundle,
    runner_code: []const u8,
    uses_sys: bool,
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

    const std_arg = try std.fmt.allocPrint(allocator, "-Mzxc_standard={s}", .{options.std_root_path});

    defer allocator.free(std_arg);

    const sha256_arg = try std.fmt.allocPrint(allocator, "-Msha256_backend={s}", .{options.sha256_backend_path});

    defer allocator.free(sha256_arg);

    const bytes_arg = try std.fmt.allocPrint(allocator, "-Mbytes_backend={s}", .{options.bytes_backend_path});

    defer allocator.free(bytes_arg);

    const sys_argv = [_][]const u8{
        "zig",
        "test",
        "--dep",
        "gen",
        "--dep",
        "zxc_abi",
        runner_arg,
        "--dep",
        "zxc_abi",
        "--dep",
        "zxc_standard",
        gen_arg,
        abi_arg,
        "--dep",
        "zxc_abi",
        "--dep",
        "sha256_backend",
        "--dep",
        "bytes_backend",
        std_arg,
        sha256_arg,
        bytes_arg,
    };

    const plain_argv = [_][]const u8{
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

    const argv: []const []const u8 = if (uses_sys) &sys_argv else &plain_argv;

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv,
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

    var effects = try compiler.inferEffects(allocator, contract.program);

    defer effects.deinit();

    const eff_copy = try allocator.alloc([]const u8, effects.entry.len);
    var eff_filled: usize = 0;

    errdefer {
        for (eff_copy[0..eff_filled]) |item| allocator.free(item);

        allocator.free(eff_copy);
    }

    for (effects.entry, 0..) |item, i| {
        eff_copy[i] = try allocator.dupe(u8, item);
        eff_filled += 1;
    }

    return .{
        .bundle = bundle,
        .fn_names = names,
        .entry_effects = eff_copy,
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

test "FS-3a 1: namespace, named, and keyword-aliased export capability member compile and execute" {
    const allocator = std.testing.allocator;

    const read_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 10
        \\}
    ;

    const log_error_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in * 3 + 1
        \\}
    ;

    const cap_zx =
        \\import read from "./read"
        \\import logError from "./log_error"
        \\
        \\export capability SampleCap {
        \\    read,
        \\    error: logError
        \\}
    ;

    const main_zx =
        \\import cap from "./cap"
        \\import { read } from "./cap"
        \\
        \\export type Input = {
        \\    a: u32,
        \\    b: u32,
        \\    c: u32
        \\}
        \\
        \\export type Output = {
        \\    via_ns: u32,
        \\    via_alias: u32,
        \\    via_named: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        via_ns: cap.read(in.a),
        \\        via_alias: cap.error(in.b),
        \\        via_named: read(in.c)
        \\    }
        \\}
    ;

    const bundle = try compileAndCheckEffects(
        allocator,
        "app/main.zx",
        &.{
            .{ .path = "app/read.zx", .source = read_zx },
            .{ .path = "app/log_error.zx", .source = log_error_zx },
            .{ .path = "app/cap.zx", .source = cap_zx },
            .{ .path = "app/main.zx", .source = main_zx },
        },
        &.{"sample_cap"},
    );

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "source capability basic dispatch" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .a = 5,
        \\        .b = 4,
        \\        .c = 7,
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u32, 15), out.via_ns);
        \\    try std.testing.expectEqual(@as(u32, 13), out.via_alias);
        \\    try std.testing.expectEqual(@as(u32, 17), out.via_named);
        \\}
    ;

    try runGeneratedRunner(allocator, bundle, runner_code, false);
}

test "FS-3a 2: privileged source capability seals sys_io effect behind public capability name" {
    const allocator = std.testing.allocator;

    const fake_read_zx =
        \\import sysIo from "std:sys/io"
        \\
        \\export type Input = string
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return sysIo.readFile({ path: in, max_bytes: 1024 })
        \\}
    ;

    const fake_fs_zx =
        \\import read from "./read"
        \\
        \\export capability FakeFs {
        \\    read
        \\}
    ;

    const main_zx =
        \\import fakeFs from "../std/src/fake_fs/main"
        \\
        \\export type Input = string
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return fakeFs.read(in)
        \\}
    ;

    const bundle = try compileAndCheckEffects(
        allocator,
        "app/main.zx",
        &.{
            .{ .path = "std/src/fake_fs/read.zx", .source = fake_read_zx },
            .{ .path = "std/src/fake_fs/main.zx", .source = fake_fs_zx },
            .{ .path = "app/main.zx", .source = main_zx },
        },
        &.{"fake_fs"},
    );

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "sealed FakeFs runtime read" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "note.txt", .data = "fs3a-sealed" });
        \\    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const note_path = try std.fs.path.join(a, &.{ root, "note.txt" });
        \\
        \\    const content = try gen.executeIn(a, note_path, std.testing.io);
        \\    try std.testing.expectEqualStrings("fs3a-sealed", content);
        \\}
    ;

    try runGeneratedRunner(allocator, bundle, runner_code, true);
}

test "FS-3a 3: purity isolation rejects source capability calls inside private pure helper" {
    const allocator = std.testing.allocator;

    const add_ten_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 10
        \\}
    ;

    const cap_zx =
        \\import addTen from "./add_ten"
        \\
        \\export capability PureCap {
        \\    addTen
        \\}
    ;

    const bad_caller_zx =
        \\import cap from "./cap"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return pureHelper(in)
        \\}
        \\
        \\function pureHelper(x: u32): u32 {
        \\    return cap.addTen(x)
        \\}
    ;

    try expectProjectDiagnostic(
        allocator,
        "app/bad.zx",
        &.{
            .{ .path = "app/add_ten.zx", .source = add_ten_zx },
            .{ .path = "app/cap.zx", .source = cap_zx },
            .{ .path = "app/bad.zx", .source = bad_caller_zx },
        },
        null,
        &.{"private pure functions cannot perform capability effects"},
    );

    const ok_caller_zx =
        \\import cap from "./cap"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return cap.addTen(in)
        \\}
    ;

    const bundle = try compileAndCheckEffects(
        allocator,
        "app/ok.zx",
        &.{
            .{ .path = "app/add_ten.zx", .source = add_ten_zx },
            .{ .path = "app/cap.zx", .source = cap_zx },
            .{ .path = "app/ok.zx", .source = ok_caller_zx },
        },
        &.{"pure_cap"},
    );

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "capability consumer executes pure-body capability method" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u32, 33), try gen.executeIn(arena.allocator(), 23));
        \\}
    ;

    try runGeneratedRunner(allocator, bundle, runner_code, false);
}

test "FS-3a 4: capability-typed parameter passing and export hook compile, infer effects, and execute" {
    const allocator = std.testing.allocator;

    const ping_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 42
        \\}
    ;

    const my_cap_zx =
        \\import ping from "./ping"
        \\
        \\export capability MyCap {
        \\    ping
        \\}
        \\
        \\export hook useMyCap(): MyCap
    ;

    const ping_via_param_zx =
        \\import type { MyCap } from "./my_cap"
        \\
        \\export type Input = MyCap
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.ping(7)
        \\}
    ;

    const main_zx =
        \\import { useMyCap } from "./my_cap"
        \\import pingViaParam from "./ping_via_param"
        \\
        \\export type Input = u32
        \\
        \\export type Output = {
        \\    from_hook: u32,
        \\    from_param: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const cap = useMyCap()
        \\
        \\    return {
        \\        from_hook: cap.ping(in),
        \\        from_param: pingViaParam(cap)
        \\    }
        \\}
    ;

    const bundle = try compileAndCheckEffects(
        allocator,
        "app/main.zx",
        &.{
            .{ .path = "app/ping.zx", .source = ping_zx },
            .{ .path = "app/my_cap.zx", .source = my_cap_zx },
            .{ .path = "app/ping_via_param.zx", .source = ping_via_param_zx },
            .{ .path = "app/main.zx", .source = main_zx },
        },
        &.{"my_cap"},
    );

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "export hook and capability-typed param runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), 8);
        \\
        \\    try std.testing.expectEqual(@as(u32, 50), out.from_hook);
        \\    try std.testing.expectEqual(@as(u32, 49), out.from_param);
        \\}
    ;

    try runGeneratedRunner(allocator, bundle, runner_code, false);
}

test "FS-3a 5: RX Provider statically replaces source capability methods, hooks, and transitive calls without leaking sys_io" {
    const allocator = std.testing.allocator;

    const real_ping_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
    ;

    const real_time_zx =
        \\import sysIo from "std:sys/io"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return sysIo.monotonicNs()
        \\}
    ;

    const my_cap_zx =
        \\import ping from "./ping"
        \\import readTime from "./read_time"
        \\
        \\export capability MyCap {
        \\    ping,
        \\    readTime
        \\}
        \\
        \\export hook useMyCap(): MyCap
    ;

    const mock_ping_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1000
        \\}
    ;

    const mock_time_zx =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return 7777
        \\}
    ;

    const mock_cap_zx =
        \\export { default as ping } from "./mock_ping"
        \\export { default as readTime } from "./mock_time"
    ;

    const direct_caller_zx =
        \\import myCap from "../std/src/provider_cap/my_cap"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return myCap.readTime() + myCap.ping(in)
        \\}
    ;

    const helper_caller_zx =
        \\import directCaller from "./direct_caller"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return directCaller(in)
        \\}
    ;

    const hook_caller_zx =
        \\import { useMyCap } from "../std/src/provider_cap/my_cap"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useMyCap().ping(in)
        \\}
    ;

    const pure_add_zx =
        \\export type Input = u32
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 5
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Provider capability="my_cap" with="mock_cap" />
        \\    <Call fn="direct_caller" in={$in} />
        \\    <Call fn="helper_caller" in={$in} />
        \\    <Call fn="hook_caller" in={$in} />
        \\    <Call fn="pure_add" in={$in} />
        \\    <Return value={$ctx.direct_caller + $ctx.helper_caller + $ctx.hook_caller + $ctx.pure_add} />
        \\</Module>
    ;

    const report = try compileRxMulti(
        allocator,
        "app/main.rx",
        &.{.{ .path = "app/main.rx", .text = main_rx }},
        &.{
            .{ .path = "std/src/provider_cap/ping.zx", .source = real_ping_zx },
            .{ .path = "std/src/provider_cap/read_time.zx", .source = real_time_zx },
            .{ .path = "std/src/provider_cap/my_cap.zx", .source = my_cap_zx },
            .{ .path = "app/mock_ping.zx", .source = mock_ping_zx },
            .{ .path = "app/mock_time.zx", .source = mock_time_zx },
            .{ .path = "app/mock_cap.zx", .source = mock_cap_zx },
            .{ .path = "app/direct_caller.zx", .source = direct_caller_zx },
            .{ .path = "app/helper_caller.zx", .source = helper_caller_zx },
            .{ .path = "app/hook_caller.zx", .source = hook_caller_zx },
            .{ .path = "app/pure_add.zx", .source = pure_add_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("direct_caller.zx::__cap_") == 0 or
        report.count("hook_caller.zx::__cap_") == 0 or
        std.mem.indexOf(u8, report.bundle.source, "1000") == null or
        std.mem.indexOf(u8, report.bundle.source, "7777") == null)
    {
        report.dumpNames();
        report.dumpEffects();
    }

    try std.testing.expect(report.count("direct_caller.zx::__cap_") >= 1);
    try std.testing.expect(report.count("hook_caller.zx::__cap_") >= 1);
    try std.testing.expectEqual(@as(usize, 0), report.count("pure_add.zx::__cap_"));
    try std.testing.expect(!report.hasEffect("sys_io"));
    try std.testing.expect(std.mem.indexOf(u8, report.bundle.source, "1000") != null);
    try std.testing.expect(std.mem.indexOf(u8, report.bundle.source, "7777") != null);

    // Negative 1: mock missing method
    try expectRxDiagnosticMulti(
        allocator,
        "app/main.rx",
        &.{.{
            .path = "app/main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="my_cap" with="mock_incomplete" />
            \\    <Call fn="direct_caller" in={1} />
            \\    <Return value={$ctx.direct_caller} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "std/src/provider_cap/ping.zx", .source = real_ping_zx },
            .{ .path = "std/src/provider_cap/read_time.zx", .source = real_time_zx },
            .{ .path = "std/src/provider_cap/my_cap.zx", .source = my_cap_zx },
            .{ .path = "app/mock_ping.zx", .source = mock_ping_zx },
            .{
                .path = "app/mock_incomplete.zx",
                .source =
                \\export { default as ping } from "./mock_ping"
                ,
            },
            .{ .path = "app/direct_caller.zx", .source = direct_caller_zx },
        },
        "capability",
        "missing method 'readTime'",
    );

    // Negative 2: mock signature mismatch
    try expectRxDiagnosticMulti(
        allocator,
        "app/main.rx",
        &.{.{
            .path = "app/main.rx",
            .text =
            \\<Module>
            \\    <Provider capability="my_cap" with="mock_bad_sig" />
            \\    <Call fn="direct_caller" in={1} />
            \\    <Return value={$ctx.direct_caller} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "std/src/provider_cap/ping.zx", .source = real_ping_zx },
            .{ .path = "std/src/provider_cap/read_time.zx", .source = real_time_zx },
            .{ .path = "std/src/provider_cap/my_cap.zx", .source = my_cap_zx },
            .{
                .path = "app/mock_bad_ping.zx",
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
            .{ .path = "app/mock_time.zx", .source = mock_time_zx },
            .{
                .path = "app/mock_bad_sig.zx",
                .source =
                \\export { default as ping } from "./mock_bad_ping"
                \\export { default as readTime } from "./mock_time"
                ,
            },
            .{ .path = "app/direct_caller.zx", .source = direct_caller_zx },
        },
        "type_mismatch",
        "incompatible type signature",
    );
}

test "FS-3a 6: negative syntax and semantic checks for export capability and export hook" {
    const allocator = std.testing.allocator;

    const valid_ping_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
    ;

    const valid_cap_zx =
        \\import ping from "./ping"
        \\
        \\export capability MyCap {
        \\    ping
        \\}
    ;

    // 1. Direct import of internal __zx_cap_* symbol is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/main.zx",
        &.{
            .{ .path = "app/ping.zx", .source = valid_ping_zx },
            .{ .path = "app/my_cap.zx", .source = valid_cap_zx },
            .{
                .path = "app/main.zx",
                .source =
                \\import { __zx_cap_MyCap__ping } from "./my_cap"
                \\
                \\export type Input = u32
                \\
                \\export type Output = u32
                \\
                \\export default function (in: Input): Output {
                \\    return __zx_cap_MyCap__ping(in)
                \\}
                ,
            },
        },
        null,
        &.{ "__zx_cap_", "reserved", "internal", "capability methods cannot be imported directly" },
    );

    // 2. Empty export capability {} is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/empty.zx",
        &.{.{
            .path = "app/empty.zx",
            .source =
            \\export capability Empty {}
            \\
            \\export type Input = u32
            \\
            \\export type Output = u32
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        }},
        null,
        &.{ "empty", "member", "at least one", "capability" },
    );

    // 3. Payload syntax on capability member is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/payload.zx",
        &.{
            .{ .path = "app/ping.zx", .source = valid_ping_zx },
            .{
                .path = "app/payload.zx",
                .source =
                \\import ping from "./ping"
                \\
                \\export capability BadPayload {
                \\    ping(u32)
                \\}
                ,
            },
        },
        null,
        &.{ "payload", "capability", "expected" },
    );

    // 4. Non-use* hook name is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/bad_hook_name.zx",
        &.{
            .{ .path = "app/ping.zx", .source = valid_ping_zx },
            .{
                .path = "app/bad_hook_name.zx",
                .source =
                \\import ping from "./ping"
                \\
                \\export capability MyCap {
                \\    ping
                \\}
                \\
                \\export hook getMyCap(): MyCap
                ,
            },
        },
        null,
        &.{ "use", "hook" },
    );

    // 5. Hook returning non-capability type is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/bad_hook_ret.zx",
        &.{.{
            .path = "app/bad_hook_ret.zx",
            .source =
            \\export hook useBad(): u32
            \\
            \\export type Input = u32
            \\
            \\export type Output = u32
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        }},
        null,
        &.{ "capability", "hook", "return" },
    );

    // 6a. Missing member target is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/missing_target.zx",
        &.{.{
            .path = "app/missing_target.zx",
            .source =
            \\export capability BadMissing {
            \\    missingFn
            \\}
            ,
        }},
        null,
        &.{ "missing", "not found", "undefined", "unknown", "callable", "function" },
    );

    // 6b. Non-callable member target is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/non_callable_target.zx",
        &.{.{
            .path = "app/non_callable_target.zx",
            .source =
            \\export type NotFn = u32
            \\
            \\export capability BadTarget {
            \\    ping: NotFn
            \\}
            ,
        }},
        null,
        &.{ "missing", "not found", "undefined", "unknown", "callable", "function" },
    );

    // 7. Duplicate member name is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/dup_member.zx",
        &.{
            .{ .path = "app/ping.zx", .source = valid_ping_zx },
            .{ .path = "app/ping_alt.zx", .source = valid_ping_zx },
            .{
                .path = "app/dup_member.zx",
                .source =
                \\import ping from "./ping"
                \\import pingAlt from "./ping_alt"
                \\
                \\export capability DupCap {
                \\    ping,
                \\    ping: pingAlt
                \\}
                ,
            },
        },
        null,
        &.{ "duplicate", "already" },
    );

    // 8. Single function bound to two capability methods is rejected
    try expectProjectDiagnostic(
        allocator,
        "app/multi_bind.zx",
        &.{
            .{ .path = "app/shared.zx", .source = valid_ping_zx },
            .{
                .path = "app/multi_bind.zx",
                .source =
                \\import shared from "./shared"
                \\
                \\export capability TwoCap {
                \\    first: shared,
                \\    second: shared
                \\}
                ,
            },
        },
        null,
        &.{ "already", "multiple", "more than one", "two", "bound", "duplicate" },
    );
}

test "FS-3a 7: coexist module (capability + hook + default) and barrel module (capability + hook only)" {
    const allocator = std.testing.allocator;

    const scale_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in * 2
        \\}
    ;

    const bump_zx =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in + 3
        \\}
    ;

    const coexist_zx =
        \\import scale from "./scale"
        \\
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export capability CoexistCap {
        \\    scale
        \\}
        \\
        \\export hook useCoexistCap(): CoexistCap
        \\
        \\export default function (in: Input): Output {
        \\    return match in {
        \\        0 => 100,
        \\        _ => in + 1
        \\    }
        \\}
    ;

    const barrel_zx =
        \\import bump from "./bump"
        \\
        \\export capability BarrelCap {
        \\    bump
        \\}
        \\
        \\export hook useBarrelCap(): BarrelCap
    ;

    const main_zx =
        \\import runDefault from "./coexist"
        \\import { useCoexistCap } from "./coexist"
        \\import barrelCap from "./barrel"
        \\import { useBarrelCap } from "./barrel"
        \\
        \\export type Input = u32
        \\
        \\export type Output = {
        \\    default_val: u32,
        \\    coexist_hook: u32,
        \\    barrel_ns: u32,
        \\    barrel_hook: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        default_val: runDefault(in),
        \\        coexist_hook: useCoexistCap().scale(in + 1),
        \\        barrel_ns: barrelCap.bump(in),
        \\        barrel_hook: useBarrelCap().bump(in + 2)
        \\    }
        \\}
    ;

    const bundle = try compileAndCheckEffects(
        allocator,
        "app/main.zx",
        &.{
            .{ .path = "app/scale.zx", .source = scale_zx },
            .{ .path = "app/bump.zx", .source = bump_zx },
            .{ .path = "app/coexist.zx", .source = coexist_zx },
            .{ .path = "app/barrel.zx", .source = barrel_zx },
            .{ .path = "app/main.zx", .source = main_zx },
        },
        &.{ "coexist_cap", "barrel_cap" },
    );

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "coexist and barrel source capability modules" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), 5);
        \\
        \\    try std.testing.expectEqual(@as(u32, 6), out.default_val);
        \\    try std.testing.expectEqual(@as(u32, 12), out.coexist_hook);
        \\    try std.testing.expectEqual(@as(u32, 8), out.barrel_ns);
        \\    try std.testing.expectEqual(@as(u32, 10), out.barrel_hook);
        \\}
    ;

    try runGeneratedRunner(allocator, bundle, runner_code, false);
}

test "DX-8: user enum with member named 'capability' cannot spoof a capability type" {
    const fake_zx =
        \\export enum FakeCap {
        \\    capability
        \\}
        \\
        \\export hook useFake(): FakeCap
        \\
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    ;

    try expectProjectDiagnostic(
        std.testing.allocator,
        "app/fake.zx",
        &.{.{ .path = "app/fake.zx", .source = fake_zx }},
        .contract,
        &.{"export hook must return a capability type"},
    );
}

test "DX-10: cross-module same-name user capabilities disambiguate methods and reject cross-dispatch" {
    const allocator = std.testing.allocator;

    const base = [_]compiler.project.Source{
        .{ .path = "app/ping_a.zx", .source = "export type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in + 10 }\n" },
        .{ .path = "app/ping_b.zx", .source = "export type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in + 20 }\n" },
        .{ .path = "app/only_a.zx", .source = "export type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in + 100 }\n" },
        .{ .path = "app/only_b.zx", .source = "export type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in + 200 }\n" },
        .{ .path = "app/cap_a.zx", .source = "import ping from \"./ping_a\"\nimport onlyA from \"./only_a\"\nexport capability Foo { ping, onlyA }\nexport hook useFoo(): Foo\n" },
        .{ .path = "app/cap_b.zx", .source = "import ping from \"./ping_b\"\nimport onlyB from \"./only_b\"\nexport capability Foo { ping, onlyB }\nexport hook useFoo(): Foo\n" },
    };
    const main_zx =
        "import { useFoo as useFooA } from \"./cap_a\"\nimport { useFoo as useFooB } from \"./cap_b\"\n" ++
        "import type { Foo as FooA } from \"./cap_a\"\nimport type { Foo as FooB } from \"./cap_b\"\n" ++

        "export type Input = u32\nexport type Output = { pa: u32, pb: u32, oa: u32, ob: u32 }\n" ++
        "export default function (in: Input): Output { const a: FooA = useFooA()\n const b: FooB = useFooB()\n return { pa: a.ping(in), pb: b.ping(in), oa: a.onlyA(in), ob: b.onlyB(in) } }\n";

    const bad_zx =
        "import { useFoo as useFooA } from \"./cap_a\"\nimport { useFoo as useFooB } from \"./cap_b\"\n" ++
        "export type Input = u32\nexport type Output = u32\n" ++
        "export default function (in: Input): Output { const a = useFooA()\n const b = useFooB()\n return a.onlyB(in) + b.ping(in) }\n";

    const bundle = try compileAndCheckEffects(allocator, "app/main.zx", &(base ++ [_]compiler.project.Source{.{ .path = "app/main.zx", .source = main_zx }}), &.{"foo"});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(allocator, bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\test "same-name user capabilities dispatch cleanly" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 5);
        \\    try std.testing.expectEqual(@as(u32, 15), out.pa);
        \\    try std.testing.expectEqual(@as(u32, 25), out.pb);
        \\    try std.testing.expectEqual(@as(u32, 105), out.oa);
        \\    try std.testing.expectEqual(@as(u32, 205), out.ob);
        \\}
    , false);

    try expectProjectDiagnostic(allocator, "app/bad.zx", &(base ++ [_]compiler.project.Source{.{ .path = "app/bad.zx", .source = bad_zx }}), .name, &.{"unknown capability method"});
}
