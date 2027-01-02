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

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    try argv.append(scratch, abi_arg);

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

fn checkArenaInlineAndReset(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".Arena.init(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "inline_buf:") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "[1024]u8") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "inline_end:") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "fn reset(") != null);
}

fn checkNoIterationArena(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- unexpected iteration arena in entry ---\n{s}\n", .{bundle.entry.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "rewindRetainingCapacity") == null);
}

test "M5-1a: small loop (<= 1 KiB temp) uses Arena inline stack buffer with zero heap allocations" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < 12,
        \\    next: s => {
        \\      s.items = s.items.push(in + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const main_src =
        \\import makeSmall from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 200,
        \\    next: s => {
        \\      const tmp = makeSmall(s.i)
        \\      s.total += tmp.length + tmp[0] + tmp[11]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkArenaInlineAndReset, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "zero heap allocations for small iteration temps" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 44400), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.total_alloc_bytes);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "M5-1a: burst temporary (> 64 KiB) releases burst chunks via rewindRetainingCapacity -> reset(65536)" {
    const helper_src =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const count = in == 0 ? 12000 : 8
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < count,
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
        \\    while: s => s.i < 50,
        \\    next: s => {
        \\      const tmp = makeTemp(s.i)
        \\      s.total += tmp.length + tmp[0] + tmp[tmp.length - 1]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, checkArenaInlineAndReset, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++ counting_allocator_src ++
        \\test "burst loop and direct Arena reset(65536) release burst chunks" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 27184), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try std.testing.expect(counting.peak_live_bytes >= 96 * 1024);
        \\    try std.testing.expect(counting.free_count >= 1);
        \\
        \\    var direct: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var arena = zxc_abi.zx.Arena.init(direct.allocator());
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    // Small inline allocations, resize (grow/shrink), free, and rewind stay 100% off-heap.
        \\    var small = try alloc.alloc(u64, 8);
        \\    for (small, 0..) |*slot, idx| slot.* = idx + 1;
        \\    try std.testing.expect(alloc.resize(small, 16));
        \\    small = small.ptr[0..16];
        \\    try std.testing.expect(alloc.resize(small, 4));
        \\    small = small.ptr[0..4];
        \\    alloc.free(small);
        \\    const small2 = try alloc.alloc(u8, 512);
        \\    @memset(small2, 0x5a);
        \\    arena.rewindRetainingCapacity();
        \\    try std.testing.expectEqual(@as(usize, 0), direct.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), direct.free_count);
        \\
        \\    // Burst (> 64 KiB) spills to heap; rewindRetainingCapacity() -> reset(65536) frees burst immediately.
        \\    const burst = try alloc.alloc(u8, 128 * 1024);
        \\    @memset(burst, 0xa5);
        \\    try std.testing.expect(direct.live_bytes >= 128 * 1024);
        \\    try std.testing.expect(direct.alloc_count >= 1);
        \\    const allocs_before_rewind = direct.alloc_count;
        \\    arena.rewindRetainingCapacity();
        \\    try std.testing.expect(direct.free_count >= 1);
        \\    try std.testing.expect(direct.live_bytes <= 65536);
        \\
        \\    // Subsequent small allocation uses inline buffer without any new heap chunk.
        \\    const after_burst = try alloc.alloc(u8, 256);
        \\    @memset(after_burst, 0x3c);
        \\    try std.testing.expectEqual(allocs_before_rewind, direct.alloc_count);
        \\
        \\    // Retain leading small chunk (4 KiB <= 64 KiB) while releasing trailing burst chunk (128 KiB).
        \\    const kept = try alloc.alloc(u8, 4 * 1024);
        \\    @memset(kept, 0x11);
        \\    const live_after_kept = direct.live_bytes;
        \\    try std.testing.expect(live_after_kept >= 4 * 1024 and live_after_kept <= 65536);
        \\    const burst2 = try alloc.alloc(u8, 128 * 1024);
        \\    @memset(burst2, 0x22);
        \\    try std.testing.expect(direct.live_bytes >= 132 * 1024);
        \\    const frees_before_partial = direct.free_count;
        \\    arena.rewindRetainingCapacity();
        \\    try std.testing.expect(direct.free_count > frees_before_partial);
        \\    try std.testing.expectEqual(live_after_kept, direct.live_bytes);
        \\
        \\    arena.reset(0);
        \\    try std.testing.expectEqual(@as(usize, 0), direct.live_bytes);
        \\}
    );
}

