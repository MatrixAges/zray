const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const facade = @import("generated_members_facade");
const Request = @typeInfo(@TypeOf(facade.executeState)).@"fn".param_types[1].?;
const State = @FieldType(Request, "state");
const Self = @This();

state: State = .{
    .count = 0,
    .keys = .{ .items = &.{}, .storage = .plain },
    .buckets = .{ .items = &.{}, .storage = .plain },
},

borrowed: ?*Self = null,
allocator: ?std.mem.Allocator = null,
pub const empty: Self = .{};
pub const Checkpoint = u64;

pub fn checkpoint(self: *Self) Checkpoint {
    return self.current().count;
}

pub fn restore(self: *Self, before: Checkpoint) void {
    const target = self.owner();
    const state = &target.state;

    std.debug.assert(before <= state.count);

    if (before == state.count) return;

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    const result = facade.executeState(target.allocator orelse fixed.allocator(), std.mem.zeroInit(Request, .{
        .op = .MembersTrim,
        .state = state.*,
        .members_trim = @as(@typeInfo(@FieldType(Request, "members_trim")).optional.child, &.{ .first = before }),
    })) catch unreachable;

    state.* = result.state;
}

pub fn inherit(self: *Self) Self {
    return .{ .borrowed = self.owner() };
}

pub fn put(self: *Self, allocator: std.mem.Allocator, key: ir.SymbolId, _: void) std.mem.Allocator.Error!void {
    const target = self.owner();
    target.allocator = allocator;

    const result = facade.executeState(allocator, std.mem.zeroInit(Request, .{
        .op = .MembersAdd,
        .state = target.state,
        .members_add = @as(@typeInfo(@FieldType(Request, "members_add")).optional.child, &.{ .key = @backingInt(key) }),
    })) catch |err| return @import("construction/publication.zig").failure(err);

    target.state = result.state;
}

pub fn remove(self: *Self, key: ir.SymbolId) bool {
    const target = self.owner();
    const state = &target.state;

    if (state.count == 0) return false;

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    const result = facade.executeState(target.allocator orelse fixed.allocator(), std.mem.zeroInit(Request, .{
        .op = .MembersRemove,
        .state = state.*,
        .members_remove = @as(@typeInfo(@FieldType(Request, "members_remove")).optional.child, &.{ .key = @backingInt(key) }),
    })) catch unreachable;

    state.* = result.state;

    return result.members_remove.?.changed;
}

/// Reserve the complete batch before writing live keys and buckets.
pub fn addMany(self: *Self, allocator: std.mem.Allocator, keys: []const ir.SymbolId) std.mem.Allocator.Error!void {
    const target = self.owner();
    target.allocator = allocator;

    const result = facade.executeState(allocator, std.mem.zeroInit(Request, .{
        .op = .MembersAddMany,
        .state = target.state,
        .members_add_many = @as(@typeInfo(@FieldType(Request, "members_add_many")).optional.child, &.{ .keys = @import("../node/view.zig").slice([]const u32, keys) }),
    })) catch |err| return @import("construction/publication.zig").failure(err);

    target.state = result.state;
}

pub fn contains(self: *const Self, key: ir.SymbolId) bool {
    const state = if (self.borrowed) |parent| &parent.state else &self.state;
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    const result = facade.executeState(fixed.allocator(), std.mem.zeroInit(Request, .{
        .op = .MembersGet,
        .state = state.*,
        .members_get = @as(@typeInfo(@FieldType(Request, "members_get")).optional.child, &.{ .key = @backingInt(key) }),
    })) catch unreachable;

    return result.members_get.?;
}

pub fn view(self: *const Self, comptime Target: type) Target {
    const state = if (self.borrowed) |parent| &parent.state else &self.state;

    return zx.columns.view(Target, .{ .count = state.count, .keys = state.keys.items, .buckets = state.buckets.items });
}

fn owner(self: *Self) *Self {
    return self.borrowed orelse self;
}

pub fn current(self: *Self) *State {
    return &self.owner().state;
}
