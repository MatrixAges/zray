const std = @import("std");
const compiler = @import("compiler");

fn runEmittedModulesTest(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    check_source: ?fn (bundle: *const compiler.zig.ModuleBundle) anyerror!void,
    runner_code: []const u8,
) !void {
    var analysis = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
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
        \\    pub fn callRawValue(alloc: @import("std").mem.Allocator) !@import("application").Output {{
        \\        return @import("application").executeValue(alloc, {{}});
        \\    }}
        \\    pub fn callExecuteArena(arena: *@import("std").heap.ArenaAllocator) !@import("application").Output {{
        \\        return @import("application").execute(arena, {{}});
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

    try argv.appendSlice(scratch, &.{ "zig", "test", "--dep", "application", "--dep", "zxc_abi", root_arg, "--dep", "zxc_abi" });

    const uses_standard = for (bundle.native_modules.import_names) |name| {
        if (std.mem.eql(u8, name, "zxc_standard")) break true;
    } else false;

    if (uses_standard) try argv.appendSlice(scratch, &.{ "--dep", "zxc_standard" });

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });
        if (uses_standard) try argv.appendSlice(scratch, &.{ "--dep", "zxc_standard" });

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    try argv.append(scratch, abi_arg);

    if (uses_standard) {
        try argv.appendSlice(scratch, &.{
            "--dep", "zxc_abi",
            "--dep", "sha256_backend",
            "--dep", "bytes_backend",
            "-Mzxc_standard=../std/src/root.zig",
            "-Msha256_backend=../std/src/crypto/sha256.zig",
            "-Mbytes_backend=../std/src/bytes/fast.zig",
        });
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
        std.debug.print("emitted runner failed:\n{s}\n{s}\n--- entry ---\n{s}\n--- types ---\n{s}\n", .{ proc.stdout, proc.stderr, bundle.entry.source, bundle.types });

        return error.ChildProcessFailed;
    }
}

const counting_allocator_src =
    \\const CountingAllocator = struct {
    \\    child: std.mem.Allocator,
    \\    live_bytes: usize = 0,
    \\    peak_live_bytes: usize = 0,
    \\    total_alloc_bytes: usize = 0,
    \\    alloc_count: usize = 0,
    \\    free_count: usize = 0,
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
    \\        self.free_count += 1;
    \\        self.child.rawFree(buf, alignment, ret_addr);
    \\    }
    \\};
;

test "BT-17: zx.Arena graded small-block freelist and LargeNode rawFree/rawRemap" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [7]
        \\  return xs.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "small freelist reuse (32B..4096B) and LargeNode immediate free/remap" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var arena = zxc_abi.zx.Arena.init(counting.allocator());
        \\        defer arena.deinit();
        \\        const alloc = arena.allocator();
        \\
        \\        // Exhaust inline_buf first, then repeatedly alloc & free 128B blocks so freelist reuses chunks.
        \\        const hold = try alloc.alloc(u8, 1200);
        \\        @memset(hold, 0xaa);
        \\        const allocs_after_chunk = counting.alloc_count;
        \\        const peak_after_chunk = counting.peak_live_bytes;
        \\        for (0..500) |i| {
        \\            const blk = try alloc.alloc(u8, 128);
        \\            blk[0] = @truncate(i);
        \\            alloc.free(blk);
        \\        }
        \\        try std.testing.expectEqual(allocs_after_chunk, counting.alloc_count);
        \\        try std.testing.expectEqual(peak_after_chunk, counting.peak_live_bytes);
        \\
        \\        // Large (> 4096B) blocks link as LargeNode and free/remap immediately to child.
        \\        for (0..20) |i| {
        \\            const large = try alloc.alloc(u8, 8192);
        \\            large[0] = @truncate(i);
        \\            const grown = try alloc.realloc(large, 16384);
        \\            try std.testing.expect(grown.len == 16384);
        \\            alloc.free(grown);
        \\        }
        \\        try std.testing.expect(counting.free_count >= 20);
        \\        try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkReclaimingExecute(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_exec_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "defer zx_exec_arena.deinit();") != null);
}

test "BT-17: reclaiming execute wrapper, nested outer-arena rewind, ListUpdate & s.buf=[] reuse" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_seed_row: u64[] = []
        \\  const seed: u64[][] = Array.filled(4, empty_seed_row)
        \\  const total_grid = loop({ outer: 0, grid: seed, sum: 0 }, {
        \\    while: s => s.outer < 200,
        \\    next: s => {
        \\      const idx = s.outer % 4
        \\      const empty_row: u64[] = []
        \\      const next_row = loop({ j: 0, buf: empty_row }, {
        \\        while: r => r.j < 64,
        \\        next: r => {
        \\          r.buf = r.buf.push(s.outer + r.j)[0]
        \\          r.j += 1
        \\        },
        \\        return: r => r.buf
        \\      })
        \\      s.grid[idx] = next_row
        \\      s.sum += s.grid[idx][63]
        \\      s.outer += 1
        \\    },
        \\    return: s => s.sum
        \\  })
        \\
        \\  // Exclusive loop-state s.buf = [] reset reuses capacity via len = 0
        \\  const empty_buf: u64[] = []
        \\  const str_total = loop({ i: 0, buf: empty_buf, acc: 0 }, {
        \\    while: s => s.i < 300,
        \\    next: s => {
        \\      s.buf = s.buf.push(65 + (s.i % 26))[0]
        \\      if (s.buf.length >= 64) {
        \\        s.acc += s.buf[0] + s.buf.length
        \\        s.buf = []
        \\      }
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.buf.length
        \\  })
        \\  return total_grid + str_total
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkReclaimingExecute, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "execute reclaims transient heap and OOM safety holds" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer std_arena.deinit();
        \\    const out = try entry.callExecuteArena(&std_arena);
        \\    try std.testing.expectEqual(@as(u64, 33106), out);
        \\    // Must not accumulate 200 * 64 u64 vectors in monotonic std_arena!
        \\    try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\
        \\    try std.testing.checkAllAllocationFailures(
        \\        std.testing.allocator,
        \\        struct {
        \\            fn run(alloc: std.mem.Allocator) !void {
        \\                var a = std.heap.ArenaAllocator.init(alloc);
        \\                defer a.deinit();
        \\                const v = try entry.callExecuteArena(&a);
        \\                try std.testing.expectEqual(@as(u64, 33106), v);
        \\            }
        \\        }.run,
        \\        .{},
        \\    );
        \\}
    );
}