test "M5-1b: pure non-allocating read-only loop helper does not emit zx_iteration_arena" {
    const helper_src =
        \\export type Input = u64[]
        \\export type Output = {
        \\  items: u64[],
        \\  total: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ items: in, i: 0, total: 0 }, {
        \\    while: s => s.i < s.items.length,
        \\    next: s => {
        \\      s.total += s.items[s.i]
        \\      s.i += 1
        \\    },
        \\    return: s => ({ items: s.items, total: s.total })
        \\  })
        \\}
    ;
    const wrapper_src =
        \\import scanReadonly from "./helper"
        \\
        \\export type Input = u64[]
        \\export type Output = {
        \\  items: u64[],
        \\  total: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  return scanReadonly(in)
        \\}
    ;
    const main_src =
        \\import scanReadonly from "./helper"
        \\import wrapReadonly from "./wrapper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const data: u64[] = [10, 20, 30, 40]
        \\  return loop({ i: 0, acc: 0 }, {
        \\    while: s => s.i < 50,
        \\    next: s => {
        \\      const direct = scanReadonly(data)
        \\      const nested = wrapReadonly(data)
        \\      s.acc += direct.total + direct.items.length + nested.total + nested.items.length
        \\      s.i += 1
        \\    },
        \\    return: s => s.acc
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
        .{ .path = "wrapper.zx", .source = wrapper_src },
    }, checkNoIterationArena, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "pure read-only helpers allocate zero bytes without iteration arena" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 10400), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "DX-12(1): genz ExpressionMap and Members rollbacks survive every allocation failure" {
    const sample_src =
        \\export type Input = {
        \\  items: u64[],
        \\  mode: u64
        \\}
        \\
        \\export type Output = {
        \\  values: u64[],
        \\  score: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const picked = match in.mode {
        \\    0 => in.items.length,
        \\    1 => in.items.length + 10,
        \\    _ => in.items.length + 20
        \\  }
        \\
        \\  return loop({ values: in.items, i: 0, score: picked }, {
        \\    while: s => s.i < 3,
        \\    next: s => {
        \\      const bonus = match s.i {
        \\        0 => picked,
        \\        _ => picked + s.i
        \\      }
        \\      s.values = s.values.push(bonus)[0]
        \\      s.score += bonus
        \\      s.i += 1
        \\    },
        \\    return: s => ({ values: s.values, score: s.score })
        \\  })
        \\}
    ;

    var parsed = try compiler.parse(std.testing.allocator, sample_src, "main.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(std.testing.allocator, parsed.value.parsed);

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    const DeterministicBacking = struct {
        child: std.mem.Allocator,
        const min_align: std.mem.Alignment = .@"64";

        fn effectiveAlignment(alignment: std.mem.Alignment) std.mem.Alignment {
            return if (@backingInt(alignment) < @backingInt(min_align)) min_align else alignment;
        }
        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            return self.child.rawAlloc(len, effectiveAlignment(alignment), ret_addr);
        }
        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            self.child.rawFree(memory, effectiveAlignment(alignment), ret_addr);
        }
    };

    var deterministic: DeterministicBacking = .{ .child = std.testing.allocator };

    const backing: std.mem.Allocator = .{
        .ptr = &deterministic,
        .vtable = &.{
            .alloc = DeterministicBacking.alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = DeterministicBacking.free,
        },
    };

    const Check = struct {
        fn emitOnce(alloc: std.mem.Allocator, program: compiler.ir.Program) !void {
            const code = try compiler.zig.emit(alloc, program);

            alloc.free(code);
        }
    };

    try std.testing.checkAllAllocationFailures(backing, Check.emitOnce, .{analyzed.value.ir});
}

