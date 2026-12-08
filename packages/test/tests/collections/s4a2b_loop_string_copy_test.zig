const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "s4a2b_loop_string_copy_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic: {s}\n", .{issue.message});

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            const zcode = try allocator.allocSentinel(u8, code.len, 0);

            @memcpy(zcode, code);
            allocator.free(code);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            if (ast.errors.len != 0) {
                std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

                return error.TestInvalidEmittedZig;
            }

            return zcode;
        },
    }
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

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
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{ proc.stdout, proc.stderr, generated_code });

        return error.ChildProcessFailed;
    }
}

fn analyzeWarnings(allocator: std.mem.Allocator, source: []const u8) ![]compiler.loop_copy.Warning {
    var analysis = try compiler.project.analyze(
        allocator,
        &.{.{ .path = "loop_copy_probe.zx", .source = source }},
        .{ .entry = "loop_copy_probe.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (analysis.public_functions) |item| {
        if (item.id) |fid| try exported.append(allocator, fid);
    }

    return compiler.loop_copy.analyze(allocator, allocator, analysis.value.ir, exported.items);
}

fn formatWarnings(allocator: std.mem.Allocator, source: []const u8, warnings: []const compiler.loop_copy.Warning) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);

    defer aw.deinit();

    for (warnings) |w| {
        try compiler.loop_copy.formatWarning(&aw.writer, "loop_copy_probe.zx", source, w);
    }

    return allocator.dupe(u8, aw.written());
}

test "S4-A2b: exclusive loop string append fuses into ZxSlice(u8) O(N) reserve under 512 KiB" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: "" }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            s.acc = `${s.acc}abcd`
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "zxReserveExclusive") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ZxSlice") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const Counting = struct {
        \\    backing: std.mem.Allocator,
        \\    total_bytes: usize = 0,
        \\    alloc_calls: usize = 0,
        \\
        \\    fn allocator(self: *Counting) std.mem.Allocator {
        \\        return .{
        \\            .ptr = self,
        \\            .vtable = &.{
        \\                .alloc = alloc,
        \\                .resize = resize,
        \\                .remap = remap,
        \\                .free = free,
        \\            },
        \\        };
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const p = self.backing.rawAlloc(len, alignment, ret_addr);
        \\        if (p != null) {
        \\            self.total_bytes += len;
        \\            self.alloc_calls += 1;
        \\        }
        \\        return p;
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const ok = self.backing.rawResize(memory, alignment, new_len, ret_addr);
        \\        if (ok and new_len > memory.len) self.total_bytes += new_len - memory.len;
        \\        return ok;
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const p = self.backing.rawRemap(memory, alignment, new_len, ret_addr);
        \\        if (p != null) {
        \\            self.total_bytes += new_len;
        \\            self.alloc_calls += 1;
        \\        }
        \\        return p;
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        self.backing.rawFree(memory, alignment, ret_addr);
        \\    }
        \\};
        \\
        \\test "runtime 10000 iterations allocate < 512 KiB" {
        \\    var counting = Counting{ .backing = std.heap.page_allocator };
        \\    var arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 10_000 });
        \\    try std.testing.expectEqual(@as(usize, 40_000), out.len);
        \\    try std.testing.expect(std.mem.startsWith(u8, out, "abcdabcdabcd"));
        \\    try std.testing.expect(std.mem.endsWith(u8, out, "abcdabcdabcd"));
        \\    try std.testing.expect(counting.total_bytes < 512 * 1024);
        \\    try std.testing.expect(counting.alloc_calls < 64);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const warnings = try analyzeWarnings(allocator, zx_src);

    defer compiler.loop_copy.deinitWarnings(allocator, warnings);

    try std.testing.expectEqual(@as(usize, 0), warnings.len);
}

test "S4-A2b: multi-piece interpolation with int formatting from non-empty initial seed" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: "start" }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            s.acc = `${s.acc}:${s.i}`
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "zxReserveExclusive") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "non-empty seed preserves prefix and formats integers" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 5 });
        \\    try std.testing.expectEqualStrings("start:0:1:2:3:4", out);
        \\    const empty = try gen.executeIn(arena.allocator(), .{ .n = 0 });
        \\    try std.testing.expectEqualStrings("start", empty);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "S4-A2b: aliased string append disables in-place fusion and emits perf-loop-copy warning" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = { final: string, snap: string }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: "", snap: "" }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const snap = s.acc
        \\            s.acc = `${s.acc}x`
        \\            s.snap = snap
        \\            s.i += 1
        \\        },
        \\        return: s => ({ final: s.acc, snap: s.snap })
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "zxReserveExclusive") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "aliased snapshot preserves prior value" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 4 });
        \\    try std.testing.expectEqualStrings("xxxx", out.final);
        \\    try std.testing.expectEqualStrings("xxx", out.snap);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const warnings = try analyzeWarnings(allocator, zx_src);

    defer compiler.loop_copy.deinitWarnings(allocator, warnings);

    try std.testing.expect(warnings.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Kind.string_append, warnings[0].kind);

    const text = try formatWarnings(allocator, zx_src, warnings);

    defer allocator.free(text);

    try std.testing.expect(std.mem.indexOf(u8, text, "warning[perf-loop-copy]") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "snap") != null);
}

test "S4-A2b: collection loop-copy diagnostics stay silent when exclusive and report witness when shared" {
    const allocator = std.testing.allocator;

    const exclusive_zx =
        \\export type Input = { n: u64, items: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, items: in.items.push(1)[0] }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            s.items = s.items.push(s.i)[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.items
        \\    })
        \\}
    ;

    const excl_warnings = try analyzeWarnings(allocator, exclusive_zx);

    defer compiler.loop_copy.deinitWarnings(allocator, excl_warnings);

    try std.testing.expectEqual(@as(usize, 0), excl_warnings.len);

    const shared_push_zx =
        \\export type Input = { n: u64, items: u64[] }
        \\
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

    const shared_warnings = try analyzeWarnings(allocator, shared_push_zx);

    defer compiler.loop_copy.deinitWarnings(allocator, shared_warnings);

    try std.testing.expect(shared_warnings.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Kind.list_push, shared_warnings[0].kind);

    const formatted = try formatWarnings(allocator, shared_push_zx, shared_warnings);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "warning[perf-loop-copy]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "snap") != null);
}
