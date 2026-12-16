const std = @import("std");
const zx = @import("zx");

pub const Verdict = enum {
    proved,
    counterexample,
    infeasible,
    unknown,
    version_failed,
    solver_failed,
    invalid_response,
};

pub const Entry = struct {
    verdict: Verdict,
    pre_status: []const u8,
    status: []const u8,
    model: []const u8,
};

const max_entries = 256;
var map: std.AutoHashMapUnmanaged([32]u8, Entry) = .{};

pub fn digest(version: []const u8, feasibility: []const u8, correctness: []const u8) [32]u8 {
    var hasher = zx.simd.SimdBlake3.init(.{});

    hasher.update(version);
    hasher.update("\x00");
    hasher.update(feasibility);
    hasher.update("\x00");
    hasher.update(correctness);

    var out: [32]u8 = undefined;

    hasher.final(&out);

    return out;
}

pub fn get(key: [32]u8) ?Entry {
    return map.get(key);
}

pub fn put(key: [32]u8, entry: Entry) void {
    if (map.count() >= max_entries or map.contains(key)) return;

    const alloc = std.heap.smp_allocator;
    const pre = alloc.dupe(u8, entry.pre_status) catch return;
    const st = alloc.dupe(u8, entry.status) catch return;
    const mdl = alloc.dupe(u8, entry.model) catch return;

    map.put(alloc, key, .{ .verdict = entry.verdict, .pre_status = pre, .status = st, .model = mdl }) catch {};
}
