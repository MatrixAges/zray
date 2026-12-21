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
        \\    const App = @import("application");
        \\    pub fn callWith(alloc: @import("std").mem.Allocator, input: App.Input) !App.Output {{
        \\        return App.executeIn(alloc, input);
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
    \\    alloc_count: usize = 0,
    \\    total_alloc_bytes: usize = 0,
    \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
    \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    \\    }
    \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
    \\        self.alloc_count += 1;
    \\        self.total_alloc_bytes += len;
    \\        return ptr;
    \\    }
    \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        return self.child.rawResize(buf, alignment, new_len, ret_addr);
    \\    }
    \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        return self.child.rawRemap(buf, alignment, new_len, ret_addr);
    \\    }
    \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        self.child.rawFree(buf, alignment, ret_addr);
    \\    }
    \\};
;

fn bundleContains(bundle: *const compiler.zig.ModuleBundle, needle: []const u8) bool {
    if (std.mem.indexOf(u8, bundle.types, needle) != null) return true;
    if (std.mem.indexOf(u8, bundle.entry.source, needle) != null) return true;

    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, needle) != null) return true;
    }

    return false;
}

fn checkPlainDataCopy(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copyShallow(") == null);
    try std.testing.expect(bundleContains(bundle, "fn isPlainData("));
    try std.testing.expect(bundleContains(bundle, "fn isPlainFields("));
}

fn checkShallowCopyEmitted(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copyShallow(") != null);
    try std.testing.expect(bundleContains(bundle, "pub fn copyShallow("));
}

fn checkDeepCopyPreserved(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- entry ---\n{s}\n--- types ---\n{s}\n", .{ bundle.entry.source, bundle.types });

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copy(") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".copyShallow(") == null);
}

test "DX-11(1a): plain-data struct slice copy uses single allocator.dupe allocation" {
    const main_src =
        \\export type Point = {
        \\  x: u64,
        \\  y: u64
        \\}
        \\export type Input = Point[]
        \\export type Output = Point[]
        \\
        \\export default function (in: Input): Output {
        \\  return copy(in)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkPlainDataCopy, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "plain struct slice single alloc and independent storage" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const Point = @typeInfo(entry.App.Input).pointer.child;
        \\    const points = [_]Point{
        \\        .{ .x = 1, .y = 10 },
        \\        .{ .x = 2, .y = 20 },
        \\        .{ .x = 3, .y = 30 },
        \\        .{ .x = 4, .y = 40 },
        \\        .{ .x = 5, .y = 50 },
        \\        .{ .x = 6, .y = 60 },
        \\        .{ .x = 7, .y = 70 },
        \\        .{ .x = 8, .y = 80 },
        \\    };
        \\    const out = try entry.callWith(counting.allocator(), &points);
        \\    try std.testing.expectEqual(@as(usize, 1), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, points.len), out.len);
        \\    try std.testing.expect(@intFromPtr(out.ptr) != @intFromPtr(&points));
        \\    for (points, out) |expected, actual| {
        \\        try std.testing.expectEqual(expected.x, actual.x);
        \\        try std.testing.expectEqual(expected.y, actual.y);
        \\    }
        \\}
    );
}

test "DX-11(1a): plain-data tuple, optional, and tagged-union slices use single allocation each" {
    const main_src =
        \\export enum Tag {
        \\  Empty,
        \\  Num(u64)
        \\}
        \\export type Input = {
        \\  pairs: [u64, bool][],
        \\  opts: u64?[],
        \\  tags: Tag[]
        \\}
        \\export type Output = {
        \\  pairs: [u64, bool][],
        \\  opts: u64?[],
        \\  tags: Tag[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  return {
        \\    pairs: copy(in.pairs),
        \\    opts: copy(in.opts),
        \\    tags: copy(in.tags)
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkPlainDataCopy, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "plain tuple optional tagged-union slices single alloc each" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const Pair = @typeInfo(@FieldType(entry.App.Input, "pairs")).pointer.child;
        \\    const Tag = @typeInfo(@FieldType(entry.App.Input, "tags")).pointer.child;
        \\    const pairs = [_]Pair{ .{ 1, true }, .{ 2, false }, .{ 3, true }, .{ 4, false } };
        \\    const opts = [_]?u64{ 10, null, 30, 40 };
        \\    const tags = [_]Tag{ .Empty, .{ .Num = 7 }, .Empty, .{ .Num = 9 } };
        \\    const out = try entry.callWith(counting.allocator(), .{
        \\        .pairs = &pairs,
        \\        .opts = &opts,
        \\        .tags = &tags,
        \\    });
        \\    try std.testing.expectEqual(@as(usize, 3), counting.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 4), out.pairs.len);
        \\    try std.testing.expectEqual(@as(usize, 4), out.opts.len);
        \\    try std.testing.expectEqual(@as(usize, 4), out.tags.len);
        \\    try std.testing.expect(@intFromPtr(out.pairs.ptr) != @intFromPtr(&pairs));
        \\    try std.testing.expect(@intFromPtr(out.opts.ptr) != @intFromPtr(&opts));
        \\    try std.testing.expect(@intFromPtr(out.tags.ptr) != @intFromPtr(&tags));
        \\    try std.testing.expectEqual(@as(u64, 3), out.pairs[2][0]);
        \\    try std.testing.expectEqual(@as(?u64, null), out.opts[1]);
        \\    try std.testing.expectEqual(@as(u64, 9), out.tags[3].Num);
        \\}
    );
}

test "DX-11(1b): Pattern A copy(strings).push emits copyShallow with O(1) outer alloc and shared inner strings" {
    const main_src =
        \\export type Input = string[]
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\  return copy(in).push("z").value
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkShallowCopyEmitted, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "pattern A outer-only shallow copy shares inner string storage" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const items = [_][]const u8{ "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9" };
        \\    const out = try entry.callWith(counting.allocator(), &items);
        \\    try std.testing.expect(counting.alloc_count <= 2);
        \\    try std.testing.expectEqual(@as(usize, 11), out.len);
        \\    try std.testing.expect(@intFromPtr(out.ptr) != @intFromPtr(&items));
        \\    for (items, 0..) |expected, i| {
        \\        try std.testing.expectEqual(expected.ptr, out[i].ptr);
        \\        try std.testing.expectEqualStrings(expected, out[i]);
        \\    }
        \\    try std.testing.expectEqualStrings("z", out[10]);
        \\}
    );
}

