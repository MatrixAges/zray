const std = @import("std");
const bitset_rx = @import("bitset_rx");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const roaring = zsimd.roaring;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const CfgSpec = struct {
    num_blocks: u64,
    def_offsets: []const u32,
    defs: []const u32,
    use_offsets: []const u32,
    uses: []const u32,
    succ_offsets: []const u32,
    succs: []const u32,
    optimize: bool,
};

fn unwrapOutput(raw: anytype) bitset_rx.Output {
    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn runRx(arena: *Arena, spec: CfgSpec) !bitset_rx.Output {
    const raw = try bitset_rx.execute(arena, .{
        .num_blocks = spec.num_blocks,
        .def_offsets = spec.def_offsets,
        .defs = spec.defs,
        .use_offsets = spec.use_offsets,
        .uses = spec.uses,
        .succ_offsets = spec.succ_offsets,
        .succs = spec.succs,
        .optimize = spec.optimize,
    });

    return unwrapOutput(raw);
}

fn verifyCfgParity(allocator: std.mem.Allocator, spec: CfgSpec) !bitset_rx.Output {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const rx_out = try runRx(&arena, spec);
    const n: usize = @intCast(spec.num_blocks);
    var block_uses = try allocator.alloc(roaring.RoaringBitmap, n);

    defer {
        for (block_uses) |*bm| bm.deinit(allocator);

        allocator.free(block_uses);
    }

    var block_defs = try allocator.alloc(roaring.RoaringBitmap, n);

    defer {
        for (block_defs) |*bm| bm.deinit(allocator);

        allocator.free(block_defs);
    }

    var live_in = try allocator.alloc(roaring.RoaringBitmap, n);

    defer {
        for (live_in) |*bm| bm.deinit(allocator);

        allocator.free(live_in);
    }

    var live_out = try allocator.alloc(roaring.RoaringBitmap, n);

    defer {
        for (live_out) |*bm| bm.deinit(allocator);

        allocator.free(live_out);
    }

    for (0..n) |b| {
        block_uses[b] = roaring.RoaringBitmap.empty;

        try block_uses[b].addMany(allocator, spec.uses[spec.use_offsets[b]..spec.use_offsets[b + 1]]);

        block_defs[b] = roaring.RoaringBitmap.empty;

        try block_defs[b].addMany(allocator, spec.defs[spec.def_offsets[b]..spec.def_offsets[b + 1]]);

        live_in[b] = roaring.RoaringBitmap.empty;
        live_out[b] = roaring.RoaringBitmap.empty;
    }

    var iterations: u64 = 0;
    var changed = true;

    while (changed) {
        changed = false;

        var b = n;

        while (b > 0) {
            b -= 1;

            var new_out = roaring.RoaringBitmap.empty;

            defer new_out.deinit(allocator);

            for (spec.succs[spec.succ_offsets[b]..spec.succ_offsets[b + 1]]) |s| {
                const merged = try roaring.RoaringBitmap.unionOf(allocator, &new_out, &live_in[s]);

                new_out.deinit(allocator);

                new_out = merged;
            }

            var diff = try roaring.RoaringBitmap.differenceOf(allocator, &new_out, &block_defs[b]);

            defer diff.deinit(allocator);

            var new_in = try roaring.RoaringBitmap.unionOf(allocator, &block_uses[b], &diff);

            if (!new_out.equals(&live_out[b]) or !new_in.equals(&live_in[b])) {
                changed = true;
            }

            live_out[b].deinit(allocator);

            live_out[b] = new_out;
            new_out = roaring.RoaringBitmap.empty;

            live_in[b].deinit(allocator);

            live_in[b] = new_in;
        }

        iterations += 1;
    }

    var expected_edges: u64 = 0;

    for (0..n) |i| {
        for (i + 1..n) |j| {
            if (roaring.RoaringBitmap.andCardinality(&live_in[i], &live_in[j]) > 0) {
                expected_edges += 1;
            }
        }
    }

    try testing.expectEqual(iterations, rx_out.iterations);
    try testing.expectEqual(expected_edges, rx_out.edge_count);
    try testing.expectEqual(n, rx_out.live_in_flat.len);
    try testing.expectEqual(n, rx_out.live_out_flat.len);

    for (0..n) |b| {
        const exp_in = try live_in[b].toArray(allocator);

        defer allocator.free(exp_in);

        const exp_out = try live_out[b].toArray(allocator);

        defer allocator.free(exp_out);

        try testing.expectEqualSlices(u32, exp_in, rx_out.live_in_flat[b]);
        try testing.expectEqualSlices(u32, exp_out, rx_out.live_out_flat[b]);
    }

    // Clone scalars to return summary metadata without arena lifetime issues
    return .{
        .iterations = rx_out.iterations,
        .edge_count = rx_out.edge_count,
        .live_in_flat = &.{},
        .live_out_flat = &.{},
        .bytes_used = rx_out.bytes_used,
        .run_containers = rx_out.run_containers,
    };
}

test "std:bitset RX liveness fixed-point and interference graph parity (diamond + loop CFG)" {
    const allocator = testing.allocator;

    // 4-block loop CFG:
    // B0 -> {B1}
    // B1 -> {B2, B3} (loop header)
    // B2 -> {B1}     (loop body with backedge)
    // B3 -> {}       (exit)
    const spec_base: CfgSpec = .{
        .num_blocks = 4,
        .def_offsets = &.{ 0, 2, 3, 5, 6 },
        .defs = &.{ 1, 2, 3, 4, 5, 6 },
        .use_offsets = &.{ 0, 1, 3, 5, 7 },
        .uses = &.{ 0, 1, 4, 2, 3, 1, 5 },
        .succ_offsets = &.{ 0, 1, 3, 4, 4 },
        .succs = &.{ 1, 2, 3, 1 },
        .optimize = false,
    };

    const unopt = try verifyCfgParity(allocator, spec_base);
    var spec_opt = spec_base;
    spec_opt.optimize = true;

    const opt = try verifyCfgParity(allocator, spec_opt);

    try testing.expect(unopt.iterations >= 2);
    try testing.expect(unopt.edge_count > 0);
    try testing.expectEqual(unopt.edge_count, opt.edge_count);
}

test "std:bitset RX runOptimize compression on run-heavy multi-container live sets" {
    const allocator = testing.allocator;
    // Build 3 blocks with contiguous virtual register ranges (> 5000 regs per block -> Bitmap -> Run)
    var uses: std.ArrayList(u32) = .empty;

    defer uses.deinit(allocator);

    var defs: std.ArrayList(u32) = .empty;

    defer defs.deinit(allocator);

    // Block 0 uses [100..5100)
    for (100..5100) |r| try uses.append(allocator, @intCast(r));

    // Block 1 uses [70000..75000) and defs [200..400)
    const u1_start: u32 = @intCast(uses.items.len);

    for (70000..75000) |r| try uses.append(allocator, @intCast(r));
    for (200..400) |r| try defs.append(allocator, @intCast(r));

    // Block 2 uses [3000..9000) + [72000..77000) and defs [71000..71500)
    const u2_start: u32 = @intCast(uses.items.len);

    for (3000..9000) |r| try uses.append(allocator, @intCast(r));
    for (72000..77000) |r| try uses.append(allocator, @intCast(r));

    const d2_start: u32 = @intCast(defs.items.len);

    for (71000..71500) |r| try defs.append(allocator, @intCast(r));

    const use_offsets = [_]u32{ 0, u1_start, u2_start, @intCast(uses.items.len) };
    const def_offsets = [_]u32{ 0, 0, d2_start, @intCast(defs.items.len) };

    const spec_unopt: CfgSpec = .{
        .num_blocks = 3,
        .def_offsets = &def_offsets,
        .defs = defs.items,
        .use_offsets = &use_offsets,
        .uses = uses.items,
        .succ_offsets = &.{ 0, 1, 2, 2 },
        .succs = &.{ 1, 2 },
        .optimize = false,
    };

    var spec_opt = spec_unopt;
    spec_opt.optimize = true;
    const unopt = try verifyCfgParity(allocator, spec_unopt);
    const opt = try verifyCfgParity(allocator, spec_opt);

    try testing.expectEqual(@as(u64, 0), unopt.run_containers);
    try testing.expect(opt.run_containers > 0);
    try testing.expect(opt.bytes_used < unopt.bytes_used);
    try testing.expect(opt.edge_count >= 1);
}

fn checkRxAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const out = try runRx(&arena, .{
        .num_blocks = 3,
        .def_offsets = &.{ 0, 1, 2, 3 },
        .defs = &.{ 10, 20, 30 },
        .use_offsets = &.{ 0, 1, 3, 4 },
        .uses = &.{ 1, 10, 30, 20 },
        .succ_offsets = &.{ 0, 1, 2, 2 },
        .succs = &.{ 1, 2 },
        .optimize = true,
    });

    try testing.expect(out.iterations >= 1);
    try testing.expect(out.edge_count >= 1);
}

test "std:bitset RX zero-alloc empty CFG and OOM cleanup" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    const empty_out = try runRx(&zero_arena, .{
        .num_blocks = 0,
        .def_offsets = &.{0},
        .defs = &.{},
        .use_offsets = &.{0},
        .uses = &.{},
        .succ_offsets = &.{0},
        .succs = &.{},
        .optimize = false,
    });

    try testing.expectEqual(@as(u64, 1), empty_out.iterations);
    try testing.expectEqual(@as(u64, 0), empty_out.edge_count);
    try testing.expectEqual(@as(u64, 0), empty_out.bytes_used);
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkRxAllocations, .{});
}