test "BT-17: Map.setOwned slice-value overwrite Drop and negative aliasing safety" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_row: u64[] = []
        \\  const empty_map: Map<u64, u64[]> = Map.empty()
        \\  // Exclusive owned-slice Map overwrite frees replaced slice on each overwrite
        \\  const m_res = loop({ i: 0, m: empty_map }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const key = s.i % 8
        \\      const v = loop({ k: 0, buf: empty_row }, {
        \\        while: r => r.k < 32,
        \\        next: r => {
        \\          r.buf = r.buf.push(s.i + r.k)[0]
        \\          r.k += 1
        \\        },
        \\        return: r => r.buf
        \\      })
        \\      s.m = s.m.set(key, v)[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.m
        \\  })
        \\
        \\  // Negative safety test: shallow snapshot alias shares backing buffers -> must NOT double-free or UAF
        \\  const base_list: u64[][] = [[1, 2, 3], [4, 5, 6]]
        \\  const alias_list = base_list
        \\  const updated_list = loop({ k: 0, xs: base_list }, {
        \\    while: s => s.k < 1,
        \\    next: s => {
        \\      s.xs[0] = [99, 100]
        \\      s.k += 1
        \\    },
        \\    return: s => s.xs
        \\  })
        \\  const list_ok = alias_list[0][0] == 1 && updated_list[0][0] == 99
        \\
        \\  const m0: Map<u64, u64[]> = Map.empty()
        \\  const base_map = m0.set(1, [7, 8, 9])[0]
        \\  const alias_map = base_map
        \\  const updated_map = base_map.set(1, [10, 11])[0]
        \\  const a1 = alias_map.get(1) ?? empty_row
        \\  const u1 = updated_map.get(1) ?? empty_row
        \\  const map_ok = a1[0] == 7 && u1[0] == 10
        \\
        \\  const g3 = m_res.get(3) ?? empty_row
        \\  return g3[0] + (list_ok ? 10 : 0) + (map_ok ? 20 : 0)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkReclaimingExecute, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "Map.setOwned bounds peak memory and aliased snapshot remains valid" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer std_arena.deinit();
        \\    const out = try entry.callExecuteArena(&std_arena);
        \\    // key 3 last updated at i = 251 (248 + 3 = 251); + 10 + 20 = 281
        \\    try std.testing.expectEqual(@as(u64, 281), out);
        \\    try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\}
    );
}

