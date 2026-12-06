const std = @import("std");
pub const State = @import("zxc_state");
const Self = @This();

allocator: std.mem.Allocator,
arena: *std.heap.ArenaAllocator,
state: *State,
pub fn init(allocator: std.mem.Allocator) !Self {
    const arena = try allocator.create(std.heap.ArenaAllocator);

    errdefer allocator.destroy(arena);

    arena.* = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const state = try allocator.create(State);

    errdefer allocator.destroy(state);

    state.* = .{ .arena = arena };

    try state.initialize();

    return .{ .allocator = allocator, .arena = arena, .state = state };
}

pub fn deinit(self: *Self) void {
    self.state.deinit();
    self.allocator.destroy(self.state);
    self.arena.deinit();
    self.allocator.destroy(self.arena);
}

pub fn left(request: *State.Request, value: u64, history: []const u64) !void {
    try request.commit(.{ .store_0 = .{ .value = value, .history = history }, .store_1 = null });
}

pub fn right(request: *State.Request, value: u64, history: []const u64) !void {
    try request.commit(.{ .store_0 = null, .store_1 = .{ .value = value, .history = history } });
}

pub fn values(request: *State.Request, count: usize, base: u64) ![]const u64 {
    const result = try request.arena.allocator().alloc(u64, count);

    for (result, 0..) |*item, index| item.* = base + @as(u64, @intCast(index));

    return result;
}
