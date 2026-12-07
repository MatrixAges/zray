const std = @import("std");
const Arena = @import("zx").Arena;
const Self = @This();
pub const initial_limit: usize = 512 << 10;

arena: Arena,
limit: usize = initial_limit,
pub fn preserve(self: *Self, cursor: anytype) std.mem.Allocator.Error!void {
    if (self.arena.queryCapacity() <= self.limit) return;

    // Copy the live continuation only after enough temporary storage has accumulated.
    var next = Arena.init(self.arena.child);

    errdefer next.deinit();

    cursor.* = try copy(next.allocator(), cursor.*);

    const capacity = next.queryCapacity();

    self.limit = @max(initial_limit, capacity *| 2);

    if (capacity == 0) return self.arena.reset(self.limit);

    self.arena.deinit();

    self.arena = next;
}

fn copy(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!@TypeOf(value) {
    const Value = @TypeOf(value);

    return switch (@typeInfo(Value)) {
        .optional => if (value) |item| try copy(allocator, item) else null,
        .@"struct" => |info| record: {
            var result: Value = undefined;

            inline for (info.field_names) |name| @field(result, name) = try copy(allocator, @field(value, name));

            break :record result;
        },
        .pointer => |pointer| switch (pointer.size) {
            .one => item: {
                const result = try allocator.create(pointer.child);
                result.* = try copy(allocator, value.*);

                break :item result;
            },
            .slice => items: {
                if (value.len == 0) break :items &.{};

                const result = try allocator.alloc(pointer.child, value.len);

                for (result, value) |*target, source| target.* = try copy(allocator, source);

                break :items result;
            },
            else => @compileError("unexpected pointer in inference cursor"),
        },
        else => value,
    };
}
