const std = @import("std");
const compare = @import("compare.zig");
const count = 8192;
const rounds = 64;

const Sample = struct {
    buffer: [64]u8 = @splat(' '),
    len: usize,
    fn init(self: *Sample, index: usize) !void {
        const value = index * 7919 + 101;

        const text = switch (index % 8) {
            0 => try std.fmt.bufPrint(&self.buffer, "{d}", .{index}),
            1 => try std.fmt.bufPrint(&self.buffer, "{d}", .{1700000000000 + value}),
            2 => try std.fmt.bufPrint(&self.buffer, "-{d}.{d:0>6}", .{ index % 180, value % 1000000 }),
            3 => try std.fmt.bufPrint(&self.buffer, "{d}.{d:0>2}", .{ value / 100, value % 100 }),
            4 => try std.fmt.bufPrint(&self.buffer, "0.{d:0>8}", .{value}),
            5 => try std.fmt.bufPrint(&self.buffer, "{d}e-{d}", .{ value, index % 300 }),
            6 => try std.fmt.bufPrint(&self.buffer, "1.{d}e+{d}", .{ value, index % 250 }),
            else => try std.fmt.bufPrint(&self.buffer, "-{d}.{d:0>12}", .{ index, value }),
        };

        self.len = text.len;
        self.buffer[text.len] = ',';
    }

    fn parse(self: *const Sample, arena: *std.heap.ArenaAllocator, comptime pilot: bool) !u64 {
        const number = if (pilot)
            try compare.parseNumber(arena, &self.buffer) orelse return error.InvalidNumber
        else
            try compare.referenceNumber(&self.buffer);

        return compare.bits(number);
    }
};

fn measure(io: std.Io, arena: *std.heap.ArenaAllocator, samples: []const Sample, comptime pilot: bool) !f64 {
    var sum: u64 = 0;
    const start = std.Io.Timestamp.now(io, .awake);

    for (0..rounds) |_| {
        for (samples) |*sample| sum +%= try sample.parse(arena, pilot);

        std.mem.doNotOptimizeAway(sum);

        if (pilot) _ = arena.reset(.retain_capacity);
    }

    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));

    return @floatFromInt(elapsed.nanoseconds);
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);

    defer arena.deinit();

    const samples = try init.arena.allocator().alloc(Sample, count);
    var bytes: usize = 0;

    for (samples, 0..) |*sample, index| {
        sample.* = .{ .len = 0 };

        try sample.init(index);

        const expected = compare.bits(try std.fmt.parseFloat(f64, sample.buffer[0..sample.len]));

        if (expected != try sample.parse(&arena, true) or expected != try sample.parse(&arena, false)) {
            std.debug.print("mismatch: {s}\n", .{sample.buffer[0..sample.len]});

            return error.NumberMismatch;
        }

        bytes += sample.len;
    }

    _ = arena.reset(.retain_capacity);

    const pilot = try measure(init.io, &arena, samples, true);
    const ref = try measure(init.io, &arena, samples, false);
    const scaled: f64 = @floatFromInt(bytes * rounds * 1000);
    const operations: f64 = count * rounds;

    std.debug.print("PILOT_MB_S={d:.2} REF_MB_S={d:.2} RATIO={d:.3} PILOT_NS_OP={d:.2} REF_NS_OP={d:.2}\n", .{
        scaled / pilot, scaled / ref, ref / pilot, pilot / operations, ref / operations,
    });
}
