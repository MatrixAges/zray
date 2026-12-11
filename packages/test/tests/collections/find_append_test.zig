const std = @import("std");
const compiler = @import("compiler");

fn compileProject(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}) at {d}:{d}: {s}\n",
            .{
                @tagName(result.value.diagnostic.code),
                result.value.diagnostic.span.start,
                result.value.diagnostic.span.end,
                result.value.diagnostic.message,
            },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("unexpected IR validation diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        std.debug.print("unexpected ownership conflicts ({d}):\n", .{conflicts.len});

        for (conflicts) |c| {
            std.debug.print("  kind={s} reason={s} target={s}\n", .{ @tagName(c.kind), @tagName(c.reason), c.target_name });
        }

        return error.TestUnexpectedOwnershipConflict;
    }

    const code = try compiler.zig.emit(allocator, result.value.ir);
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
}

fn compileSingle(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    return compileProject(allocator, &.{.{ .path = "main.zx", .source = source }});
}

fn expectCompileError(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_tag: ?[]const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected compile error ('{s}'), but compiled cleanly:\n{s}\n", .{
                expected_substr,
                source,
            });

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (expected_tag) |tag| {
                if (!std.mem.eql(u8, @tagName(issue.code), tag)) {
                    std.debug.print("diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n", .{
                        tag,
                        @tagName(issue.code),
                        issue.message,
                    });

                    return error.TestUnexpectedDiagnosticCode;
                }
            }

            if (expected_substr.len > 0 and std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("diagnostic message mismatch: expected '{s}', got '{s}'\n", .{
                    expected_substr,
                    issue.message,
                });

                return error.TestUnexpectedDiagnostic;
            }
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
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            generated_code,
        });

        return error.ChildProcessFailed;
    }
}

