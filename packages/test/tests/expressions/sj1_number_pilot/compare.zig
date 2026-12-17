const std = @import("std");
const pilot = @import("pilot_program");
const reference = @import("reference");

pub fn parseNumber(arena: *std.heap.ArenaAllocator, text: []const u8) !?f64 {
    const out = try pilot.execute(arena, .{ .text = text });

    return out.value;
}

// The pointer-based reference reads ahead by up to eight bytes.
pub fn referenceNumber(padded: [*]const u8) !f64 {
    return switch (try reference.parseNumber(padded)) {
        .signed => |v| @floatFromInt(v),
        .unsigned => |v| @floatFromInt(v),
        .double => |v| v,
    };
}

pub fn bits(value: f64) u64 {
    return @bitCast(value);
}