test "DX-11(1b): Pattern B loop-initial copy(strings) emits copyShallow without deep-copying inner strings" {
    const main_src =
        \\export type Input = string[]
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ items: copy(in), i: 0 }, {
        \\    while: s => s.i < 3,
        \\    next: s => {
        \\      s.items = s.items.push("added").value
        \\      s.i += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkShallowCopyEmitted, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "pattern B loop-initial shallow copy shares inner string storage" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const items = [_][]const u8{ "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9" };
        \\    const out = try entry.callWith(counting.allocator(), &items);
        \\    try std.testing.expect(counting.alloc_count <= 4);
        \\    try std.testing.expectEqual(@as(usize, 13), out.len);
        \\    try std.testing.expect(@intFromPtr(out.ptr) != @intFromPtr(&items));
        \\    for (items, 0..) |expected, i| {
        \\        try std.testing.expectEqual(expected.ptr, out[i].ptr);
        \\        try std.testing.expectEqualStrings(expected, out[i]);
        \\    }
        \\    try std.testing.expectEqualStrings("added", out[10]);
        \\    try std.testing.expectEqualStrings("added", out[12]);
        \\}
    );
}

test "DX-11(1b): Pattern B nested object loop-initial copy(strings) emits copyShallow" {
    const main_src =
        \\export type Input = string[]
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ i: 0, box: { items: copy(in) } }, {
        \\    while: s => s.i < 2,
        \\    next: s => {
        \\      s.box = { items: s.box.items.push("tail").value }
        \\      s.i += 1
        \\    },
        \\    return: s => s.box.items
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkShallowCopyEmitted, "const std = @import(\"std\");\n" ++ counting_allocator_src ++
        \\test "pattern B depth-2 nested field shallow copy shares inner strings" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var counting: CountingAllocator = .{ .child = arena.allocator() };
        \\    const items = [_][]const u8{ "n0", "n1", "n2", "n3", "n4", "n5", "n6", "n7" };
        \\    const out = try entry.callWith(counting.allocator(), &items);
        \\    try std.testing.expect(counting.alloc_count <= 4);
        \\    try std.testing.expectEqual(@as(usize, 10), out.len);
        \\    for (items, 0..) |expected, i| {
        \\        try std.testing.expectEqual(expected.ptr, out[i].ptr);
        \\    }
        \\    try std.testing.expectEqualStrings("tail", out[8]);
        \\    try std.testing.expectEqualStrings("tail", out[9]);
        \\}
    );
}