test "DX-19(3): object field-level escape keeps unreturned sibling field in iteration scratch arena" {
    const helper_src =
        \\export type Input = {
        \\  base: u64,
        \\  len: u64
        \\}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < in.len,
        \\    next: s => {
        \\      s.items = s.items.push(in.base + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const make_pair_src =
        \\import makeBuf from "./helper"
        \\
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const tmp = {
        \\    keep: makeBuf({ base: in, len: 4 }),
        \\    scratch: makeBuf({ base: in + 100, len: 40 })
        \\  }
        \\  const n = tmp.scratch.length
        \\  return tmp.keep.push(n)[0]
        \\}
    ;
    const main_src =
        \\import makePair from "./make_pair"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 8,
        \\    next: s => {
        \\      const out = makePair(s.i)
        \\      s.total += out[0] + out[out.length - 1]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    const Check = struct {
        fn check(bundle: *const compiler.zig.ModuleBundle) !void {
            errdefer std.debug.print("--- entry ---\n{s}\n", .{bundle.entry.source});

            // `make_pair` returns `tmp.keep` and only reads `tmp.scratch.length`:
            // `scratch` stays in the caller's scratch/iteration arena when lowered inside the loop.
            try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
        }
    };

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "make_pair.zx", .source = make_pair_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, Check.check, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "field-level escape produces valid result and frees all heap memory" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    // sum_{i=0..7} (i + 40) = 28 + 320 = 348
        \\    try std.testing.expectEqual(@as(u64, 348), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "DX-19(3): inline object, tuple, and nested field-only literals keep scratch siblings off outer allocator" {
    const helper_src =
        \\export type Input = {
        \\  base: u64,
        \\  len: u64
        \\}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < in.len,
        \\    next: s => {
        \\      s.items = s.items.push(in.base + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const obj_src =
        \\import makeBuf from "./helper"
        \\
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const tmp = {
        \\    keep: makeBuf({ base: in, len: 4 }),
        \\    scratch: makeBuf({ base: in + 10, len: 4 })
        \\  }
        \\  return tmp.keep
        \\}
    ;
    const tuple_src =
        \\import makeBuf from "./helper"
        \\
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const pair: [u64[], u64[]] = [makeBuf({ base: in, len: 4 }), makeBuf({ base: in + 20, len: 4 })]
        \\  return pair[0]
        \\}
    ;
    const nested_src =
        \\import makeBuf from "./helper"
        \\
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const inner = {
        \\    k: makeBuf({ base: in, len: 4 }),
        \\    t: makeBuf({ base: in + 30, len: 4 })
        \\  }
        \\  const outer = {
        \\    keep: inner.k,
        \\    scratch: makeBuf({ base: in + 40, len: 4 })
        \\  }
        \\  return outer.keep
        \\}
    ;
    const main_src =
        \\import fromObj from "./obj"
        \\import fromTuple from "./tuple"
        \\import fromNested from "./nested"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, total: 0 }, {
        \\    while: s => s.i < 6,
        \\    next: s => {
        \\      const a = fromObj(s.i)
        \\      const b = fromTuple(s.i)
        \\      const c = fromNested(s.i)
        \\      s.total += a[0] + b[0] + c[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.total
        \\  })
        \\}
    ;

    const Check = struct {
        fn check(bundle: *const compiler.zig.ModuleBundle) !void {
            errdefer std.debug.print("--- entry ---\n{s}\n", .{bundle.entry.source});

            try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
        }
    };

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "obj.zx", .source = obj_src },
        .{ .path = "tuple.zx", .source = tuple_src },
        .{ .path = "nested.zx", .source = nested_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, Check.check, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "object, tuple, and nested field-only literals free all heap memory via iteration arena" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    // sum_{i=0..5} (3 * i) = 45
        \\    try std.testing.expectEqual(@as(u64, 45), out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    );
}

test "DX-19(3): whole-object escape retains all fields safely with no use-after-free" {
    const helper_src =
        \\export type Input = {
        \\  base: u64,
        \\  len: u64
        \\}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ items: empty, k: 0 }, {
        \\    while: s => s.k < in.len,
        \\    next: s => {
        \\      s.items = s.items.push(in.base + s.k)[0]
        \\      s.k += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;
    const make_both_src =
        \\import makeBuf from "./helper"
        \\
        \\export type Input = u64
        \\export type Output = {
        \\  keep: u64[],
        \\  scratch: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const tmp = {
        \\    keep: makeBuf({ base: in, len: 4 }),
        \\    scratch: makeBuf({ base: in + 50, len: 4 })
        \\  }
        \\  return tmp
        \\}
    ;
    const main_src =
        \\import makeBoth from "./make_both"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const both = makeBoth(7)
        \\  return both.keep[0] + both.keep[3] + both.scratch[0] + both.scratch[3]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "make_both.zx", .source = make_both_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, null, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "whole-object escape keeps both fields valid on outer allocator" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    // 7 + 10 + 57 + 60 = 134
        \\    try std.testing.expectEqual(@as(u64, 134), out);
        \\    try std.testing.expectEqual(@as(usize, 2), counting.alloc_count);
        \\}
    );
}

test "DX-19(3): auto loop capacity reservation for invariant scalar s.n = xs.length (no borrowed fields)" {
    const helper_src =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ i: 0, n: in.length, out: empty }, {
        \\    while: s => s.i < s.n,
        \\    next: s => {
        \\      s.out = s.out.push(s.i * 2)[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.out
        \\  })
        \\}
    ;
    const main_src =
        \\import build from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [
        \\    0, 1, 2, 3, 4, 5, 6, 7, 8, 9,
        \\    10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
        \\    20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
        \\    30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
        \\    40, 41, 42, 43, 44, 45, 46, 47, 48, 49,
        \\    50, 51, 52, 53, 54, 55, 56, 57, 58, 59,
        \\    60, 61, 62, 63
        \\  ]
        \\  const ys = build(xs)
        \\  return ys.length + ys[63]
        \\}
    ;

    const Check = struct {
        fn check(bundle: *const compiler.zig.ModuleBundle) !void {
            var found = std.mem.indexOf(u8, bundle.entry.source, "intCast(") != null;

            if (!found) {
                for (bundle.modules) |mod| {
                    if (std.mem.eql(u8, mod.name, "helper") and
                        std.mem.indexOf(u8, mod.source, "intCast(") != null)
                    {
                        found = true;
                    }
                }
            }

            if (!found) {
                std.debug.print("--- entry ---\n{s}\n", .{bundle.entry.source});

                for (bundle.modules) |mod| {
                    if (std.mem.eql(u8, mod.name, "helper")) {
                        std.debug.print("--- helper ---\n{s}\n", .{mod.source});
                    }
                }

                return error.TestExpectedResult;
            }
        }
    };

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
    }, Check.check, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "scalar n=xs.length loop pre-reserves once with zero reallocations" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    try std.testing.expectEqual(@as(u64, 190), out);
        \\    try std.testing.expectEqual(@as(usize, 1), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 64 * 8), counting.peak_live_bytes);
        \\}
    );
}

