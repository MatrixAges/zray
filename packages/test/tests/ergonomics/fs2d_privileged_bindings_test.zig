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

fn compileProjectBundle(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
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

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        std.debug.print("invalid IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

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

fn expectInferredEffects(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
    expected_entry_effects: []const []const u8,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = entry,
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected compile diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.ir) == null);

    var effects = try compiler.inferEffects(allocator, result.value.ir);

    defer effects.deinit();

    if (expected_entry_effects.len != effects.entry.len) {
        std.debug.print("effect count mismatch for {s}: expected {d}, got {d}\n", .{
            entry,
            expected_entry_effects.len,
            effects.entry.len,
        });

        std.debug.print("  expected:", .{});

        for (expected_entry_effects) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n  actual:", .{});

        for (effects.entry) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n", .{});
    }

    try std.testing.expectEqual(expected_entry_effects.len, effects.entry.len);

    for (expected_entry_effects) |want| {
        var found = false;

        for (effects.entry) |got| {
            if (std.mem.eql(u8, want, got)) {
                found = true;

                break;
            }
        }

        if (!found) std.debug.print("missing expected effect '{s}' in {s}\n", .{ want, entry });

        try std.testing.expect(found);
    }

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

    defer bundle.deinit(allocator);

    const zcode = try allocator.allocSentinel(u8, bundle.source.len, 0);

    defer allocator.free(zcode);
    @memcpy(zcode, bundle.source);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }
}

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