test "DX-11(1b) soundness: nested element mutation in loop preserves deep copy" {
    const main_src =
        \\export type Input = u64[][]
        \\export type Output = u64[][]
        \\
        \\export default function (in: Input): Output {
        \\  return loop({ items: copy(in), i: 0 }, {
        \\    while: s => s.i < 1,
        \\    next: s => {
        \\      s.items = s.items.with(0, s.items[0].push(99).value)
        \\      s.i += 1
        \\    },
        \\    return: s => s.items
        \\  })
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkDeepCopyPreserved, "const std = @import(\"std\");\n" ++
        \\test "nested list mutation inside loop stays deep copy" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const row0 = [_]u64{ 1, 2 };
        \\    const row1 = [_]u64{ 3, 4 };
        \\    const rows = [_][]const u64{ &row0, &row1 };
        \\    const out = try entry.callWith(arena.allocator(), &rows);
        \\    try std.testing.expectEqual(@as(usize, 2), out.len);
        \\    try std.testing.expectEqual(@as(usize, 3), out[0].len);
        \\    try std.testing.expectEqual(@as(u64, 99), out[0][2]);
        \\    try std.testing.expect(@intFromPtr(out[0].ptr) != @intFromPtr(&row0));
        \\    try std.testing.expect(@intFromPtr(out[1].ptr) != @intFromPtr(&row1));
        \\    try std.testing.expectEqual(@as(u64, 1), row0[0]);
        \\    try std.testing.expectEqual(@as(u64, 2), row0[1]);
        \\}
    );
}

test "DX-11(1b) soundness: direct copy of struct containing lists preserves deep copy" {
    const main_src =
        \\export type Box = {
        \\  items: string[],
        \\  count: u64
        \\}
        \\export type Input = Box
        \\export type Output = Box
        \\
        \\export default function (in: Input): Output {
        \\  return copy(in)
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkDeepCopyPreserved, "const std = @import(\"std\");\n" ++
        \\test "struct containing lists stays deep copy with independent inner strings" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const items = [_][]const u8{ "alpha", "beta" };
        \\    const out = try entry.callWith(arena.allocator(), .{ .items = &items, .count = 7 });
        \\    try std.testing.expectEqual(@as(u64, 7), out.count);
        \\    try std.testing.expectEqual(@as(usize, 2), out.items.len);
        \\    try std.testing.expect(@intFromPtr(out.items.ptr) != @intFromPtr(&items));
        \\    try std.testing.expect(out.items[0].ptr != items[0].ptr);
        \\    try std.testing.expect(out.items[1].ptr != items[1].ptr);
        \\    try std.testing.expectEqualStrings("alpha", out.items[0]);
        \\    try std.testing.expectEqualStrings("beta", out.items[1]);
        \\}
    );
}

test "DX-11(1b) soundness: non-loop copy of nested list with element mutation preserves deep copy" {
    const main_src =
        \\export type Input = u64[][]
        \\export type Output = {
        \\  orig_len: u64,
        \\  updated: u64[][]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\  const ys = copy(in)
        \\  const zs = ys.with(0, ys[0].push(99).value)
        \\  return {
        \\    orig_len: in[0].length,
        \\    updated: zs
        \\  }
        \\}
    ;

    try runEmittedModulesTest(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, checkDeepCopyPreserved, "const std = @import(\"std\");\n" ++
        \\test "direct copy of nested list stays deep copy with full isolation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const row0 = [_]u64{ 1, 2 };
        \\    const row1 = [_]u64{ 3, 4 };
        \\    const rows = [_][]const u64{ &row0, &row1 };
        \\    const out = try entry.callWith(arena.allocator(), &rows);
        \\    try std.testing.expectEqual(@as(u64, 2), out.orig_len);
        \\    try std.testing.expectEqual(@as(usize, 3), out.updated[0].len);
        \\    try std.testing.expectEqual(@as(u64, 99), out.updated[0][2]);
        \\    try std.testing.expect(@intFromPtr(out.updated[0].ptr) != @intFromPtr(&row0));
        \\    try std.testing.expect(@intFromPtr(out.updated[1].ptr) != @intFromPtr(&row1));
        \\}
    );
}