test "DX-19(3): auto loop capacity reservation for outer xs.length and multi-accumulator lockstep loop" {
    const outer_src =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ i: 0, out: empty }, {
        \\    while: s => s.i < in.length,
        \\    next: s => {
        \\      s.out = s.out.push(in[s.i] + 1)[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.out
        \\  })
        \\}
    ;
    const multi_src =
        \\export type Input = u64[]
        \\export type Output = {
        \\  a: u64[],
        \\  b: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const empty_a: u64[] = []
        \\  const empty_b: u64[] = []
        \\  return loop({ i: 0, a: empty_a, b: empty_b }, {
        \\    while: s => s.i < in.length,
        \\    next: s => {
        \\      const v = in[s.i]
        \\      s.a = s.a.push(v + 1)[0]
        \\      s.b = s.b.push(v * 2)[0]
        \\      s.i += 1
        \\    },
        \\    return: s => ({ a: s.a, b: s.b })
        \\  })
        \\}
    ;
    const main_src =
        \\import single from "./outer"
        \\import multi from "./multi"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [
        \\    0, 1, 2, 3, 4, 5, 6, 7, 8, 9,
        \\    10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
        \\    20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
        \\    30, 31, 32, 33, 34, 35, 36, 37, 38, 39
        \\  ]
        \\  const s = single(xs)
        \\  const m = multi(xs)
        \\  return s.length + s[39] + m.a[39] + m.b[39]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "outer.zx", .source = outer_src },
        .{ .path = "multi.zx", .source = multi_src },
    }, null, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "outer xs.length and multi-accumulator lockstep reserve once per output (3 allocs total)" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const out = try entry.callRawValue(counting.allocator());
        \\    // 40 + 40 + 40 + 78 = 198
        \\    try std.testing.expectEqual(@as(u64, 198), out);
        \\    // 1 alloc for single + 2 allocs for multi = 3 total, 0 reallocations!
        \\    try std.testing.expectEqual(@as(usize, 3), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 3 * 40 * 8), counting.peak_live_bytes);
        \\}
    );
}

