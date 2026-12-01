const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("genz_options").generated_analysis;
const adding = @import("generated_members_add");
const State = if (generated) @typeInfo(@typeInfo(@TypeOf(adding.executeState)).@"fn".return_type.?).error_union.payload else std.AutoHashMapUnmanaged(ir.SymbolId, void);
const Self = @This();

state: State = if (generated) .{
    .count = 0,
    .keys = .{ .items = &.{}, .storage = .plain },
    .buckets = .{ .items = &.{}, .storage = .plain },
} else .empty,

borrowed: ?*State = null,
pub const empty: Self = .{};
pub const Checkpoint = if (generated) u64 else []const ir.SymbolId;

pub fn checkpoint(self: *Self) Checkpoint {
    return self.current().count;
}

pub fn restore(self: *Self, before: Checkpoint) void {
    if (!generated) return self.removeMany(before);

    const state = self.current();

    std.debug.assert(before <= state.count);

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const next = execute(@import("generated_members_trim").executeState, fixed.allocator(), state.*, .{ .first = before }) catch unreachable;

    state.* = zx.columns.view(State, next);
}

pub fn inherit(self: *Self) Self {
    if (!generated) return self.*;

    return .{ .borrowed = self.current() };
}

pub fn put(self: *Self, allocator: std.mem.Allocator, key: ir.SymbolId, value: void) std.mem.Allocator.Error!void {
    if (!generated) return self.state.put(allocator, key, value);

    const state = self.current();

    state.* = try change(adding.executeState, allocator, state.*, .{ .key = @backingInt(key) });
}

pub fn remove(self: *Self, key: ir.SymbolId) bool {
    if (!generated) return self.state.remove(key);

    const state = self.current();
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const result = execute(@import("generated_members_remove").executeState, fixed.allocator(), state.*, .{ .key = @backingInt(key) }) catch unreachable;

    state.* = zx.columns.view(State, result.index);

    return result.changed;
}

/// Reserve the complete batch before writing live keys and buckets.
pub fn addMany(self: *Self, allocator: std.mem.Allocator, keys: []const ir.SymbolId) std.mem.Allocator.Error!void {
    if (!generated) {
        var added: usize = 0;

        errdefer self.removeMany(keys[0..added]);

        for (keys) |key| {
            try self.put(allocator, key, {});

            added += 1;
        }

        return;
    }

    const state = self.current();

    state.* = try change(@import("generated_members_add_many").executeState, allocator, state.*, .{ .keys = @import("../node/view.zig").slice([]const u32, keys) });
}

pub fn removeMany(self: *Self, keys: []const ir.SymbolId) void {
    for (keys) |key| _ = self.remove(key);
}

pub fn contains(self: *const Self, key: ir.SymbolId) bool {
    if (!generated) return self.state.contains(key);

    const entry = @import("generated_members_get");
    const Input = std.meta.Child(entry.Input);
    const index = self.view(std.meta.Child(@FieldType(Input, "index")));
    const input: Input = .{ .index = &index, .key = @backingInt(key) };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;
}

pub fn view(self: *const Self, comptime Target: type) Target {
    const state = self.borrowed orelse &self.state;

    return zx.columns.view(Target, .{ .count = state.count, .keys = state.keys.items, .buckets = state.buckets.items });
}

pub fn current(self: *Self) *State {
    return self.borrowed orelse &self.state;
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
