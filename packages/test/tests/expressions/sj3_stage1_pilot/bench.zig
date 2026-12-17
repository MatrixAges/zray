const std = @import("std");
const pilot = @import("pilot_program");
const reference = @import("reference").Indexer(.{ .use_hw_clmul = true });
const corpus = @import("corpus");

fn measure(io: std.Io, arena: *std.heap.ArenaAllocator, data: []u8, expected: []const u32, scratch: []u32, comptime zx: bool) !f64 {
    const rounds = 256;
    const start = std.Io.Timestamp.now(io, .awake);

    for (0..rounds) |_| {
        std.mem.doNotOptimizeAway(data.ptr);

        if (zx) {
            _ = arena.reset(.retain_capacity);

            const output = try pilot.execute(arena, data);

            if (output.status != 0 or output.indexes.len != expected.len) return error.InvalidScan;

            std.mem.doNotOptimizeAway(output.indexes.ptr);
        } else {
            const count = try reference.indexUnpadded(data, scratch.ptr);

            if (count + 3 != expected.len) return error.InvalidScan;

            std.mem.doNotOptimizeAway(scratch.ptr);
        }
    }

    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));

    return @as(f64, @floatFromInt(data.len * rounds)) / @as(f64, @floatFromInt(elapsed.nanoseconds));
}

pub fn main(init: std.process.Init) !void {
    inline for (corpus.samples) |sample| {
        const data = try corpus.read(init.io, init.gpa, sample);

        defer init.gpa.free(data);

        var arena = std.heap.ArenaAllocator.init(init.gpa);

        defer arena.deinit();

        const scratch = try init.gpa.alloc(u32, data.len + 64);

        defer init.gpa.free(scratch);

        const count = try reference.indexUnpadded(data, scratch.ptr);
        const expected = scratch[0 .. count + 3];
        const output = try pilot.execute(&arena, data);

        if (output.status != 0 or !std.mem.eql(u32, expected, output.indexes)) return error.InvalidScan;

        const zx = try measure(init.io, &arena, data, expected, scratch, true);
        const ref = try measure(init.io, &arena, data, expected, scratch, false);

        std.debug.print("{s}_PILOT_GB_S={d:.3} {s}_REF_GB_S={d:.3}\n", .{ sample.name, zx, sample.name, ref });
    }
}
