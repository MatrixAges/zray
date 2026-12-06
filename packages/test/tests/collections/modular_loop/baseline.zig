const std = @import("std");
const program = @import("program");
pub const Input = program.Input;
pub const Frame = std.meta.Child(@FieldType(Input, "frames"));

pub const Seed = struct {
    frames: [257]Frame = undefined,
    columns: [257]u64 = undefined,
    pub fn init(self: *Seed) void {
        for (&self.frames, &self.columns, 0..) |*frame, *column, index| {
            frame.* = .{ .position = @intCast(index * 3 + 11), .count = @intCast(index * 7 + 5) };
            column.* = @intCast(index + 1000);
        }
    }

    pub fn unchanged(self: *const Seed) !void {
        for (&self.frames, &self.columns, 0..) |*frame, column, index| {
            try std.testing.expectEqual(@as(u64, @intCast(index * 3 + 11)), frame.position);
            try std.testing.expectEqual(@as(u64, @intCast(index * 7 + 5)), frame.count);
            try std.testing.expectEqual(@as(u64, @intCast(index + 1000)), column);
        }
    }
};
