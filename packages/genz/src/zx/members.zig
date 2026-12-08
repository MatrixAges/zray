const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const facade = @import("generated_members_facade");
const Request = @typeInfo(@TypeOf(facade.executeState)).@"fn".param_types[1].?;
const Response = @typeInfo(@typeInfo(@TypeOf(facade.executeState)).@"fn".return_type.?).error_union.payload;
const State = @FieldType(Response, "state");
const Self = @This();

state: State = zx.columns.zeroInit(State, .{}),
borrowed: ?*Self = null,
allocator: ?std.mem.Allocator = null,
pub const empty: Self = .{};
pub const Checkpoint = u64;

pub fn checkpoint(self: *Self) Checkpoint {
    return self.current().count;
}

pub fn restore(self: *Self, before: Checkpoint) void {
    const target = self.owner();

    std.debug.assert(before <= target.state.count);

    if (before == target.state.count) return;

    _ = runInfallible(target, .MembersTrim, "members_trim", .{ .first = before });
}

pub fn inherit(self: *Self) Self {
    return .{ .borrowed = self.owner() };
}

pub fn put(self: *Self, allocator: std.mem.Allocator, key: ir.SymbolId, _: void) std.mem.Allocator.Error!void {
    _ = try self.run(allocator, .MembersAdd, "members_add", .{ .key = @backingInt(key) });
}

pub fn remove(self: *Self, key: ir.SymbolId) bool {
    const target = self.owner();

    if (target.state.count == 0) return false;

    return runInfallible(target, .MembersRemove, "members_remove", .{ .key = @backingInt(key) }).members_remove.?.changed;
}

/// Reserve the complete batch before writing live keys and buckets.
pub fn addMany(self: *Self, allocator: std.mem.Allocator, keys: []const ir.SymbolId) std.mem.Allocator.Error!void {
    _ = try self.run(allocator, .MembersAddMany, "members_add_many", .{ .keys = @import("../node/view.zig").slice([]const u32, keys) });
}

pub fn view(self: *const Self, comptime Target: type) Target {
    const state = if (self.borrowed) |parent| &parent.state else &self.state;

    return zx.columns.view(Target, .{ .count = state.count, .keys = zx.columns.listSlice([]const u32, state.keys), .buckets = zx.columns.listSlice([]const u32, state.buckets) });
}

fn owner(self: *Self) *Self {
    return self.borrowed orelse self;
}

pub fn current(self: *Self) *State {
    return &self.owner().state;
}

fn run(self: *Self, allocator: std.mem.Allocator, comptime op: @FieldType(Request, "op"), comptime field: []const u8, payload: anytype) std.mem.Allocator.Error!Response {
    const target = self.owner();
    target.allocator = allocator;

    const result = try execute(allocator, target.state, op, field, payload);

    target.state = result.state;

    return result;
}

fn runInfallible(target: *Self, comptime op: @FieldType(Request, "op"), comptime field: []const u8, payload: anytype) Response {
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const result = execute(target.allocator orelse fixed.allocator(), target.state, op, field, payload) catch unreachable;

    target.state = result.state;

    return result;
}

pub fn fromSlices(count: u64, keys: []const u32, buckets: []const u32) State {
    return zx.columns.zeroInit(State, .{
        .count = count,
        .keys = zx.columns.borrowSlice(@FieldType(State, "keys"), keys),
        .buckets = zx.columns.borrowSlice(@FieldType(State, "buckets"), buckets),
    });
}

pub fn readStorage(state_members: *Self, stack_members: *Self, comptime Target: type) Target {
    const st = state_members.current();
    const sk = stack_members.current();
    const Keys = @FieldType(Target, "state_keys");
    const Buckets = @FieldType(Target, "state_buckets");

    return .{
        .state_count = st.count,
        .state_keys = zx.columns.view(Keys, zx.columns.listSlice([]const u32, st.keys)),
        .state_buckets = zx.columns.view(Buckets, zx.columns.listSlice([]const u32, st.buckets)),
        .stack_count = sk.count,
        .stack_keys = zx.columns.view(Keys, zx.columns.listSlice([]const u32, sk.keys)),
        .stack_buckets = zx.columns.view(Buckets, zx.columns.listSlice([]const u32, sk.buckets)),
        .aliases = null,
        .projected = null,
    };
}

fn toSlice(comptime T: type, val: anytype) []const T {
    return if (comptime @typeInfo(@TypeOf(val)) == .pointer) zx.columns.slice([]const T, val) else zx.columns.listSlice([]const T, val);
}

pub fn installStorage(state_members: *Self, stack_members: *Self, value: anytype) void {
    state_members.current().* = fromSlices(value.state_count, toSlice(u32, value.state_keys), toSlice(u32, value.state_buckets));
    stack_members.current().* = fromSlices(value.stack_count, toSlice(u32, value.stack_keys), toSlice(u32, value.stack_buckets));
}

fn execute(allocator: std.mem.Allocator, state: State, comptime op: @FieldType(Request, "op"), comptime field: []const u8, payload: anytype) std.mem.Allocator.Error!Response {
    const Payload = @typeInfo(@FieldType(Request, field)).optional.child;
    var request = zx.columns.zeroInit(Request, .{ .op = op, .state = zx.columns.view(@FieldType(Request, "state"), state) });

    @field(request, field) = zx.columns.view(Payload, payload);

    return facade.executeState(allocator, request) catch |err| return @import("construction/publication.zig").failure(err);
}