test "DX-19(3): OOM safety negative and FailingAllocator zero-leak on auto-reserved loop" {
    const filter_src =
        \\export type Input = void
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\  const empty: u64[] = []
        \\  return loop({ i: 0, limit: 1000000000, out: empty }, {
        \\    while: s => s.i < s.limit,
        \\    next: s => {
        \\      s.out = s.i == 1000000001 ? s.out.push(s.i)[0] : s.out
        \\      s.i += 1
        \\    },
        \\    return: s => s.out
        \\  })
        \\}
    ;
    const reserve_src =
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\  const xs: u64[] = [
        \\    1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
        \\    11, 12, 13, 14, 15, 16, 17, 18, 19, 20
        \\  ]
        \\  const empty: u64[] = []
        \\  const out = loop({ i: 0, out: empty }, {
        \\    while: s => s.i < xs.length,
        \\    next: s => {
        \\      s.out = s.out.push(xs[s.i])[0]
        \\      s.i += 1
        \\    },
        \\    return: s => s.out
        \\  })
        \\  return out.length + out[19]
        \\}
    ;

    var parsed_filter = try compiler.parse(std.testing.allocator, filter_src, "filter.zx");

    defer parsed_filter.deinit();

    try std.testing.expect(parsed_filter.value == .parsed);

    var analyzed_filter = try compiler.analyze(std.testing.allocator, parsed_filter.value.parsed);

    defer analyzed_filter.deinit();

    try std.testing.expect(analyzed_filter.value == .ir);

    const emitted_filter = try compiler.zig.emit(std.testing.allocator, analyzed_filter.value.ir);

    defer std.testing.allocator.free(emitted_filter);

    // Conditional push over large integer literal must NOT emit `minimum = limit` pre-reservation.
    try std.testing.expect(std.mem.indexOf(u8, emitted_filter, "intCast(") == null);

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = reserve_src },
    }, null, "const std = @import(\"std\");\n" ++
        \\test "FailingAllocator on auto-reserved loop returns OutOfMemory with zero leaks" {
        \\    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
        \\    try std.testing.expectError(error.OutOfMemory, entry.callRawValue(failing.allocator()));
        \\    try std.testing.expectEqual(@as(usize, 0), failing.allocated_bytes);
        \\
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const ok = try entry.callRawValue(arena.allocator());
        \\    try std.testing.expectEqual(@as(u64, 40), ok);
        \\}
    );
}

test "DX-49(1): zx.Arena ownsPointer distinguishes own vs foreign inline and heap allocations and frees valid large slabs" {
    const src =
        \\export type Input = void
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return [1, 2, 3]
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = src },
    }, null, "const std = @import(\"std\");\nconst zxc_abi = @import(\"zxc_abi\");\n" ++
        \\test "ownsPointer distinguishes own vs foreign inline and heap allocations and frees large slabs" {
        \\    var arena_a = zxc_abi.zx.Arena.init(std.testing.allocator);
        \\    defer arena_a.deinit();
        \\    var arena_b = zxc_abi.zx.Arena.init(std.testing.allocator);
        \\    defer arena_b.deinit();
        \\
        \\    const alloc_a = arena_a.allocator();
        \\    const alloc_b = arena_b.allocator();
        \\
        \\    const inl = try alloc_a.alloc(u8, 64);
        \\    const small = try alloc_a.alloc(u8, 2048);
        \\    const b_slice = try alloc_b.alloc(u8, 2048);
        \\
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(inl.ptr), inl.len));
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(small.ptr), small.len));
        \\    try std.testing.expect(!arena_b.ownsPointer(@intFromPtr(inl.ptr), inl.len));
        \\    try std.testing.expect(!arena_b.ownsPointer(@intFromPtr(small.ptr), small.len));
        \\    try std.testing.expect(!arena_a.ownsPointer(@intFromPtr(inl.ptr) - 1, inl.len));
        \\    try std.testing.expect(!arena_a.ownsPointer(@intFromPtr(inl.ptr), arena_a.inline_buf.len + 1));
        \\    try std.testing.expect(!arena_a.ownsPointer(@intFromPtr(small.ptr) - 1, small.len));
        \\    try std.testing.expect(!arena_a.ownsPointer(@intFromPtr(small.ptr) + 1, arena_a.first.?.size));
        \\
        \\    alloc_a.free(small);
        \\    alloc_b.free(b_slice);
        \\
        \\    const large_1 = try alloc_a.alloc(u8, 8192);
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(large_1.ptr), large_1.len));
        \\    try std.testing.expect(!arena_b.ownsPointer(@intFromPtr(large_1.ptr), large_1.len));
        \\    alloc_a.free(large_1);
        \\
        \\    const large_2 = try alloc_a.alloc(u8, 8192);
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(large_2.ptr), large_2.len));
        \\    alloc_a.free(large_2);
        \\
        \\    const cached_1 = try alloc_a.alignedAlloc(u8, .@"64", 65536 - 64);
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(cached_1.ptr), cached_1.len));
        \\    alloc_a.free(cached_1);
        \\
        \\    const cached_2 = try alloc_a.alignedAlloc(u8, .@"64", 65536 - 64);
        \\    try std.testing.expect(arena_a.ownsPointer(@intFromPtr(cached_2.ptr), cached_2.len));
        \\    alloc_a.free(cached_2);
        \\}
    );
}

