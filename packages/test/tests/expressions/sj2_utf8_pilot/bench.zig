const std = @import("std");
const pilot = @import("pilot_program");
const reference = @import("reference");
const corpus = @import("corpus.zig");

fn measure(io: std.Io, arena: *std.heap.ArenaAllocator, data: []u8, comptime zx: bool) !f64 {
    const rounds = 1024;

    for (0..16) |_| {
        std.mem.doNotOptimizeAway(data.ptr);

        const valid = if (zx) try pilot.execute(arena, data) else reference.validateUtf8(data);

        if (!valid) return error.InvalidUtf8;
    }

    const start = std.Io.Timestamp.now(io, .awake);

    for (0..rounds) |_| {
        std.mem.doNotOptimizeAway(data.ptr);

        const valid = if (zx) try pilot.execute(arena, data) else reference.validateUtf8(data);

        if (!valid) return error.InvalidUtf8;
    }

    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));

    return @as(f64, @floatFromInt(data.len * rounds)) / @as(f64, @floatFromInt(elapsed.nanoseconds));
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);

    defer arena.deinit();

    inline for (corpus.samples) |sample| {
        const data = try corpus.read(init.io, init.gpa, sample);

        defer init.gpa.free(data);

        if (!reference.validateUtf8(data) or !try pilot.execute(&arena, data)) return error.InvalidUtf8;

        const zx = try measure(init.io, &arena, data, true);
        const ref = try measure(init.io, &arena, data, false);

        std.debug.print("{s}_PILOT_GB_S={d:.3} {s}_REF_GB_S={d:.3} ", .{ sample.name, zx, sample.name, ref });
    }

    std.debug.print("\n", .{});
}