test "BT-17: loop-capture escape prevents scratch UAF and Destructure try reclaims scratch" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\function buildIndex(n: u64): { bases: u64[], total: u64 } {
        \\  const bases0: u64[] = Array.withCapacity(n + 1)
        \\  const meta = loop({ i: 0, total: 0, bases: bases0 }, {
        \\    while: s => s.i < n,
        \\    next: s => {
        \\      s.bases = s.bases.appendAssumeCapacity(s.total)
        \\      s.total += (s.i % 7) + 1
        \\      s.i += 1
        \\    },
        \\    return: s => ({ bases: s.bases.appendAssumeCapacity(s.total), total: s.total })
        \\  })
        \\
        \\  const packed0: u64[] = Array.withCapacity(n * 4)
        \\  const packed_buf = loop({ i: 0, buf: packed0 }, {
        \\    while: s => s.i < n,
        \\    next: s => {
        \\      const b = meta.bases[s.i]
        \\      s.buf = s.buf.appendAssumeCapacity(b)
        \\      s.buf = s.buf.appendAssumeCapacity(b + 1)
        \\      s.buf = s.buf.appendAssumeCapacity(b + 2)
        \\      s.buf = s.buf.appendAssumeCapacity(b + 3)
        \\      s.i += 1
        \\    },
        \\    return: s => s.buf
        \\  })
        \\
        \\  const folded_packed = loop({ i: 0, acc: 0 }, {
        \\    while: s => s.i < packed_buf.length,
        \\    next: s => {
        \\      s.acc = s.acc ^ (packed_buf[s.i] + s.i)
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  return { bases: meta.bases, total: meta.total ^ folded_packed }
        \\}
        \\
        \\function buildTemp(n: u64): u64[] {
        \\  if (n == 0) {
        \\    throw error.Empty
        \\  }
        \\  const tmp0: u64[] = Array.withCapacity(n)
        \\  return loop({ i: 0, buf: tmp0 }, {
        \\    while: s => s.i < n,
        \\    next: s => {
        \\      s.buf = s.buf.appendAssumeCapacity(s.i * 3 + 7)
        \\      s.i += 1
        \\    },
        \\    return: s => s.buf
        \\  })
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const idx = buildIndex(64)
        \\
        \\  // 100 * 256 * 8 = 200 KiB + 65 * 8 = 520 B churn before folding idx.bases:
        \\  // must reclaim scratch per call while keeping returned idx.bases intact.
        \\  const temp_sum = loop({ k: 0, acc: 0 }, {
        \\    while: s => s.k < 101,
        \\    next: s => {
        \\      const [err, buf] = try buildTemp(s.k < 100 ? 256 : 65)
        \\      if (err != null) {
        \\        s.acc += 0
        \\      } else {
        \\        s.acc += buf[0] + buf.length
        \\      }
        \\      s.k += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  const bases_fold = loop({ i: 0, acc: 0 }, {
        \\    while: s => s.i < idx.bases.length,
        \\    next: s => {
        \\      s.acc += idx.bases[s.i] * (s.i + 1)
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  return idx.total + bases_fold + temp_sum
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkReclaimingExecute, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "loop-capture escape survives and destructure try reclaims scratch" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer std_arena.deinit();
        \\    const out = try entry.callExecuteArena(&std_arena);
        \\    // idx.total = 253 ^ 288 = 477, bases_fold = 357695, temp_sum = 100 * 263 + 72 = 26372
        \\    try std.testing.expectEqual(@as(u64, 384544), out);
        \\    try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\}
    );
}

test "BT-17: fail-closed budget prevents aliasing corruption on deep const chain loop reset" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const init_buf: u64[] = [7, 8]
        \\  const empty_buf: u64[] = []
        \\  return loop({ step: 0, buf: init_buf, kept: empty_buf, acc: 0 }, {
        \\    while: s => s.step < 6,
        \\    next: s => {
        \\      const a0 = s.buf
        \\      const a1 = a0
        \\      const a2 = a1
        \\      const a3 = a2
        \\      const a4 = a3
        \\      const a5 = a4
        \\      const a6 = a5
        \\      const a7 = a6
        \\      const a8 = a7
        \\      const a9 = a8
        \\      const a10 = a9
        \\      const a11 = a10
        \\      s.acc += s.kept.is_not_empty ? s.kept[0] : 0
        \\      s.kept = a11
        \\      s.buf = []
        \\      s.buf = s.buf.push(s.step * 10 + 1).value.push(s.step * 10 + 2).value
        \\      s.step += 1
        \\    },
        \\    return: s => s.acc + (s.kept.is_not_empty ? s.kept[0] : 0) + s.buf[0]
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkReclaimingExecute, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "deep alias chain loop reset preserves kept slice without UAF or overwrite" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\    defer std_arena.deinit();
        \\    const out = try entry.callExecuteArena(&std_arena);
        \\    try std.testing.expectEqual(@as(u64, 163), out);
        \\}
    );
}

fn checkNestedStructSliceAndDrop(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    const has_val_slice = std.mem.indexOf(u8, bundle.types, "zx.Slice(val_") != null or
        std.mem.indexOf(u8, bundle.entry.source, "zx.Slice(val_") != null;

    try std.testing.expect(has_val_slice);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "zx.Slice(typ_") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx.Slice(typ_") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx.drop(") != null);
}

test "TK-1 / MVS-5: nested struct list preserves 24B zx.Slice cap and drops exact cap" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type Row = { nums: u64[], tag: u64 }
        \\
        \\export default function (in: Input): Output {
        \\  const ring0: Row[] = Array.withCapacity(4)
        \\  const ring1 = loop({ k: 0, ring: ring0 }, {
        \\    while: r => r.k < 4,
        \\    next: r => {
        \\      r.ring = r.ring.push(makeRow(r.k + 1000)).value
        \\      r.k += 1
        \\    },
        \\    return: r => r.ring
        \\  })
        \\
        \\  return loop({ i: 0, ring: ring1, acc: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const idx = s.i % 4
        \\      s.ring[idx] = makeRow(s.i)
        \\      s.acc += s.ring[idx].nums[0] + s.ring[idx].nums[16] + s.ring[idx].tag
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.ring[0].nums[1] + s.ring[3].tag
        \\  })
        \\}
        \\
        \\function makeRow(seed: u64): Row {
        \\  const nums0: u64[] = []
        \\  const nums = loop({ j: 0, buf: nums0 }, {
        \\    while: r => r.j < 17,
        \\    next: r => {
        \\      r.buf = r.buf.push(seed * 31 + r.j).value
        \\      r.j += 1
        \\    },
        \\    return: r => r.buf
        \\  })
        \\  return { nums, tag: seed + 100 }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNestedStructSliceAndDrop, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "nested struct list drops exact cap with bounded peak and OOM safety" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 1283276), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\
        \\    try std.testing.checkAllAllocationFailures(
        \\        std.testing.allocator,
        \\        struct {
        \\            fn run(alloc: std.mem.Allocator) !void {
        \\                var a = std.heap.ArenaAllocator.init(alloc);
        \\                defer a.deinit();
        \\                const v = try entry.callExecuteArena(&a);
        \\                try std.testing.expectEqual(@as(u64, 1283276), v);
        \\            }
        \\        }.run,
        \\        .{},
        \\    );
        \\}
    );
}

fn checkTransferDrop(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx.drop(") != null);
}

test "TK-1 / MVS-5: transfer-path ListUpdate reclaims evicted LRU payloads via zx.drop" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type Node = { key: u64, next: u64, payload: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty_u8: u8[] = []
        \\  const empty_nodes: Node[] = []
        \\
        \\  return loop({ i: 0, nodes: empty_nodes, acc: 0 }, {
        \\    while: s => s.i < 320,
        \\    next: s => {
        \\      const buf0: u8[] = Array.withCapacity(2048)
        \\      const payload = loop({ j: 0, buf: buf0 }, {
        \\        while: r => r.j < 2048,
        \\        next: r => {
        \\          r.buf = r.buf.appendAssumeCapacity((s.i + r.j).trunc_u8)
        \\          r.j += 1
        \\        },
        \\        return: r => r.buf
        \\      })
        \\      const p0: u64 = payload[0]
        \\      const p_last: u64 = payload[2047]
        \\      const node: Node = { key: s.i, next: s.i, payload }
        \\
        \\      if (s.i >= 16) {
        \\        const prev = s.i - 1
        \\        const ev_slot = s.i - 16
        \\        s.nodes[prev].next = s.i
        \\        s.nodes[ev_slot] = { key: 0, next: 0, payload: empty_u8 }
        \\        s.acc += s.nodes[prev].next
        \\      }
        \\
        \\      s.nodes = s.nodes.push(node).value
        \\      s.acc += p0 + p_last
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.nodes[0].payload.length + s.nodes[319].payload.length + s.nodes[319].key
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkTransferDrop, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "transfer-path LRU eviction bounds peak memory and leaks zero bytes" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 122791), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 128 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkNoDropOnAliasedBinding(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx.drop(") == null);
}

test "MVS-5 soundness: aliased Scope binding pushed to two slots must NOT double-free" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type Slot = { nums: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  const ring0: Slot[] = [{ nums: empty }, { nums: empty }]
        \\
        \\  return loop({ i: 0, ring: ring0, acc: 0 }, {
        \\    while: s => s.i < 20,
        \\    next: s => {
        \\      const shared: u64[] = [s.i, s.i + 1, s.i + 2]
        \\      s.ring[0] = { nums: shared }
        \\      s.ring[1] = { nums: shared }
        \\      s.acc += s.ring[0].nums[0] + s.ring[1].nums[2]
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.ring[0].nums[0] + s.ring[1].nums[1]
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNoDropOnAliasedBinding, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "aliased Scope binding written to two slots does not double-free" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 459), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkNoDuplicateCallAndCallValue(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    var saw_call_value = false;

    for (bundle.modules) |mod| {
        errdefer std.debug.print("--- module {s} ---\n{s}\n", .{ mod.name, mod.source });

        const has_call = std.mem.indexOf(u8, mod.source, "pub fn call(") != null;
        const has_call_value = std.mem.indexOf(u8, mod.source, "pub fn callValue(") != null;

        if (has_call_value) {
            saw_call_value = true;
        }

        try std.testing.expect(!(has_call and has_call_value));
    }

    try std.testing.expect(saw_call_value);
}

test "MVS-5 dual-ABI deduplication: flat represented-input scalar-output helper avoids duplicate call/callValue" {
    const helper_src =
        \\export type Data = { xs: u64[], ys: u64[] }
        \\
        \\export type Input = Data
        \\export type Output = u64
        \\
        \\export default function score(in: Input): Output {
        \\  const n = in.xs.length < in.ys.length ? in.xs.length : in.ys.length
        \\
        \\  return loop({ i: 0, acc: 0 }, {
        \\    while: s => s.i < n,
        \\    next: s => {
        \\      s.acc += in.xs[s.i] * 3 + in.ys[s.i]
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
    ;

    const main_src =
        \\import score from "./helper"
        \\
        \\import type { Data } from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const d0: Data = { xs: [10, 20, 30], ys: [1, 2, 3] }
        \\  const base = score(d0)
        \\  const xs0: u64[] = [1, 2]
        \\  const ys0: u64[] = [4, 5]
        \\
        \\  const loop_sum = loop({ k: 0, xs: xs0, ys: ys0, acc: 0 }, {
        \\    while: s => s.k < 8,
        \\    next: s => {
        \\      s.xs = s.xs.push(s.k + 3).value
        \\      s.ys = s.ys.push(s.k + 6).value
        \\      s.acc += score({ xs: s.xs, ys: s.ys })
        \\      s.k += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  return base + loop_sum
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "helper.zx", .source = helper_src },
        .{ .path = "main.zx", .source = main_src },
    }, checkNoDuplicateCallAndCallValue, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "flat represented-input scalar-output helper emits single callValue ABI" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 1206), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "MVS-6: scalar MutProject preserves ListUpdate zx.drop on eviction" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type Node = { key: u64, next: u64, payload: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty_u8: u8[] = []
        \\  const empty_nodes: Node[] = []
        \\
        \\  return loop({ i: 0, nodes: empty_nodes, acc: 0 }, {
        \\    while: s => s.i < 320,
        \\    next: s => {
        \\      const buf0: u8[] = Array.withCapacity(2048)
        \\      const payload = loop({ j: 0, buf: buf0 }, {
        \\        while: r => r.j < 2048,
        \\        next: r => {
        \\          r.buf = r.buf.appendAssumeCapacity((s.i + r.j).trunc_u8)
        \\          r.j += 1
        \\        },
        \\        return: r => r.buf
        \\      })
        \\      const p0: u64 = payload[0]
        \\      const p_last: u64 = payload[2047]
        \\      const node: Node = { key: s.i, next: s.i, payload }
        \\
        \\      if (s.i >= 16) {
        \\        const prev = s.i - 1
        \\        const ev_slot = s.i - 16
        \\        mut prev_node = s.nodes[prev]
        \\        prev_node.next = s.i
        \\        s.nodes[ev_slot] = { key: 0, next: 0, payload: empty_u8 }
        \\        s.acc += s.nodes[prev].next
        \\      }
        \\
        \\      s.nodes = s.nodes.push(node).value
        \\      s.acc += p0 + p_last
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.nodes[0].payload.length + s.nodes[319].payload.length + s.nodes[319].key
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkTransferDrop, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "scalar MutProject preserves ListUpdate zx.drop and bounds peak memory" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 122791), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 128 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "MVS-6 soundness: heap MutProject aliasing blocks unsafe zx.drop" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type Slot = { nums: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  const ring0: Slot[] = [{ nums: empty }, { nums: empty }]
        \\
        \\  return loop({ i: 0, ring: ring0, acc: 0 }, {
        \\    while: s => s.i < 20,
        \\    next: s => {
        \\      const shared: u64[] = [s.i, s.i + 1, s.i + 2]
        \\      mut p0 = s.ring[0]
        \\      p0.nums = shared
        \\      mut p1 = s.ring[1]
        \\      p1.nums = shared
        \\      s.ring[0] = { nums: empty }
        \\      s.acc += s.ring[1].nums[0] + s.ring[1].nums[2]
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.ring[0].nums.length + s.ring[1].nums[1]
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNoDropOnAliasedBinding, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "heap MutProject aliasing blocks unsafe zx.drop without double-free" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 440), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkMapCollisionPaths(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(
        std.mem.indexOf(u8, bundle.entry.source, ".setOwned(") != null or
            std.mem.indexOf(u8, bundle.entry.source, ".set(") != null,
    );

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".getOrPutDefaultPtr(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".getOrPutDefaultEntry(") != null);
}

test "MVS-6: Map.set and getOrPutDefaultPtr fast-path survive heavy SwissTable tag collisions" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const m0: Map<u64, u64> = Map.empty()
        \\  const m1 = loop({ i: 0, m: m0 }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const key = s.i * 17 + 3
        \\      s.m = s.m.set(key, s.i * 31 + 5).value
        \\      s.i += 1
        \\    },
        \\    return: s => s.m
        \\  })
        \\
        \\  const m2 = loop({ i: 0, m: m1 }, {
        \\    while: s => s.i < 128,
        \\    next: s => {
        \\      const key = s.i * 17 + 3
        \\      s.m = s.m.set(key, s.i * 101 + 7).value
        \\      s.i += 1
        \\    },
        \\    return: s => s.m
        \\  })
        \\
        \\  const m_sum = loop({ i: 0, acc: 0 }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const key = s.i * 17 + 3
        \\      const expected = s.i < 128 ? s.i * 101 + 7 : s.i * 31 + 5
        \\      const got = m2.get(key).or_zero
        \\      if (got != expected) {
        \\        throw error.MapMismatch
        \\      }
        \\      s.acc += got
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  const buckets0: Map<string, u64[]> = Map.empty()
        \\  const buckets1 = loop({ i: 0, buckets: buckets0 }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const idx = s.i % 128
        \\      const k = `k_${idx}`
        \\      mut bucket = s.buckets.get(k) ?? []
        \\      bucket = bucket.push(s.i + 1).value
        \\      s.i += 1
        \\    },
        \\    return: s => s.buckets
        \\  })
        \\
        \\  const counts0: Map<string, u64> = Map.empty()
        \\  const counts1 = loop({ i: 0, counts: counts0 }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const idx = s.i % 128
        \\      const k = `k_${idx}`
        \\      mut cnt = s.counts.get(k) ?? 0
        \\      cnt += s.i + 1
        \\      s.i += 1
        \\    },
        \\    return: s => s.counts
        \\  })
        \\
        \\  const empty_u64: u64[] = []
        \\  const str_sum = loop({ j: 0, acc: 0 }, {
        \\    while: s => s.j < 128,
        \\    next: s => {
        \\      const k = `k_${s.j}`
        \\      const b = buckets1.get(k) ?? empty_u64
        \\      const c = counts1.get(k).or_zero
        \\      if (b.length != 2 || c != b[0] + b[1]) {
        \\        throw error.BucketMismatch
        \\      }
        \\      s.acc += b[0] + b[1] + c
        \\      s.j += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\
        \\  return m_sum + str_sum + m2.size + buckets1.size + counts1.size
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkMapCollisionPaths, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "Map.set and getOrPutDefaultPtr survive tag collisions with zero leaks and OOM safety" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 1648640), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\
        \\    try std.testing.checkAllAllocationFailures(
        \\        std.testing.allocator,
        \\        struct {
        \\            fn run(alloc: std.mem.Allocator) !void {
        \\                var a = std.heap.ArenaAllocator.init(alloc);
        \\                defer a.deinit();
        \\                const v = try entry.callExecuteArena(&a);
        \\                try std.testing.expectEqual(@as(u64, 1648640), v);
        \\            }
        \\        }.run,
        \\        .{},
        \\    );
        \\}
    );
}

fn checkAnyModuleTransferDrop(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer {
        std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

        for (bundle.modules) |mod| {
            std.debug.print("--- module {s} ---\n{s}\n", .{ mod.name, mod.source });
        }
    }

    if (std.mem.indexOf(u8, bundle.entry.source, "zx.drop(") != null) {
        return;
    }

    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "zx.drop(") != null) {
            return;
        }
    }

    return error.TestExpectedEqual;
}

test "MVS-6: copy(in.backing.slice(...)) LruNode eviction with scalar MutProject emits zx.drop" {
    const lru_src =
        \\export type Input = { backing: u8[] }
        \\export type Output = u64
        \\export type LruNode = { key: u64, next: u64, payload: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty_u8: u8[] = []
        \\  const empty_nodes: LruNode[] = []
        \\
        \\  return loop({ i: 0, nodes: empty_nodes, acc: 0 }, {
        \\    while: s => s.i < 320,
        \\    next: s => {
        \\      const plen: u64 = 2048
        \\      const off: u64 = (s.i * 13) % 2048
        \\      const payload = copy(in.backing.slice(off, off + plen))
        \\      const p0: u64 = payload[0]
        \\      const p_last: u64 = payload[plen - 1]
        \\      const node: LruNode = { key: s.i, next: s.i, payload }
        \\
        \\      if (s.i >= 16) {
        \\        const prev = s.i - 1
        \\        const ev_slot = s.i - 16
        \\        mut p = s.nodes[prev]
        \\        p.next = s.i
        \\        s.nodes[ev_slot] = { key: 0, next: 0, payload: empty_u8 }
        \\        s.acc += s.nodes[prev].next
        \\      }
        \\
        \\      s.nodes = s.nodes.push(node).value
        \\      s.acc += p0 + p_last
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc + s.nodes[0].payload.length + s.nodes[319].payload.length + s.nodes[319].key
        \\  })
        \\}
    ;

    const main_src =
        \\import lru from "./lru"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const buf0: u8[] = Array.withCapacity(4096)
        \\
        \\  const backing = loop({ k: 0, buf: buf0 }, {
        \\    while: r => r.k < 4096,
        \\    next: r => {
        \\      r.buf = r.buf.appendAssumeCapacity((r.k * 7 + 3).trunc_u8)
        \\      r.k += 1
        \\    },
        \\    return: r => r.buf
        \\  })
        \\
        \\  return lru({ backing })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "lru.zx", .source = lru_src },
        .{ .path = "main.zx", .source = main_src },
    }, checkAnyModuleTransferDrop, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "copy(in.backing.slice(...)) LruNode eviction preserves zx.drop and bounds peak memory" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 134695), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 128 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "MVS-6 soundness: Scope-bound MutProject aliasing non-scalar field blocks unsafe zx.drop" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\export type LruNode = { key: u64, next: u64, payload: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\  const empty_u8: u8[] = []
        \\  const nodes0: LruNode[] = [
        \\    { key: 0, next: 1, payload: empty_u8 },
        \\    { key: 1, next: 0, payload: empty_u8 }
        \\  ]
        \\
        \\  return loop({ step: 0, nodes: nodes0, acc: 0 }, {
        \\    while: s => s.step < 20,
        \\    next: s => {
        \\      const p0: u8[] = [s.step.trunc_u8, (s.step + 1).trunc_u8, (s.step + 2).trunc_u8]
        \\      const p1: u8[] = [(s.step + 10).trunc_u8, (s.step + 11).trunc_u8, (s.step + 12).trunc_u8]
        \\      s.nodes[0] = { key: s.step, next: 1, payload: p0 }
        \\      s.nodes[1] = { key: s.step + 1, next: 0, payload: p1 }
        \\
        \\      mut a = s.nodes[0]
        \\      const leaked = a.payload
        \\      s.nodes[1] = { ...s.nodes[1], payload: leaked }
        \\      s.nodes[0] = { key: 0, next: 0, payload: empty_u8 }
        \\
        \\      const v0: u64 = s.nodes[1].payload[0]
        \\      const v2: u64 = s.nodes[1].payload[2]
        \\      s.acc += v0 + v2
        \\      s.step += 1
        \\    },
        \\    return: s => s.acc + s.nodes[0].payload.length + s.nodes[1].payload[1]
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkNoDropOnAliasedBinding, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "Scope-bound MutProject aliasing non-scalar field blocks unsafe zx.drop without double-free" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 440), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkIterationBatchReclaims(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);

    try std.testing.expect(
        std.mem.indexOf(u8, bundle.entry.source, "callValue(zx_iteration_allocator,") != null or
            std.mem.indexOf(u8, bundle.entry.source, "call(zx_iteration_allocator,") != null,
    );
}

test "MVS-6: interner_100k batch loop passes zx_iteration_allocator and rewinds per iteration" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_keys: string[] = []
        \\  const keys = loop({ i: 0, buf: empty_keys }, {
        \\    while: s => s.i < 256,
        \\    next: s => {
        \\      const k = `key_${s.i % 128}`
        \\      s.buf = s.buf.push(k).value
        \\      s.i += 1
        \\    },
        \\    return: s => s.buf
        \\  })
        \\
        \\  return loop({ round: 0, acc: 0 }, {
        \\    while: s => s.round < 32,
        \\    next: s => {
        \\      s.acc += internBatch(keys)
        \\      s.round += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
        \\
        \\function internBatch(keys: string[]): u64 {
        \\  const m0: Map<string, u64> = Map.empty()
        \\
        \\  return loop({ i: 0, m: m0, s: 0 }, {
        \\    while: st => st.i < keys.length,
        \\    next: st => {
        \\      const key = keys[st.i]
        \\      const next_id = st.m.size + 1
        \\      mut id = st.m.get(key) ?? next_id
        \\      st.s += id
        \\      st.i += 1
        \\    },
        \\    return: st => st.s + st.m.size
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkIterationBatchReclaims, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "internBatch reuses zx_iteration_arena with exact checksum and bounded peak live bytes" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 532480), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 64 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkMutCalleeSkipsIterationAllocator(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "call(zx_iteration_allocator,") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "callValue(zx_iteration_allocator,") == null);

    try std.testing.expect(
        std.mem.indexOf(u8, bundle.entry.source, "call(allocator,") != null or
            std.mem.indexOf(u8, bundle.entry.source, "callValue(allocator,") != null,
    );
}

test "MVS-6 soundness: mut-param callee in loop skips zx_iteration_allocator so mutated Map survives" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const empty_keys: string[] = []
        \\  const keys = loop({ i: 0, buf: empty_keys }, {
        \\    while: s => s.i < 32,
        \\    next: s => {
        \\      s.buf = s.buf.push(`item_${s.i}`).value
        \\      s.i += 1
        \\    },
        \\    return: s => s.buf
        \\  })
        \\
        \\  const m0: Map<string, u64> = Map.empty()
        \\  const res = loop({ i: 0, m: m0, acc: 0 }, {
        \\    while: s => s.i < 32,
        \\    next: s => {
        \\      const k = keys[s.i]
        \\      s.acc += insertMut(mut s.m, k, s.i + 10)
        \\      s.i += 1
        \\    },
        \\    return: s => ({ m: s.m, acc: s.acc })
        \\  })
        \\
        \\  const after = loop({ j: 0, sum: 0 }, {
        \\    while: s => s.j < 32,
        \\    next: s => {
        \\      s.sum += res.m.get(keys[s.j]).or_zero
        \\      s.j += 1
        \\    },
        \\    return: s => s.sum
        \\  })
        \\
        \\  return res.acc + after + res.m.size
        \\}
        \\
        \\function insertMut(mut dst: Map<string, u64>, key: string, val: u64): u64 {
        \\  mut slot = dst.get(key) ?? val
        \\  const next = slot + 1
        \\  slot = next
        \\  return next
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkMutCalleeSkipsIterationAllocator, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "mut-param callee keeps Map allocations in durable allocator across loop iterations" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 1728), out);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "MVS-6: Map.withCapacity(n) pre-allocates single backing allocation with n==0 and OOM safety" {
    const main_src =
        \\export type Input = u64
        \\
        \\export type Output = Map<u64, u64>
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<u64, u64> = Map.withCapacity(in)
        \\
        \\    return m
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "reserve once, insert without rehash, and propagate allocation failures" {
        \\    const app = @import("application");
        \\    const n = 100_000;
        \\    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer storage.deinit();
        \\
        \\    var counting: CountingAllocator = .{ .child = storage.allocator() };
        \\    const alloc = counting.allocator();
        \\    var map = try app.executeValue(alloc, n);
        \\    // One allocation for entries and one shared by bucket slots and control bytes.
        \\    const initial_allocs = counting.alloc_count;
        \\    try std.testing.expectEqual(@as(usize, 2), initial_allocs);
        \\    try std.testing.expectEqual(@as(u64, 0), map.size());
        \\
        \\    for (0..n) |i| {
        \\        _ = try map.getOrPutDefaultPtr(alloc, i, i + 1);
        \\    }
        \\    try std.testing.expectEqual(initial_allocs, counting.alloc_count);
        \\    try std.testing.expectEqual(@as(u64, n), map.size());
        \\    try std.testing.expectEqual(@as(?u64, n), map.get(n - 1));
        \\
        \\    var empty = try app.executeValue(alloc, 0);
        \\    try std.testing.expectEqual(@as(u64, 0), empty.size());
        \\    try std.testing.expectEqual(initial_allocs, counting.alloc_count);
        \\
        \\    _ = try empty.getOrPutDefaultPtr(alloc, 7, 42);
        \\    try std.testing.expectEqual(@as(u64, 1), empty.size());
        \\    try std.testing.expectEqual(@as(?u64, 42), empty.get(7));
        \\
        \\    for (0..initial_allocs) |i| {
        \\        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = i });
        \\        try std.testing.expectError(error.OutOfMemory, app.executeValue(failing.allocator(), n));
        \\        try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
        \\    }
        \\}
    );
}

test "MVS-6: Map.withCapacity frontend diagnostics reject invalid arity and target types" {
    const cases = .{
        .{ "const m: Map<u64, u64> = Map.withCapacity()", "m.size", "one argument" },
        .{ "const m: Map<u64, u64> = Map.withCapacity(1, 2)", "m.size", "one argument" },
        .{ "const m = Map.withCapacity(8)", "m.size", "a declared Map type" },
        .{ "const xs: u64[] = Map.withCapacity(8)", "xs.length", "a Map target type" },
    };

    inline for (cases) |case| {
        const main_src =
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\
        ++ "    " ++ case[0] ++ "\n\n    return " ++ case[1] ++ "\n}\n";

        var analysis = try compiler.project.analyze(std.testing.allocator, &.{
            .{ .path = "main.zx", .source = main_src },
        }, .{ .entry = "main.zx", .root_dir = "/project" });

        defer analysis.deinit();

        try std.testing.expect(analysis.value == .diagnostic);

        const diagnostic = analysis.value.diagnostic;

        errdefer std.debug.print("{s}: {s}\n", .{ case[0], diagnostic.message });

        try std.testing.expectEqual(.type_mismatch, diagnostic.code);
        try std.testing.expectEqualStrings("Map.withCapacity requires " ++ case[2], diagnostic.message);
    }
}

test "MVS-6: zx.Arena large_cache reuses 32KiB..4MiB 64B-aligned slabs and bounds peak memory" {
    const main_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [7]
        \\
        \\    return xs.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "large slab reuse, in-place growth, and eviction" {
        \\    const alignment = comptime std.mem.Alignment.fromByteUnits(64);
        \\    const kib = 1024;
        \\    const mib = 1024 * kib;
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var arena = zxc_abi.zx.Arena.init(counting.allocator());
        \\        defer arena.deinit();
        \\        const alloc = arena.allocator();
        \\
        \\        for (0..20) |_| {
        \\            const a = try alloc.alignedAlloc(u8, alignment, 64 * kib);
        \\            const b = try alloc.alignedAlloc(u8, alignment, 128 * kib);
        \\            try std.testing.expectEqual(@as(usize, 2), counting.alloc_count);
        \\            try std.testing.expect(@intFromPtr(a.ptr) % 64 == 0);
        \\            try std.testing.expect(@intFromPtr(b.ptr) % 64 == 0);
        \\
        \\            alloc.free(a);
        \\            alloc.free(b);
        \\            arena.rewindRetainingCapacity();
        \\        }
        \\        try std.testing.expectEqual(@as(usize, 0), counting.free_count);
        \\        try std.testing.expectEqual(@as(usize, 384 * kib), counting.peak_live_bytes);
        \\
        \\        // The 64-byte header leaves just under 128 KiB in the first slab.
        \\        var buf = try alloc.alignedAlloc(u8, alignment, 64 * kib);
        \\        buf[0] = 0x5a;
        \\        try std.testing.expect(alloc.resize(buf, 96 * kib));
        \\        buf.len = 96 * kib;
        \\        const original = @intFromPtr(buf.ptr);
        \\        const grown = alloc.remap(buf, 128 * kib - 64) orelse return error.TestUnexpectedResult;
        \\        try std.testing.expectEqual(original, @intFromPtr(grown.ptr));
        \\        try std.testing.expectEqual(@as(u8, 0x5a), grown[0]);
        \\        try std.testing.expect(!alloc.resize(grown, grown.len + 1));
        \\        try std.testing.expect(alloc.remap(grown, grown.len + 1) == null);
        \\        alloc.free(grown);
        \\
        \\        arena.reset(0);
        \\        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\
        \\        const first = try alloc.alignedAlloc(u8, alignment, 4 * mib - 64);
        \\        const second = try alloc.alignedAlloc(u8, alignment, 4 * mib - 64);
        \\        const overflow = try alloc.alignedAlloc(u8, alignment, 64 * kib);
        \\        const frees = counting.free_count;
        \\        alloc.free(first);
        \\        alloc.free(second);
        \\        try std.testing.expectEqual(frees, counting.free_count);
        \\
        \\        alloc.free(overflow);
        \\        try std.testing.expectEqual(frees + 1, counting.free_count);
        \\        try std.testing.expectEqual(@as(usize, 8 * mib), counting.live_bytes);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "BT-17: nested zx.Arena unwraps root child and shares large_cache without double-rounding" {
    const main_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [7]
        \\
        \\    return xs.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "sibling arenas reuse root slabs and reset zero frees directly" {
        \\    const alignment = comptime std.mem.Alignment.fromByteUnits(64);
        \\    const slab_bytes: usize = 5 * 1024 * 1024;
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\
        \\    {
        \\        var outer = zxc_abi.zx.Arena.init(counting.allocator());
        \\        defer outer.deinit();
        \\
        \\        var inner1 = zxc_abi.zx.Arena.init(outer.allocator());
        \\        _ = try inner1.allocator().alignedAlloc(u8, alignment, 2_752_512);
        \\        _ = try inner1.allocator().alignedAlloc(u8, alignment, 655_360);
        \\        try std.testing.expectEqual(@as(usize, 2), counting.alloc_count);
        \\        try std.testing.expectEqual(slab_bytes, counting.live_bytes);
        \\
        \\        inner1.rewindRetainingCapacity();
        \\        try std.testing.expectEqual(@as(usize, 0), counting.free_count);
        \\        try std.testing.expectEqual(slab_bytes, counting.live_bytes);
        \\
        \\        var inner2 = zxc_abi.zx.Arena.init(outer.allocator());
        \\        _ = try inner2.allocator().alignedAlloc(u8, alignment, 2_752_512);
        \\        _ = try inner2.allocator().alignedAlloc(u8, alignment, 655_360);
        \\        try std.testing.expectEqual(@as(usize, 2), counting.alloc_count);
        \\
        \\        inner1.deinit();
        \\        inner2.deinit();
        \\        try std.testing.expectEqual(@as(usize, 0), counting.free_count);
        \\        try std.testing.expectEqual(slab_bytes, counting.live_bytes);
        \\
        \\        var inner3 = zxc_abi.zx.Arena.init(outer.allocator());
        \\        _ = try inner3.allocator().alignedAlloc(u8, alignment, 128 * 1024);
        \\        try std.testing.expectEqual(@as(usize, 3), counting.alloc_count);
        \\
        \\        inner3.reset(0);
        \\        inner3.deinit();
        \\        try std.testing.expect(counting.free_count >= 1);
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkMappedFiles(source: []const u8, types: []const u8) !void {
    for ([_][]const u8{ "mapFileWith(", "mapFileBytesWith(" }) |method| {
        const start = std.mem.indexOf(u8, source, method) orelse return error.MissingMappedFileCall;
        const call = std.mem.sliceTo(source[start..], ';');

        try std.testing.expect(std.mem.indexOf(u8, call, "&zx_abi.zx.Arena.registerMappedIfArena") != null);
    }

    const start = std.mem.indexOf(u8, types, "fn clearMapped(") orelse return error.MissingMappedCleanup;
    const end = std.mem.indexOfPos(u8, types, start + 3, "fn ") orelse types.len;

    try std.testing.expect(std.mem.indexOf(u8, types[start..end], ".munmap(") != null);
}

test "BT-25: fs.mapFile and fs.mapFileBytes unmap on Arena.deinit and Arena.reset with zero leaks and safe fallbacks" {
    const source =
        \\import fs from "std:fs"
        \\
        \\export type Input = { path: string, raw: bool }
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    if (in.raw) {
        \\        return fs.mapFileBytes(in.path)
        \\    }
        \\
        \\    return fs.mapFile(in.path).bytes
        \\}
    ;

    const runner =
        \\const std = @import("std");
        \\const testing = std.testing;
        \\const gen = @import("app.zig");
        \\const Arena = @import("zxc_abi").zx.Arena;
        \\
    ++ counting_allocator_src ++
        \\
        \\test "mapped ranges live until reset or deinit and foreign allocators own their bytes" {
        \\    var tmp = testing.tmpDir(.{});
        \\    defer tmp.cleanup();
        \\
        \\    const io = testing.io;
        \\    const text = "plain ASCII text followed by café 茶\n";
        \\    const binary = "\xff\x00\x80";
        \\
        \\    try tmp.dir.writeFile(io, .{ .sub_path = "text", .data = text });
        \\    try tmp.dir.writeFile(io, .{ .sub_path = "binary", .data = binary });
        \\    try tmp.dir.writeFile(io, .{ .sub_path = "empty", .data = "" });
        \\
        \\    var paths = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer paths.deinit();
        \\
        \\    const valid: gen.Input = .{ .path = try tmp.dir.realPathFileAlloc(io, "text", paths.allocator()), .raw = false };
        \\    const raw: gen.Input = .{ .path = try tmp.dir.realPathFileAlloc(io, "binary", paths.allocator()), .raw = true };
        \\    const invalid: gen.Input = .{ .path = raw.path, .raw = false };
        \\    const empty = try tmp.dir.realPathFileAlloc(io, "empty", paths.allocator());
        \\
        \\    var counting: CountingAllocator = .{ .child = testing.allocator };
        \\    {
        \\        var arena = Arena.init(counting.allocator());
        \\        defer arena.deinit();
        \\
        \\        for (0..5) |round| {
        \\            if (round != 0) {
        \\                arena.reset(0);
        \\                try testing.expect(arena.mapped_head == null);
        \\            }
        \\
        \\            const alloc = arena.allocator();
        \\            const mapped = try gen.executeIn(alloc, valid, io);
        \\            const bytes = try gen.executeIn(alloc, raw, io);
        \\
        \\            switch (@import("builtin").os.tag) {
        \\                .linux, .macos => {
        \\                    const head = arena.mapped_head orelse return error.MissingMapping;
        \\                    try testing.expect(head.bytes.ptr == bytes.ptr);
        \\                    const previous = head.next orelse return error.MissingMapping;
        \\                    try testing.expect(previous.bytes.ptr == mapped.ptr);
        \\                },
        \\                else => {},
        \\            }
        \\
        \\            for ([_]bool{ false, true }) |as_bytes| {
        \\                const result = try gen.executeIn(alloc, .{ .path = empty, .raw = as_bytes }, io);
        \\                try testing.expectEqual(@as(usize, 0), result.len);
        \\            }
        \\
        \\            try testing.expectError(error.InvalidUtf8, gen.executeIn(alloc, invalid, io));
        \\            try testing.expectEqualStrings(text, mapped);
        \\            try testing.expectEqualSlices(u8, binary, bytes);
        \\        }
        \\    }
        \\
        \\    try testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try testing.expectEqual(counting.alloc_count, counting.free_count);
        \\
        \\    var arena = std.heap.ArenaAllocator.init(testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try testing.expectError(error.InvalidUtf8, gen.execute(&arena, invalid, io));
        \\    try testing.expectEqualStrings(text, try gen.execute(&arena, valid, io));
        \\    try testing.expectEqualSlices(u8, binary, try gen.execute(&arena, raw, io));
        \\
        \\    for ([_]gen.Input{ valid, raw }, [_][]const u8{ text, binary }) |input, expected| {
        \\        const owned = try gen.executeIn(testing.allocator, input, io);
        \\        defer testing.allocator.free(owned);
        \\
        \\        try testing.expectEqualSlices(u8, expected, owned);
        \\    }
        \\}
    ;

    const allocator = std.testing.allocator;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    try checkMappedFiles(bundle.source, bundle.types);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const io = std.testing.io;

    try tmp.dir.writeFile(io, .{ .sub_path = "app.zig", .data = bundle.source });
    try tmp.dir.writeFile(io, .{ .sub_path = "abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(io, .{ .sub_path = "runner.zig", .data = runner });

    var args = std.heap.ArenaAllocator.init(allocator);

    defer args.deinit();

    const scratch = args.allocator();
    const path = try tmp.dir.realPathFileAlloc(io, ".", scratch);

    const proc = try std.process.run(allocator, io, .{
        .argv = &.{
            "zig", "test",
            "--dep", "zxc_abi",
            "--dep", "zxc_standard",
            try std.fmt.allocPrint(scratch, "-Mroot={s}/runner.zig", .{path}),
            try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}/abi.zig", .{path}),
            "--dep", "zxc_abi",
            "--dep", "sha256_backend",
            "--dep", "bytes_backend",
            "-Mzxc_standard=../std/src/root.zig",
            "-Msha256_backend=../std/src/crypto/sha256.zig",
            "-Mbytes_backend=../std/src/bytes/fast.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer allocator.free(proc.stdout);
    defer allocator.free(proc.stderr);

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("emitted runner failed:\n{s}\n{s}\n", .{ proc.stdout, proc.stderr });

        return error.ChildProcessFailed;
    }
}

fn checkEphemeralScratchRewind(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    const src = bundle.entry.source;
    const loop_pos = std.mem.indexOf(u8, src, "while (") orelse return error.MissingLoop;
    const pre_loop = src[0..loop_pos];
    var count: usize = 0;
    var offset: usize = 0;
    const needle = "zx_iteration_arena.rewindRetainingCapacity();";

    while (std.mem.indexOfPos(u8, pre_loop, offset, needle)) |idx| {
        count += 1;
        offset = idx + needle.len;
    }

    try std.testing.expectEqual(@as(usize, 2), count);
}

test "MVS-6: ephemeral top-level scalar calls rewind zx_iteration_arena immediately" {
    const main_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const w1 = work(262144)
        \\  const w2 = work(262144)
        \\
        \\  return loop({ r: 0, acc: w1 + w2 }, {
        \\    while: s => s.r < 4,
        \\    next: s => {
        \\      const ck = work(262144)
        \\      s.acc += ck
        \\      s.r += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
        \\
        \\function work(n: u64): u64 {
        \\  if (n.is_zero) {
        \\    throw error.Invalid
        \\  }
        \\
        \\  const a: u64[] = Array.filled(n, 1)
        \\  const b = a.with(0, 7)
        \\
        \\  return b[0] + b[n - 1] + b.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkEphemeralScratchRewind, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "ephemeral non-loop scalar calls reuse single iteration slab and keep peak 1x" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var std_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer std_arena.deinit();
        \\        const out = try entry.callExecuteArena(&std_arena);
        \\        try std.testing.expectEqual(@as(u64, 1572912), out);
        \\        try std.testing.expect(counting.peak_live_bytes < 5 * 1024 * 1024);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "KIT-6O: zx.Arena chunk bump-tip realloc and remap grow 64B..4096B in-place without extra allocs or copies" {
    const main_src =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [7]
        \\
        \\    return xs.length
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, null, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "chunk bump-tip remap grows 64B..4096B in-place" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var arena = zxc_abi.zx.Arena.init(counting.allocator());
        \\        defer arena.deinit();
        \\        const alloc = arena.allocator();
        \\
        \\        const hold = try alloc.alloc(u8, 1024);
        \\        @memset(hold, 0x11);
        \\        const prime = try alloc.alloc(u8, 4096);
        \\        @memset(prime, 0x22);
        \\        const pad = try alloc.alloc(u8, 64);
        \\        @memset(pad, 0x33);
        \\
        \\        var buf = try alloc.alignedAlloc(u8, comptime std.mem.Alignment.fromByteUnits(64), 64);
        \\        buf[0] = 0x5a;
        \\        buf[63] = 0xa5;
        \\        const orig_addr = @intFromPtr(buf.ptr);
        \\        const allocs_after_chunk = counting.alloc_count;
        \\
        \\        for ([_]usize{ 128, 256, 512, 1024, 2048, 4096 }) |next_len| {
        \\            const grown = alloc.remap(buf, next_len) orelse return error.TestUnexpectedResult;
        \\            try std.testing.expectEqual(orig_addr, @intFromPtr(grown.ptr));
        \\            try std.testing.expectEqual(@as(u8, 0x5a), grown[0]);
        \\            try std.testing.expectEqual(@as(u8, 0xa5), grown[63]);
        \\            grown[next_len - 1] = 0x7e;
        \\            buf = @alignCast(grown);
        \\        }
        \\
        \\        try std.testing.expectEqual(allocs_after_chunk, counting.alloc_count);
        \\        try std.testing.expectEqual(@as(u8, 0x7e), buf[4095]);
        \\        alloc.free(buf);
        \\        alloc.free(pad);
        \\        alloc.free(prime);
        \\        alloc.free(hold);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

fn checkCacheLineMinCap(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- types ---\n{s}\n", .{bundle.types});

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "@divTrunc(32, elem_size)") != null);
}

test "KIT-6Q: Arena untouched deinit/rewind, lazy large_cache reuse, and 32B sizeClass-0 u16 min_cap" {
    const main_src =
        \\export type Input = void
        \\
        \\export type Output = u16[]
        \\
        \\export default function (in: Input): Output {
        \\    const init_xs: u16[] = []
        \\
        \\    return loop({ i: 0, xs: init_xs }, {
        \\        while: s => s.i < 16,
        \\        next: s => {
        \\            s.xs = s.xs.push(s.i.trunc_u16).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkCacheLineMinCap, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "KIT-6Q runtime checks" {
        \\    const debug_rt = (std.c.getenv("ZXC_RT_SCRUB") != null) or (std.c.getenv("ZXC_RT_GUARD") != null);
        \\
        \\    var c0: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        const res = try entry.callRawValue(c0.allocator());
        \\        defer c0.allocator().free(res);
        \\        try std.testing.expectEqual(@as(usize, 16), res.len);
        \\        try std.testing.expectEqual(@as(u16, 15), res[15]);
        \\        try std.testing.expectEqual(@as(usize, 1), c0.alloc_count);
        \\        try std.testing.expectEqual(@as(usize, 32), c0.total_alloc_bytes);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), c0.live_bytes);
        \\
        \\    var c1: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var a0 = zxc_abi.zx.Arena.init(c1.allocator());
        \\    a0.rewindRetainingCapacity();
        \\    a0.deinit();
        \\    try std.testing.expectEqual(@as(usize, 0), c1.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), c1.free_count);
        \\    try std.testing.expectEqual(@as(usize, 0), c1.live_bytes);
        \\
        \\    var c2: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var a1 = zxc_abi.zx.Arena.init(c2.allocator());
        \\        defer a1.deinit();
        \\        const alloc1 = a1.allocator();
        \\        for (0..100) |iter| {
        \\            const buf = try alloc1.alloc(u8, 256);
        \\            buf[0] = @truncate(iter);
        \\            buf[255] = 0x5a;
        \\            std.mem.doNotOptimizeAway(buf);
        \\            a1.rewindRetainingCapacity();
        \\        }
        \\    }
        \\    if (!debug_rt) {
        \\        try std.testing.expectEqual(@as(usize, 0), c2.alloc_count);
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), c2.live_bytes);
        \\
        \\    var c3: CountingAllocator = .{ .child = std.testing.allocator };
        \\    {
        \\        var a2 = zxc_abi.zx.Arena.init(c3.allocator());
        \\        defer a2.deinit();
        \\        const alloc2 = a2.allocator();
        \\        for (0..10) |iter| {
        \\            const buf = try alloc2.alloc(u8, 32768);
        \\            buf[0] = @truncate(iter);
        \\            buf[32767] = 0x3c;
        \\            std.mem.doNotOptimizeAway(buf);
        \\            alloc2.free(buf);
        \\        }
        \\        if (!debug_rt) {
        \\            try std.testing.expectEqual(@as(usize, 1), c3.alloc_count);
        \\        }
        \\    }
        \\    try std.testing.expectEqual(@as(usize, 0), c3.live_bytes);
        \\}
    );
}