test "DX-49(1): zx.Arena.free panics on cross-arena small and large pointer frees" {
    const builtin = @import("builtin");

    if (builtin.single_threaded or (builtin.mode != .debug and builtin.mode != .safe)) return;

    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {}
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return [1, 2, 3]
        \\}
    ;

    var analysis = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = src }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    const free_fn_start = std.mem.indexOf(u8, bundle.types, "fn free(").?;
    const free_body = bundle.types[free_fn_start..];

    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bundle.types, "self.ownsPointer(mem_addr, memory.len)"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bundle.types, "\"zx.Arena.free: cross-arena small pointer\""));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bundle.types, "\"zx.Arena.free: cross-arena large pointer\""));

    const owns_idx = std.mem.indexOf(u8, free_body, "self.ownsPointer(mem_addr, memory.len)").?;
    const free_heads_idx = std.mem.indexOf(u8, free_body, "self.free_heads[cls]").?;

    try std.testing.expect(owns_idx < free_heads_idx);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const runner_src =
        \\const std = @import("std");
        \\const zxc_abi = @import("zxc_abi");
        \\
        \\pub fn main(init: std.process.Init) !void {
        \\    const alloc = init.arena.allocator();
        \\    const args = try init.minimal.args.toSlice(alloc);
        \\    if (args.len < 2) return error.MissingArg;
        \\
        \\    var arena_a = zxc_abi.zx.Arena.init(std.heap.page_allocator);
        \\    defer arena_a.deinit();
        \\    var arena_b = zxc_abi.zx.Arena.init(std.heap.page_allocator);
        \\    defer arena_b.deinit();
        \\
        \\    const alloc_a = arena_a.allocator();
        \\    const alloc_b = arena_b.allocator();
        \\
        \\    if (std.mem.eql(u8, args[1], "small")) {
        \\        const a_small = try alloc_a.alloc(u8, 2048);
        \\        alloc_b.free(a_small);
        \\    } else if (std.mem.eql(u8, args[1], "large")) {
        \\        const a_large = try alloc_a.alloc(u8, 8192);
        \\        alloc_b.free(a_large);
        \\    } else {
        \\        return error.InvalidArg;
        \\    }
        \\}
    ;

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_src });

    const opt_flag = if (builtin.mode == .debug) "-ODebug" else "-OReleaseSafe";

    const build_proc = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .dir = tmp.dir },
        .argv = &.{
            "zig",
            "build-exe",
            opt_flag,
            "-femit-bin=runner",
            "--dep",
            "zxc_abi",
            "-Mroot=runner.zig",
            "-Mzxc_abi=zxc_abi.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(build_proc.stdout);
        allocator.free(build_proc.stderr);
    }

    if (build_proc.term != .exited or build_proc.term.exited != 0) {
        std.debug.print("runner build failed:\n{s}\n{s}\n", .{ build_proc.stdout, build_proc.stderr });

        return error.ChildProcessFailed;
    }

    const small_proc = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .dir = tmp.dir },
        .argv = &.{ "./runner", "small" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });

    defer {
        allocator.free(small_proc.stdout);
        allocator.free(small_proc.stderr);
    }

    try std.testing.expect(small_proc.term != .exited or small_proc.term.exited != 0);
    try std.testing.expect(std.mem.indexOf(u8, small_proc.stderr, "zx.Arena.free: cross-arena small pointer") != null);

    const large_proc = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .dir = tmp.dir },
        .argv = &.{ "./runner", "large" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });

    defer {
        allocator.free(large_proc.stdout);
        allocator.free(large_proc.stderr);
    }

    try std.testing.expect(large_proc.term != .exited or large_proc.term.exited != 0);
    try std.testing.expect(std.mem.indexOf(u8, large_proc.stderr, "zx.Arena.free: cross-arena large pointer") != null);
}