test "find and findIndex across scalars, strings, structs, and optional-of-optional with zero ownership conflicts" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Item = { id: u64, tag: string }
        \\
        \\export type Input = {
        \\    nums: u64[],
        \\    words: string[],
        \\    items: Item[],
        \\    opts: u32?[],
        \\    threshold: u64,
        \\    target_tag: string
        \\}
        \\
        \\export type Output = {
        \\    found_num?: u64,
        \\    found_num_idx?: u64,
        \\    missed_num?: u64,
        \\    empty_idx?: u64,
        \\    found_word?: string,
        \\    found_item?: Item,
        \\    found_item_idx?: u64,
        \\    found_null_opt?: u32?,
        \\    found_null_opt_idx?: u64,
        \\    found_null_opt_is_some: bool,
        \\    nums_len_after: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\    const found_num = in.nums.find(x => x > in.threshold)
        \\    const found_num_idx = in.nums.findIndex(x => x > in.threshold)
        \\    const missed_num = in.nums.find(x => x > 99999)
        \\    const empty_idx = empty.findIndex(x => x == 0)
        \\    const found_word = in.words.find(w => w == in.target_tag)
        \\    const found_item = in.items.find(it => it.tag == in.target_tag)
        \\    const found_item_idx = in.items.findIndex(it => it.tag == in.target_tag)
        \\    const found_null_opt = in.opts.find(v => v == null)
        \\    const found_null_opt_idx = in.opts.findIndex(v => v == null)
        \\
        \\    return {
        \\        found_num,
        \\        found_num_idx,
        \\        missed_num,
        \\        empty_idx,
        \\        found_word,
        \\        found_item,
        \\        found_item_idx,
        \\        found_null_opt,
        \\        found_null_opt_idx,
        \\        found_null_opt_is_some: found_null_opt != null,
        \\        nums_len_after: in.nums.length
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "find and findIndex runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const nums = [_]u64{ 3, 12, 20 };
        \\    const words = [_][]const u8{ "alpha", "beta", "gamma" };
        \\    const items = [_]gen.Item{
        \\        .{ .id = 10, .tag = "alpha" },
        \\        .{ .id = 20, .tag = "beta" },
        \\        .{ .id = 30, .tag = "beta" },
        \\    };
        \\    const opts = [_]?u32{ 1, null, 3 };
        \\    const out = try gen.executeIn(alloc, .{
        \\        .nums = &nums,
        \\        .words = &words,
        \\        .items = &items,
        \\        .opts = &opts,
        \\        .threshold = 10,
        \\        .target_tag = "beta",
        \\    });
        \\    try std.testing.expectEqual(@as(?u64, 12), out.found_num);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.found_num_idx);
        \\    try std.testing.expectEqual(@as(?u64, null), out.missed_num);
        \\    try std.testing.expectEqual(@as(?u64, null), out.empty_idx);
        \\    try std.testing.expect(out.found_word != null);
        \\    try std.testing.expectEqualStrings("beta", out.found_word.?);
        \\    try std.testing.expect(out.found_item != null);
        \\    try std.testing.expectEqual(@as(u64, 20), out.found_item.?.id);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.found_item_idx);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.found_null_opt_idx);
        \\    try std.testing.expect(out.found_null_opt_is_some);
        \\    try std.testing.expectEqual(@as(??u32, @as(?u32, null)), out.found_null_opt);
        \\    try std.testing.expectEqual(@as(u64, 3), out.nums_len_after);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "indexOf and includes across lists, strings (byte search), enums, optionals, and widening" {
    const allocator = std.testing.allocator;

    const source =
        \\export enum Color { Red, Green, Blue }
        \\
        \\export type Input = {
        \\    smalls: u32[],
        \\    words: string[],
        \\    colors: Color[],
        \\    opts: u32?[],
        \\    text: string,
        \\    byte: u8
        \\}
        \\
        \\export type Output = {
        \\    idx_small?: u64,
        \\    has_char: bool,
        \\    idx_word?: u64,
        \\    miss_word?: u64,
        \\    has_color: bool,
        \\    idx_opt_null?: u64,
        \\    idx_opt_hit?: u64,
        \\    str_idx?: u64,
        \\    str_has: bool,
        \\    str_miss: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const needle_u8: u8 = 42
        \\
        \\    return {
        \\        idx_small: in.smalls.indexOf(needle_u8),
        \\        has_char: in.smalls.includes('a'),
        \\        idx_word: in.words.indexOf("beta"),
        \\        miss_word: in.words.indexOf("missing"),
        \\        has_color: in.colors.includes(Color.Blue),
        \\        idx_opt_null: in.opts.indexOf(null),
        \\        idx_opt_hit: in.opts.indexOf(7),
        \\        str_idx: in.text.indexOf(in.byte),
        \\        str_has: in.text.includes('\n'),
        \\        str_miss: "".includes('x')
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "indexOf and includes runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const smalls = [_]u32{ 10, 42, 97, 42 };
        \\    const words = [_][]const u8{ "alpha", "beta", "beta" };
        \\    const colors = [_]gen.Color{ .Red, .Blue };
        \\    const opts = [_]?u32{ 5, null, 7 };
        \\    const out = try gen.executeIn(alloc, .{
        \\        .smalls = &smalls,
        \\        .words = &words,
        \\        .colors = &colors,
        \\        .opts = &opts,
        \\        .text = "hello\nworld",
        \\        .byte = 'l',
        \\    });
        \\    try std.testing.expectEqual(@as(?u64, 1), out.idx_small);
        \\    try std.testing.expect(out.has_char);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.idx_word);
        \\    try std.testing.expectEqual(@as(?u64, null), out.miss_word);
        \\    try std.testing.expect(out.has_color);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.idx_opt_null);
        \\    try std.testing.expectEqual(@as(?u64, 2), out.idx_opt_hit);
        \\    try std.testing.expectEqual(@as(?u64, 2), out.str_idx);
        \\    try std.testing.expect(out.str_has);
        \\    try std.testing.expect(!out.str_miss);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "xs.append(v) -> [T[], u32]: direct, loop buffered, COW, O(1) ZxArena scratch reuse, and TableFull" {
    const allocator = std.testing.allocator;

    const append_zx =
        \\export type Input = { base: u64[], n: u64 }
        \\
        \\export type LoopState = {
        \\    i: u64,
        \\    items: u64[],
        \\    ids: u32[]
        \\}
        \\
        \\export type Output = {
        \\    empty_idx: u32,
        \\    cow_base_len: u64,
        \\    cow_next_len: u64,
        \\    cow_idx: u32,
        \\    loop_items: u64[],
        \\    loop_ids: u32[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    const [one, empty_idx] = empty.append(42)
        \\    const [cow_next, cow_idx] = in.base.append(one[0])
        \\
        \\    const empty_ids: u32[] = []
        \\
        \\    const initial: LoopState = {
        \\        i: 0,
        \\        items: [],
        \\        ids: empty_ids
        \\    }
        \\
        \\    const done = loop(initial, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const [next_items, row_id] = s.items.append(s.i * 10)
        \\
        \\            s.items = next_items
        \\            s.ids = s.ids.push(row_id)[0]
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return {
        \\        empty_idx,
        \\        cow_base_len: in.base.length,
        \\        cow_next_len: cow_next.length,
        \\        cow_idx,
        \\        loop_items: done.items,
        \\        loop_ids: done.ids
        \\    }
        \\}
    ;

    const push_only_zx =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.push(1)[0]
        \\}
    ;

    const scratch_append_zx =
        \\export type State = { k: u64, sum: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const initial: State = { k: 0, sum: 0 }
        \\
        \\    const done = loop(initial, {
        \\        while: s => s.k < in,
        \\        next: s => {
        \\            const tmp: u64[] = [1, 2, 3, 4]
        \\
        \\            const [grown, idx] = tmp.append(s.k)
        \\
        \\            s.sum += grown[idx] + idx
        \\            s.k += 1
        \\        }
        \\    })
        \\
        \\    return done.sum
        \\}
    ;

    const direct_u8_zx =
        \\export type Input = { items: u8[], value: u8 }
        \\
        \\export type Output = [u8[], u32]
        \\
        \\export default function (in: Input): Output {
        \\    return in.items.append(in.value)
        \\}
    ;

    const try_u8_zx =
        \\export type Input = { items: u8[], value: u8 }
        \\
        \\export type Output = {
        \\    caught_table_full: bool,
        \\    is_oom: bool,
        \\    is_null: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [err, res] = try in.items.append(in.value)
        \\
        \\    return {
        \\        caught_table_full: err == error.TableFull,
        \\        is_oom: err == error.OutOfMemory,
        \\        is_null: res == null
        \\    }
        \\}
    ;

    const loop_u8_zx =
        \\export type Input = { items: u8[], value: u8 }
        \\
        \\export type LoopState = { items: u8[], done: bool, last_id: u32 }
        \\
        \\export type Output = [u8[], u32]
        \\
        \\export default function (in: Input): Output {
        \\    const initial: LoopState = {
        \\        items: in.items,
        \\        done: false,
        \\        last_id: 0
        \\    }
        \\
        \\    const state = loop(initial, {
        \\        while: s => !s.done,
        \\        next: s => {
        \\            const [next_items, id] = s.items.append(in.value)
        \\
        \\            s.items = next_items
        \\            s.last_id = id
        \\            s.done = true
        \\        }
        \\    })
        \\
        \\    return [
        \\        state.items,
        \\        state.last_id
        \\    ]
        \\}
    ;

    const code_append = try compileSingle(allocator, append_zx);

    defer allocator.free(code_append);

    if (std.mem.indexOf(u8, code_append, "TableFull") == null) {
        std.debug.print("missing TableFull in code_append:\n{s}\n", .{code_append});

        return error.TestExpectedTableFull;
    }

    const code_push = try compileSingle(allocator, push_only_zx);

    defer allocator.free(code_push);

    if (std.mem.indexOf(u8, code_push, "TableFull") != null) {
        std.debug.print("unexpected TableFull in code_push:\n{s}\n", .{code_push});

        return error.TestUnexpectedTableFull;
    }

    const code_scratch = try compileSingle(allocator, scratch_append_zx);

    defer allocator.free(code_scratch);

    const code_direct_tf = try compileSingle(allocator, direct_u8_zx);

    defer allocator.free(code_direct_tf);

    if (std.mem.indexOf(u8, code_direct_tf, "error.TableFull") == null) {
        std.debug.print("missing error.TableFull in code_direct_tf:\n{s}\n", .{code_direct_tf});

        return error.TestExpectedTableFull;
    }

    const code_try_tf = try compileSingle(allocator, try_u8_zx);

    defer allocator.free(code_try_tf);

    const code_loop_tf = try compileSingle(allocator, loop_u8_zx);

    defer allocator.free(code_loop_tf);

    const runner_append =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "append direct and loop runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const base = [_]u64{ 7, 8, 9 };
        \\    const out = try gen.executeIn(alloc, .{ .base = &base, .n = 4 });
        \\    try std.testing.expectEqual(@as(u32, 0), out.empty_idx);
        \\    try std.testing.expectEqual(@as(u64, 3), out.cow_base_len);
        \\    try std.testing.expectEqual(@as(u64, 4), out.cow_next_len);
        \\    try std.testing.expectEqual(@as(u32, 3), out.cow_idx);
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 10, 20, 30 }, out.loop_items);
        \\    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, out.loop_ids);
        \\}
    ;

    const runner_scratch =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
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
        \\            const d = new_len - buf.len;
        \\            self.live_bytes += d;
        \\            self.total_alloc_bytes += d;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else self.live_bytes -= buf.len - new_len;
        \\        return true;
        \\    }
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
        \\        if (new_len >= buf.len) {
        \\            const d = new_len - buf.len;
        \\            self.live_bytes += d;
        \\            self.total_alloc_bytes += d;
        \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
        \\        } else self.live_bytes -= buf.len - new_len;
        \\        return ptr;
        \\    }
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.live_bytes -= buf.len;
        \\        self.child.rawFree(buf, alignment, ret_addr);
        \\    }
        \\};
        \\
        \\test "scratch O(1) iteration reuse on append" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try gen.executeIn(counting.allocator(), 500);
        \\    try std.testing.expectEqual(@as(u64, 500 * 499 / 2 + 500 * 4), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try std.testing.expect(counting.peak_live_bytes <= 32 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 32 * 1024);
        \\}
    ;

    const runner_table_full_direct =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "TableFull fires before allocation in direct append" {
        \\    var dummy = [_]u8{0};
        \\    const huge: []const u8 = @as([*]const u8, &dummy)[0 .. @as(usize, std.math.maxInt(u32)) + 1];
        \\    const res = gen.executeIn(std.testing.failing_allocator, .{ .items = huge, .value = 7 });
        \\    try std.testing.expectError(error.TableFull, res);
        \\}
    ;

    const runner_table_full_try =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "TableFull is catchable via try and never becomes OutOfMemory" {
        \\    var dummy = [_]u8{0};
        \\    const huge: []const u8 = @as([*]const u8, &dummy)[0 .. @as(usize, std.math.maxInt(u32)) + 1];
        \\    const out = try gen.executeIn(std.testing.failing_allocator, .{ .items = huge, .value = 7 });
        \\    try std.testing.expect(out.caught_table_full);
        \\    try std.testing.expect(!out.is_oom);
        \\    try std.testing.expect(out.is_null);
        \\}
    ;

    const runner_table_full_loop =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "TableFull fires before detach/reserve/allocation in loop append" {
        \\    var dummy = [_]u8{0};
        \\    const huge: []const u8 = @as([*]const u8, &dummy)[0 .. @as(usize, std.math.maxInt(u32)) + 1];
        \\    const res = gen.executeIn(std.testing.failing_allocator, .{ .items = huge, .value = 7 });
        \\    try std.testing.expectError(error.TableFull, res);
        \\}
    ;

    try runGeneratedRunner(allocator, code_append, runner_append);
    try runGeneratedRunner(allocator, code_scratch, runner_scratch);
    try runGeneratedRunner(allocator, code_direct_tf, runner_table_full_direct);
    try runGeneratedRunner(allocator, code_try_tf, runner_table_full_try);
    try runGeneratedRunner(allocator, code_loop_tf, runner_table_full_loop);
}

