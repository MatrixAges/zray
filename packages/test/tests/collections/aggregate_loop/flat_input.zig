const std = @import("std");
const program = @import("program");
pub const Input = @typeInfo(@TypeOf(program.execute)).@"fn".param_types[1].?;
pub const Frame = @typeInfo(@FieldType(Input, "frames")).pointer.child;

pub const Seed = struct {
    frames: [257]Frame = undefined,
    pub fn init(self: *Seed) void {
        for (&self.frames, 0..) |*frame, index| {
            frame.* = .{ .position = @intCast(index * 3 + 11), .count = @intCast(index * 7 + 5) };
        }
    }

    pub fn unchanged(self: *const Seed) !void {
        for (&self.frames, 0..) |*frame, index| {
            try std.testing.expectEqual(@as(u64, @intCast(index * 3 + 11)), frame.position);
            try std.testing.expectEqual(@as(u64, @intCast(index * 7 + 5)), frame.count);
        }
    }
};
