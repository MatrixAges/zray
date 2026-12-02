const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const adding = @import("generated_members_add");
const State = @typeInfo(@typeInfo(@TypeOf(adding.executeState)).@"fn".return_type.?).error_union.payload;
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
    const next = execute(@import("generated_members_trim").executeState, target.allocator orelse fixed.allocator(), state.*, .{ .first = before }) catch unreachable;

    state.* = zx.columns.view(State, next);
}

pub fn inherit(self: *Self) Self {
    return .{ .borrowed = self.owner() };
}

pub fn put(self: *Self, allocator: std.mem.Allocator, key: ir.SymbolId, _: void) std.mem.Allocator.Error!void {
    const target = self.owner();
    target.allocator = allocator;
    target.state = try change(adding.executeState, allocator, target.state, .{ .key = @backingInt(key) });
}

pub fn remove(self: *Self, key: ir.SymbolId) bool {
    const target = self.owner();
    const state = &target.state;

    if (state.count == 0) return false;

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const result = execute(@import("generated_members_remove").executeState, target.allocator orelse fixed.allocator(), state.*, .{ .key = @backingInt(key) }) catch unreachable;

    state.* = zx.columns.view(State, result.index);

    return result.changed;
}

/// Reserve the complete batch before writing live keys and buckets.
pub fn addMany(self: *Self, allocator: std.mem.Allocator, keys: []const ir.SymbolId) std.mem.Allocator.Error!void {
    const target = self.owner();
    target.allocator = allocator;
    target.state = try change(@import("generated_members_add_many").executeState, allocator, target.state, .{ .keys = @import("../node/view.zig").slice([]const u32, keys) });
}

pub fn contains(self: *const Self, key: ir.SymbolId) bool {
    const entry = @import("generated_members_get");
    const Input = std.meta.Child(entry.Input);
    const index = self.view(std.meta.Child(@FieldType(Input, "index")));
    const input: Input = .{ .index = &index, .key = @backingInt(key) };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;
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

fn change(comptime entry: anytype, allocator: std.mem.Allocator, state: State, fields: anytype) std.mem.Allocator.Error!State {
    const next = execute(entry, allocator, state, fields) catch |err| return @import("construction/publication.zig").failure(err);

    return zx.columns.view(State, next);
}

fn execute(comptime entry: anytype, allocator: std.mem.Allocator, state: State, fields: anytype) @typeInfo(@TypeOf(entry)).@"fn".return_type.? {
    const Parameter = @typeInfo(@TypeOf(entry)).@"fn".param_types[1].?;
    const indirect = @typeInfo(Parameter) == .pointer;
    const Input = if (indirect) std.meta.Child(Parameter) else Parameter;
    var input: Input = undefined;

    input.index = zx.columns.view(@FieldType(Input, "index"), state);

    if (@hasField(Input, "zx_origin")) input.zx_origin = null;

    inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |name| {
        @field(input, name) = if (comptime std.mem.eql(u8, name, "keys"))
            .{ .items = fields.keys, .storage = .plain }

        else
            @field(fields, name);
    }

    return entry(allocator, if (indirect) &input else input);
}