test "negative diagnostics for find, findIndex, indexOf, includes, and append" {
    const allocator = std.testing.allocator;

    // Non-comparable aggregate and optional aggregate in indexOf / includes
    try expectCompileError(allocator, "export type Item = { id: u64 }\n\nexport type Input = Item[]\n\nexport type Output = u64?\n\nexport default function (in: Input): Output { return in.indexOf({ id: 1 }) }\n", "type_mismatch", "comparable");
    try expectCompileError(allocator, "export type Item = { id: u64 }\n\nexport type Input = Item?[]\n\nexport type Output = bool\n\nexport default function (in: Input): Output { return in.includes(null) }\n", "type_mismatch", "comparable");
    // Wrong arg count or element type mismatch
    try expectCompileError(allocator, "export type Input = u64[]\n\nexport type Output = u64?\n\nexport default function (in: Input): Output { return in.indexOf() }\n", "type_mismatch", "");
    try expectCompileError(allocator, "export type Input = u64[]\n\nexport type Output = bool\n\nexport default function (in: Input): Output { return in.includes(1, 2) }\n", "type_mismatch", "");
    try expectCompileError(allocator, "export type Input = u64[]\n\nexport type Output = bool\n\nexport default function (in: Input): Output { return in.includes(\"hi\") }\n", "type_mismatch", "");
    // Non-bool predicate or invalid arg count in find / findIndex
    try expectCompileError(allocator, "export type Input = u64[]\n\nexport type Output = u64?\n\nexport default function (in: Input): Output { return in.find(x => x + 1) }\n", "type_mismatch", "");
    try expectCompileError(allocator, "export type Input = u64[]\n\nexport type Output = u64?\n\nexport default function (in: Input): Output { return in.findIndex(x => x == 1, 0) }\n", "type_mismatch", "");
    // string cannot use find / findIndex / append
    try expectCompileError(allocator, "export type Input = string\n\nexport type Output = u8?\n\nexport default function (in: Input): Output { return in.find(x => x == 'a') }\n", "type_mismatch", "list");
    try expectCompileError(allocator, "export type Input = string\n\nexport type Output = [u8[], u32]\n\nexport default function (in: Input): Output { return in.append('a') }\n", "type_mismatch", "list");
}