fn expectProjectDiagnostic(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
    expected_code: ?Code,
    expected_substrs: []const []const u8,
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

    for (expected_substrs) |sub| {
        if (!containsIgnoreCase(issue.message, sub)) {
            std.debug.print("diagnostic message mismatch for '{s}': missing '{s}' in '{s}'\n", .{
                entry,
                sub,
                issue.message,
            });

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

fn runGeneratedSysRunner(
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

    const std_arg = try std.fmt.allocPrint(allocator, "-Mzxc_standard={s}", .{options.std_root_path});

    defer allocator.free(std_arg);

    const sha256_arg = try std.fmt.allocPrint(allocator, "-Msha256_backend={s}", .{options.sha256_backend_path});

    defer allocator.free(sha256_arg);

    const bytes_arg = try std.fmt.allocPrint(allocator, "-Mbytes_backend={s}", .{options.bytes_backend_path});

    defer allocator.free(bytes_arg);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{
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
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(90), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print(
            "generated sys runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n",
            .{ proc.stdout, proc.stderr, bundle.source },
        );

        return error.ChildProcessFailed;
    }
}

const RxReport = struct {
    bundle: []u8,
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
        allocator.free(self.bundle);

        for (self.fn_names) |name| allocator.free(name);

        allocator.free(self.fn_names);
    }
};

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

test "FS-2d runtime 1: std:sys/io fs and clock operations in temp dir" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_io from "std:sys/io"
        \\
        \\export type Input = {
        \\    dir: string,
        \\    file_a: string,
        \\    file_b: string,
        \\    payload: u8[]
        \\}
        \\
        \\export type Output = {
        \\    mono: u64,
        \\    unix: i64,
        \\    exists_before: bool,
        \\    exists_after_write: bool,
        \\    exists_a_after_rename: bool,
        \\    exists_b_after_rename: bool,
        \\    exists_after_remove: bool,
        \\    entry_count: u64,
        \\    content: u8[],
        \\    resolved: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const mono = sys_io.monotonicNs()
        \\    const unix = sys_io.nowUnixNs()
        \\
        \\    sys_io.mkdir({ path: in.dir, recursive: true })
        \\
        \\    const exists_before = sys_io.exists(in.file_a)
        \\
        \\    sys_io.writeFile({ path: in.file_a, data: in.payload })
        \\
        \\    const exists_after_write = sys_io.exists(in.file_a)
        \\    const entries = sys_io.readdir(in.dir)
        \\
        \\    sys_io.rename({ from: in.file_a, to: in.file_b })
        \\
        \\    const exists_a_after_rename = sys_io.exists(in.file_a)
        \\    const exists_b_after_rename = sys_io.exists(in.file_b)
        \\    const content = sys_io.readFile({ path: in.file_b, max_bytes: 1024 })
        \\    const resolved = sys_io.realpath(in.file_b)
        \\
        \\    sys_io.remove({ path: in.file_b, recursive: false })
        \\
        \\    const exists_after_remove = sys_io.exists(in.file_b)
        \\
        \\    return {
        \\        mono,
        \\        unix,
        \\        exists_before,
        \\        exists_after_write,
        \\        exists_a_after_rename,
        \\        exists_b_after_rename,
        \\        exists_after_remove,
        \\        entry_count: entries.length,
        \\        content,
        \\        resolved
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "std/src/fs_pilot/main.zx", &.{
        .{ .path = "std/src/fs_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/io runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const sub_dir = try std.fs.path.join(a, &.{ root, "sub" });
        \\    const file_a = try std.fs.path.join(a, &.{ sub_dir, "a.txt" });
        \\    const file_b = try std.fs.path.join(a, &.{ sub_dir, "b.txt" });
        \\
        \\    const out = try gen.executeIn(a, .{
        \\        .dir = sub_dir,
        \\        .file_a = file_a,
        \\        .file_b = file_b,
        \\        .payload = "fs2d-io-ok",
        \\    }, std.testing.io);
        \\
        \\    try std.testing.expect(out.mono > 0);
        \\    try std.testing.expect(out.unix > 0);
        \\    try std.testing.expect(!out.exists_before);
        \\    try std.testing.expect(out.exists_after_write);
        \\    try std.testing.expect(!out.exists_a_after_rename);
        \\    try std.testing.expect(out.exists_b_after_rename);
        \\    try std.testing.expect(!out.exists_after_remove);
        \\    try std.testing.expectEqual(@as(u64, 1), out.entry_count);
        \\    try std.testing.expectEqualStrings("fs2d-io-ok", out.content);
        \\    try std.testing.expect(std.mem.endsWith(u8, out.resolved, "b.txt"));
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "FS-2d runtime 2: std:sys/crypto randomBytes, blake3, blake3File, and streaming blake3" {
    const allocator = std.testing.allocator;

    const src =
        \\import bytes from "std:bytes"
        \\import sys_crypto from "std:sys/crypto"
        \\
        \\export type Input = {
        \\    data: u8[],
        \\    path: string,
        \\    size: u64
        \\}
        \\
        \\export type Output = {
        \\    rand: u8[],
        \\    blake3_mem: u8[],
        \\    blake3_file: u8[],
        \\    blake3_stream_hex: u8[],
        \\    blake3_file_hex: u8[],
        \\    stream_matches_file: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u8[] = []
        \\    const s0 = sys_crypto.blake3Init(empty)
        \\    const s1 = sys_crypto.blake3Update({ state: s0, data: in.data })
        \\    const s2 = sys_crypto.blake3UpdateFile({
        \\        state: s0,
        \\        path: in.path,
        \\        size: in.size
        \\    })
        \\    const hex_stream = sys_crypto.blake3FinalHex(s1)
        \\    const hex_file = sys_crypto.blake3FinalHex(s2)
        \\
        \\    return {
        \\        rand: sys_crypto.randomBytes(32),
        \\        blake3_mem: sys_crypto.blake3(in.data),
        \\        blake3_file: sys_crypto.blake3File(in.path),
        \\        blake3_stream_hex: hex_stream,
        \\        blake3_file_hex: hex_file,
        \\        stream_matches_file: bytes.equals(hex_stream, hex_file)
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "std/src/crypto_pilot/main.zx", &.{
        .{ .path = "std/src/crypto_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/crypto runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "abc.txt", .data = "abc" });
        \\    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const abc_path = try std.fs.path.join(a, &.{ root, "abc.txt" });
        \\
        \\    const out = try gen.executeIn(a, .{
        \\        .data = "abc",
        \\        .path = abc_path,
        \\        .size = 3,
        \\    }, std.testing.io);
        \\
        \\    var expected_blake3: [32]u8 = undefined;
        \\    const expected_hex = "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85";
        \\    _ = try std.fmt.hexToBytes(&expected_blake3, expected_hex);
        \\
        \\    try std.testing.expectEqual(@as(usize, 32), out.rand.len);
        \\    try std.testing.expectEqualSlices(u8, &expected_blake3, out.blake3_mem);
        \\    try std.testing.expectEqualSlices(u8, &expected_blake3, out.blake3_file);
        \\    try std.testing.expectEqualStrings(expected_hex, out.blake3_stream_hex);
        \\    try std.testing.expectEqualStrings(expected_hex, out.blake3_file_hex);
        \\    try std.testing.expect(out.stream_matches_file);
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "M1 runtime 3: std:sys/io exact max_bytes boundary, metadata, range, truncate, and fine-grained errors" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_io from "std:sys/io"
        \\
        \\export type Input = {
        \\    base_dir: string,
        \\    file_path: string,
        \\    copy_path: string,
        \\    max_bytes: u64
        \\}
        \\
        \\export type Output = {
        \\    exact: u8[],
        \\    prefix_len: u64,
        \\    optional_present: bool,
        \\    range_bytes: u8[],
        \\    stat_size: u64,
        \\    meta_count: u64,
        \\    mkdir_exists: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const exact = sys_io.readFile({ path: in.file_path, max_bytes: in.max_bytes })
        \\    const prefix = sys_io.readFilePrefix({ path: in.file_path, max_bytes: 3 })
        \\    const prefix_len = prefix.or_empty.length
        \\    const missing = sys_io.readFileOptional(`${in.base_dir}/missing.txt`)
        \\    const optional_present = missing.is_not_null
        \\    const range_bytes = sys_io.readRange({ path: in.file_path, offset: 2, length: 4 })
        \\    const info = sys_io.stat(in.file_path)
        \\    sys_io.copyFile({ from: in.file_path, to: in.copy_path, exclusive: true })
        \\    sys_io.truncate({ path: in.copy_path, length: 3 })
        \\    const entries = sys_io.readdirMetadata(in.base_dir)
        \\    const tmp_dir = sys_io.mkdtemp(`${in.base_dir}/sub-`)
        \\    const [mk_err, _] = try sys_io.mkdir({ path: tmp_dir, recursive: false })
        \\    const mkdir_exists = mk_err == error.PathAlreadyExists
        \\    sys_io.rmdir(tmp_dir)
        \\    sys_io.unlink(in.copy_path)
        \\
        \\    return {
        \\        exact,
        \\        prefix_len,
        \\        optional_present,
        \\        range_bytes,
        \\        stat_size: info.size,
        \\        meta_count: entries.length,
        \\        mkdir_exists
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "std/src/io_m1_pilot/main.zx", &.{
        .{ .path = "std/src/io_m1_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/io M1 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "data.txt", .data = "abcdef" });
        \\    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const file_path = try std.fs.path.join(a, &.{ root, "data.txt" });
        \\    const copy_path = try std.fs.path.join(a, &.{ root, "copy.txt" });
        \\
        \\    const out = try gen.executeIn(a, .{
        \\        .base_dir = root,
        \\        .file_path = file_path,
        \\        .copy_path = copy_path,
        \\        .max_bytes = 6,
        \\    }, std.testing.io);
        \\
        \\    try std.testing.expectEqualStrings("abcdef", out.exact);
        \\    try std.testing.expectEqual(@as(u64, 3), out.prefix_len);
        \\    try std.testing.expect(!out.optional_present);
        \\    try std.testing.expectEqualStrings("cdef", out.range_bytes);
        \\    try std.testing.expectEqual(@as(u64, 6), out.stat_size);
        \\    try std.testing.expectEqual(@as(u64, 2), out.meta_count);
        \\    try std.testing.expect(out.mkdir_exists);
        \\
        \\    try std.testing.expectError(error.StreamTooLong, gen.executeIn(a, .{
        \\        .base_dir = root,
        \\        .file_path = file_path,
        \\        .copy_path = copy_path,
        \\        .max_bytes = 5,
        \\    }, std.testing.io));
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "M1 runtime 3b: std:sys/os reports target info and cpuFeatureBits" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_os from "std:sys/os"
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    arch: string,
        \\    platform: string,
        \\    endianness: string,
        \\    bits: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        arch: sys_os.arch(),
        \\        platform: sys_os.platform(),
        \\        endianness: sys_os.endianness(),
        \\        bits: sys_os.cpuFeatureBits()
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "std/src/os_m1_pilot/main.zx", &.{
        .{ .path = "std/src/os_m1_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/os runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    const out = try gen.executeIn(a, {});
        \\    try std.testing.expect(out.arch.len > 0);
        \\    try std.testing.expect(out.platform.len > 0);
        \\    try std.testing.expect(std.mem.eql(u8, out.endianness, "LE") or std.mem.eql(u8, out.endianness, "BE"));
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "M1 runtime 3c: std:sys/process spawnSync and spawnBatchSync" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_process from "std:sys/process"
        \\
        \\export type Input = {
        \\    work_dir: string,
        \\    cmd: string,
        \\    args: string[],
        \\    batch: string[][]
        \\}
        \\
        \\export type Output = {
        \\    stdout: u8[],
        \\    stderr: u8[],
        \\    code: u32,
        \\    batch_len: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const res = sys_process.spawnSync({
        \\        command: in.cmd,
        \\        args: in.args,
        \\        cwd: in.work_dir,
        \\        max_stdout_bytes: 1024,
        \\        max_stderr_bytes: 1024,
        \\        timeout_ms: 5000
        \\    })
        \\    const batch_res = sys_process.spawnBatchSync(in.batch)
        \\
        \\    return {
        \\        stdout: res.stdout,
        \\        stderr: res.stderr,
        \\        code: res.code,
        \\        batch_len: batch_res.length
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "cli/src/spawn_m1_pilot/main.zx", &.{
        .{ .path = "cli/src/spawn_m1_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/process spawnSync runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    const work_dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const is_windows = comptime builtin.os.tag == .windows;
        \\    const cmd: []const u8 = if (is_windows) "cmd.exe" else "/bin/sh";
        \\    const args: []const []const u8 = if (is_windows)
        \\        &.{ "/C", "(<nul set /p=out)&(<nul set /p=err 1>&2)&exit /b 0" }
        \\    else
        \\        &.{ "-c", "printf out; printf err >&2; exit 0" };
        \\    const b0: []const []const u8 = if (is_windows)
        \\        &.{ "cmd.exe", "/C", "exit /b 0" }
        \\    else
        \\        &.{ "/bin/sh", "-c", "exit 0" };
        \\    const batch: []const []const []const u8 = &.{b0};
        \\
        \\    const out = try gen.executeIn(a, .{
        \\        .work_dir = work_dir,
        \\        .cmd = cmd,
        \\        .args = args,
        \\        .batch = batch,
        \\    }, std.testing.io);
        \\
        \\    try std.testing.expectEqual(@as(u32, 0), out.code);
        \\    try std.testing.expectEqualStrings("out", out.stdout);
        \\    try std.testing.expectEqualStrings("err", out.stderr);
        \\    try std.testing.expectEqual(@as(u64, 1), out.batch_len);
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "M1 runtime 3d: std:sys/http one-shot request returns status, headers, and body" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_http from "std:sys/http"
        \\import { Method } from "std:sys/http"
        \\
        \\export type Input = string
        \\
        \\export type Output = {
        \\    status: u16,
        \\    header_count: u64,
        \\    body: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const res = sys_http.request({
        \\        url: in,
        \\        method: Method.Get,
        \\        headers: [],
        \\        max_body_bytes: 1024,
        \\        max_header_bytes: 4096,
        \\        timeout_ms: 5000
        \\    })
        \\
        \\    return {
        \\        status: res.status,
        \\        header_count: res.headers.length,
        \\        body: res.body
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "std/src/http_m1_pilot/main.zx", &.{
        .{ .path = "std/src/http_m1_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\fn serveOne(io: std.Io, server: *std.Io.net.Server) !void {
        \\    const stream = try server.accept(io);
        \\    defer stream.close(io);
        \\    var rbuf: [1024]u8 = undefined;
        \\    var wbuf: [1024]u8 = undefined;
        \\    var sr = stream.reader(io, &rbuf);
        \\    var sw = stream.writer(io, &wbuf);
        \\    var http_server = std.http.Server.init(&sr.interface, &sw.interface);
        \\    var req = try http_server.receiveHead();
        \\    try req.respond("hello-m1", .{
        \\        .status = .ok,
        \\        .keep_alive = false,
        \\        .extra_headers = &.{.{ .name = "x-m1", .value = "ok" }},
        \\    });
        \\}
        \\
        \\test "std:sys/http request runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\    const io = std.testing.io;
        \\    const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        \\    var server = try addr.listen(io, .{ .reuse_address = true });
        \\    defer server.deinit(io);
        \\    const port = server.socket.address.getPort();
        \\    const thread = try std.Thread.spawn(.{}, serveOne, .{ io, &server });
        \\    defer thread.join();
        \\    const url = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}/hi", .{port});
        \\    const out = try gen.executeIn(a, url, io);
        \\    try std.testing.expectEqual(@as(u16, 200), out.status);
        \\    try std.testing.expect(out.header_count >= 1);
        \\    try std.testing.expectEqualStrings("hello-m1", out.body);
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "FS-2d runtime 4: std:sys/process cwd, cpuCount, execStatus, and execStdout" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_process from "std:sys/process"
        \\
        \\export type Input = {
        \\    work_dir: string,
        \\    argv_ok: string[],
        \\    argv_fail: string[],
        \\    argv_hi: string[]
        \\}
        \\
        \\export type Output = {
        \\    cwd_text: string,
        \\    cpus: u32,
        \\    status_ok: i32,
        \\    status_fail: i32,
        \\    stdout_hi: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u8[] = []
        \\    const cwd_text = sys_process.cwd()
        \\    const cpus = sys_process.cpuCount()
        \\
        \\    const status_ok = sys_process.execStatus({
        \\        argv: in.argv_ok,
        \\        cwd: in.work_dir,
        \\        stdin: empty,
        \\        timeout_ms: 5000
        \\    })
        \\
        \\    const status_fail = sys_process.execStatus({
        \\        argv: in.argv_fail,
        \\        cwd: in.work_dir,
        \\        stdin: empty,
        \\        timeout_ms: 5000
        \\    })
        \\
        \\    const stdout_hi = sys_process.execStdout({
        \\        argv: in.argv_hi,
        \\        cwd: in.work_dir,
        \\        stdin: empty,
        \\        max_output_bytes: 64,
        \\        timeout_ms: 5000
        \\    })
        \\
        \\    return {
        \\        cwd_text,
        \\        cpus,
        \\        status_ok,
        \\        status_fail,
        \\        stdout_hi
        \\    }
        \\}
    ;

    const bundle = try compileProjectBundle(allocator, "cli/src/build_pilot/main.zx", &.{
        .{ .path = "cli/src/build_pilot/main.zx", .trust = .system, .source = src },
    });

    defer bundle.deinit(allocator);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "std:sys/process runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const a = arena.allocator();
        \\
        \\    var tmp = std.testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    const work_dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        \\    const argv_ok: []const []const u8 = &.{ "/bin/sh", "-c", "exit 0" };
        \\    const argv_fail: []const []const u8 = &.{ "/bin/sh", "-c", "exit 7" };
        \\    const argv_hi: []const []const u8 = &.{ "/bin/sh", "-c", "printf hi" };
        \\
        \\    const out = try gen.executeIn(a, .{
        \\        .work_dir = work_dir,
        \\        .argv_ok = argv_ok,
        \\        .argv_fail = argv_fail,
        \\        .argv_hi = argv_hi,
        \\    }, std.testing.io);
        \\
        \\    try std.testing.expect(out.cwd_text.len > 0);
        \\    try std.testing.expect(out.cpus > 0);
        \\    try std.testing.expectEqual(@as(i32, 0), out.status_ok);
        \\    try std.testing.expectEqual(@as(i32, 7), out.status_fail);
        \\    try std.testing.expectEqualStrings("hi", out.stdout_hi);
        \\}
    ;

    try runGeneratedSysRunner(allocator, bundle, runner_code);
}

test "FS-2d compile and effect 5: std:sys/http fetch and fetchStatus emit valid Zig and sys_http effect" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_http from "std:sys/http"
        \\
        \\export type Input = string
        \\
        \\export type Output = {
        \\    status: u16,
        \\    body: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_bytes: u8[] = []
        \\    const empty_headers: string[] = []
        \\
        \\    const status = sys_http.fetchStatus({
        \\        method: "GET",
        \\        url: in,
        \\        body: empty_bytes,
        \\        header_names: empty_headers,
        \\        header_values: empty_headers,
        \\        timeout_ms: 1000
        \\    })
        \\
        \\    const body = sys_http.fetch({
        \\        method: "GET",
        \\        url: in,
        \\        body: empty_bytes,
        \\        header_names: empty_headers,
        \\        header_values: empty_headers,
        \\        timeout_ms: 1000,
        \\        max_body_bytes: 1024
        \\    })
        \\
        \\    return { status, body }
        \\}
    ;

    try expectInferredEffects(allocator, "std/src/http_pilot/main.zx", &.{
        .{ .path = "std/src/http_pilot/main.zx", .trust = .system, .source = src },
    }, &.{"sys_http"});
}

test "FS-2d effect inference 6: all 5 privileged std:sys/* modules report exact effect names" {
    const allocator = std.testing.allocator;

    try expectInferredEffects(allocator, "std/src/eff_io/main.zx", &.{
        .{
            .path = "std/src/eff_io/main.zx",
            .trust = .system,
            .source =
            \\import sys_io from "std:sys/io"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return sys_io.monotonicNs()
            \\}
            ,
        },
    }, &.{"sys_io"});

    try expectInferredEffects(allocator, "std/src/eff_http/main.zx", &.{
        .{
            .path = "std/src/eff_http/main.zx",
            .trust = .system,
            .source =
            \\import sys_http from "std:sys/http"
            \\
            \\export type Input = string
            \\
            \\export type Output = u16
            \\
            \\export default function (in: Input): Output {
            \\    const empty_bytes: u8[] = []
            \\    const empty_headers: string[] = []
            \\
            \\    return sys_http.fetchStatus({
            \\        method: "GET",
            \\        url: in,
            \\        body: empty_bytes,
            \\        header_names: empty_headers,
            \\        header_values: empty_headers,
            \\        timeout_ms: 500
            \\    })
            \\}
            ,
        },
    }, &.{"sys_http"});

    try expectInferredEffects(allocator, "std/src/eff_crypto/main.zx", &.{
        .{
            .path = "std/src/eff_crypto/main.zx",
            .trust = .system,
            .source =
            \\import sys_crypto from "std:sys/crypto"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u8[]
            \\
            \\export default function (in: Input): Output {
            \\    return sys_crypto.randomBytes(in)
            \\}
            ,
        },
    }, &.{"sys_crypto"});

    try expectInferredEffects(allocator, "std/src/eff_context/main.zx", &.{
        .{
            .path = "std/src/eff_context/main.zx",
            .trust = .system,
            .source =
            \\import { useRequest, useSignal, useDeadline } from "std:sys/context"
            \\
            \\export type Input = void
            \\
            \\export type Output = {
            \\    method: string,
            \\    aborted: bool,
            \\    expired: bool
            \\}
            \\
            \\export default function (in: Input): Output {
            \\    const req = useRequest()
            \\    const sig = useSignal()
            \\    const dl = useDeadline()
            \\
            \\    return {
            \\        method: req.requestMethod(),
            \\        aborted: sig.signalIsAborted(),
            \\        expired: dl.deadlineIsExpired()
            \\    }
            \\}
            ,
        },
    }, &.{ "sys_deadline", "sys_request", "sys_signal" });

    try expectInferredEffects(allocator, "cli/src/eff_process/main.zx", &.{
        .{
            .path = "cli/src/eff_process/main.zx",
            .trust = .system,
            .source =
            \\import sys_process from "std:sys/process"
            \\
            \\export type Input = void
            \\
            \\export type Output = u32
            \\
            \\export default function (in: Input): Output {
            \\    return sys_process.cpuCount()
            \\}
            ,
        },
    }, &.{"sys_process"});
}

test "FS-2d pure isolation 7: private pure function inside system module cannot call sys_io" {
    const allocator = std.testing.allocator;

    const src =
        \\import sys_io from "std:sys/io"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return pureHelper(in)
        \\}
        \\
        \\function pureHelper(x: u64): u64 {
        \\    return sys_io.monotonicNs() + x
        \\}
    ;

    try expectProjectDiagnostic(allocator, "std/src/fs_pilot/main.zx", &.{
        .{ .path = "std/src/fs_pilot/main.zx", .trust = .system, .source = src },
    }, null, &.{"private pure functions cannot perform capability effects"});
}

test "FS-2d provider 8: RX Provider statically substitutes sys_io and recognizes sys_request" {
    const allocator = std.testing.allocator;

    const mock_mono_zx =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return 4242
        \\}
    ;

    const mock_io_zx =
        \\export { default as monotonicNs } from "./mock_mono"
    ;

    const read_tick_zx =
        \\import sysIo from "std:sys/io"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return sysIo.monotonicNs() + in
        \\}
    ;

    const pure_add_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
    ;

    const flow_rx =
        \\<Module>
        \\    <Provider capability="sys_io" with="mock_io" />
        \\    <Call fn="readTick" in={$in} />
        \\    <Call fn="pureAdd" in={$ctx.readTick} />
        \\    <Return value={$ctx.pureAdd} />
        \\</Module>
    ;

    const report = try compileRxMulti(
        allocator,
        "std/src/mock_pilot/flow.rx",
        &.{.{ .path = "std/src/mock_pilot/flow.rx", .text = flow_rx }},
        &.{
            .{ .path = "std/src/mock_pilot/mock_mono.zx", .source = mock_mono_zx },
            .{ .path = "std/src/mock_pilot/mock_io.zx", .source = mock_io_zx },
            .{ .path = "std/src/mock_pilot/readTick.zx", .trust = .system, .source = read_tick_zx },
            .{ .path = "std/src/mock_pilot/pureAdd.zx", .source = pure_add_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("readTick.zx::__cap_") == 0 or std.mem.indexOf(u8, report.bundle, "4242") == null) {
        report.dumpNames();
    }

    try std.testing.expect(report.count("readTick.zx::__cap_") >= 1);
    try std.testing.expectEqual(@as(usize, 0), report.count("pureAdd.zx::__cap_"));
    try std.testing.expect(std.mem.indexOf(u8, report.bundle, "4242") != null);

    // Also verify sys_request is accepted as a known capability by <Provider>
    const request_flow_rx =
        \\<Module>
        \\    <Provider capability="sys_request" with="mock_request" />
        \\    <Call fn="pureAdd" in={$in} />
        \\    <Return value={$ctx.pureAdd} />
        \\</Module>
    ;

    const request_report = try compileRxMulti(
        allocator,
        "std/src/mock_pilot/request_flow.rx",
        &.{.{ .path = "std/src/mock_pilot/request_flow.rx", .text = request_flow_rx }},
        &.{
            .{ .path = "std/src/mock_pilot/mock_request.zx", .source = mock_io_zx },
            .{ .path = "std/src/mock_pilot/mock_mono.zx", .source = mock_mono_zx },
            .{ .path = "std/src/mock_pilot/pureAdd.zx", .source = pure_add_zx },
        },
    );

    defer request_report.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), request_report.count("pureAdd.zx::__cap_"));
}

test "FS-2d privilege boundary 9: non-system paths and traversal are rejected" {
    const allocator = std.testing.allocator;

    const blocked_paths = [_][]const u8{
        "main.zx",
        "std/src/fake.zx",
        "cli/src/fake.zx",
        "src/app.zx",
        "packages/compiler/src/foo.zx",
        "packages/genz/src/bar.zx",
        "std/src/../app/evil.zx",
        "packages/std/src/../evil.zx",
    };

    const blocked_specs = [_][]const u8{
        "std:sys/io",
        "std:sys/http",
        "std:sys/crypto",
        "std:sys/process",
        "std:sys/context",
        "std:sys/os",
    };

    for (blocked_paths) |path| {
        for (blocked_specs) |spec| {
            const src = try std.fmt.allocPrint(
                allocator,
                \\import sys_mod from "{s}"
                \\
                \\export type Input = void
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {{
                \\    return 0
                \\}}
                \\
            ,
                .{spec},
            );

            defer allocator.free(src);

            try expectProjectDiagnostic(
                allocator,
                path,
                &.{.{ .path = path, .source = src }},
                .capability,
                &.{ "privileged", "restricted" },
            );
        }
    }

    // import type { SysIo } from "std:sys/io" must also be rejected outside system modules
    try expectProjectDiagnostic(
        allocator,
        "src/app.zx",
        &.{.{
            .path = "src/app.zx",
            .source =
            \\import type { SysIo } from "std:sys/io"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return 0
            \\}
            ,
        }},
        .capability,
        &.{ "privileged", "restricted" },
    );

    // Direct zig:std/io escape must also be rejected outside system modules
    try expectProjectDiagnostic(
        allocator,
        "src/app.zx",
        &.{.{
            .path = "src/app.zx",
            .source =
            \\import raw_io from "zig:std/io"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return 0
            \\}
            ,
        }},
        .capability,
        &.{ "privileged", "restricted" },
    );
}
