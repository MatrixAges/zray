const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const generated = @import("genz_options").generated_analysis;
const writing = @import("generated_cache_put");

pub const Probe = struct {
    checked: bool = false,
    value: ?u32 = null,
    pub fn view(self: Probe, comptime Target: type) Target {
        return .{ .checked = self.checked, .value = self.value };
    }
};

pub fn Map(comptime Key: type) type {
    comptime {
        const info = @typeInfo(Key);

        if (info != .@"enum" or info.@"enum".tag_type != u32) @compileError("Expression map keys must use enum(u32)");
    }

    return struct {
        const State = if (generated) @typeInfo(@typeInfo(@TypeOf(writing.executeState)).@"fn".return_type.?).error_union.payload else std.AutoHashMapUnmanaged(Key, node.ExpressionId);
        const Self = @This();

        state: State = if (generated) .{
            .count = 0,
            .metadata = .{ .items = &.{}, .storage = .plain },
            .keys = .{ .items = &.{}, .storage = .plain },
            .values = .{ .items = &.{}, .storage = .plain },
        } else .empty,
        pub const empty: Self = .{};
        pub const SnapshotBuffer = [256]u8;

        pub fn put(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!void {
            if (!generated) return self.state.put(allocator, key, value);

            self.state = writing.executeState(allocator, .{ .state = self.state, .key = @backingInt(key), .value = @backingInt(value) }) catch |err| {
                if (err == error.OutOfMemory and self.overwrite(key, value)) return;
                if (err == error.OutOfMemory or err == error.IntegerOverflow) return error.OutOfMemory;

                unreachable;
            };
        }
        pub fn observe(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!u64 {
            const entry = @import("generated_aggregate_observe_operand");
            const Parameter = @typeInfo(@TypeOf(entry.executeState)).@"fn".param_types[1].?;
            const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
            const Counter = std.meta.Child(@typeInfo(@FieldType(Input, "sparse")).optional.child);
            const Index = std.meta.Child(@FieldType(Counter, "index"));
            const index = if (sparse) |reads| reads.indexView(Index) else undefined;
            const counter: Counter = if (sparse) |reads| .{ .index = &index, .values = reads.state.values.items } else undefined;

            const input: Input = .{
                .state = zx.columns.view(@FieldType(Input, "state"), self.state),
                .key = @backingInt(key),
                .value = @backingInt(value),
                .dense = if (dense) |reads| .{ .items = reads, .storage = .plain } else null,
                .sparse = if (sparse != null) &counter else null,
            };

            const result = entry.executeState(allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| {
                if (err == error.OutOfMemory and self.overwrite(key, value)) {
                    if (dense) |reads| return reads[@backingInt(key)];

                    return sparse.?.get(@fromBackingInt(@backingInt(key))) orelse 0;
                }

                return switch (err) {
                    error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
                    else => unreachable,
                };
            };

            self.state = zx.columns.view(State, result.state);

            return result.prior;
        }
        pub const Binding = struct {
            map: *Self,
            allocator: std.mem.Allocator,
            key: Key,
            previous: ?node.ExpressionId,
            pub inline fn restore(self: Binding) void {
                self.map.restoreEntry(self.allocator, self.key, self.previous);
            }
        };
        pub inline fn bind(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!Binding {
            const previous = try self.exchange(allocator, key, value);

            return .{ .map = self, .allocator = allocator, .key = key, .previous = previous };
        }
        fn exchange(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!?node.ExpressionId {
            if (!generated) {
                const previous = self.get(key);

                try self.put(allocator, key, value);

                return previous;
            }

            const entry = @import("generated_cache_exchange");
            const Parameter = @typeInfo(@TypeOf(entry.executeState)).@"fn".param_types[1].?;
            const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
            const input: Input = .{ .state = self.state, .key = @backingInt(key), .value = @backingInt(value) };

            const result = entry.executeState(allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| {
                if (err == error.OutOfMemory) {
                    const previous = self.get(key) orelse return error.OutOfMemory;

                    if (self.overwrite(key, value)) return previous;
                }

                if (err == error.OutOfMemory or err == error.IntegerOverflow) return error.OutOfMemory;

                unreachable;
            };

            self.state = result.state;

            return if (result.previous) |previous| @fromBackingInt(previous) else null;
        }
        pub fn restoreEntry(self: *Self, allocator: std.mem.Allocator, key: Key, previous: ?node.ExpressionId) void {
            if (!generated) {
                if (previous) |value| self.put(allocator, key, value) catch unreachable else _ = self.remove(key);

                return;
            }

            self.state = @import("generated_cache_restore_entry").executeState(allocator, .{
                .state = self.state,
                .key = @backingInt(key),
                .previous = if (previous) |value| @backingInt(value) else null,
            }) catch |err| {
                if (err == error.OutOfMemory) if (previous) |value| {
                    if (self.overwrite(key, value)) return;
                };

                unreachable;
            };
        }
        fn overwrite(self: *Self, key: Key, value: node.ExpressionId) bool {
            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            const result = @import("generated_cache_overwrite").executeState(fixed.allocator(), .{
                .state = self.state,
                .key = @backingInt(key),
                .value = @backingInt(value),
            }) catch unreachable;

            self.state = result orelse return false;

            return true;
        }
        pub fn get(self: *const Self, key: Key) ?node.ExpressionId {
            if (!generated) return self.state.get(key);
            if (self.state.count == 0) return null;

            const entry = @import("generated_cache_read");
            const Input = std.meta.Child(entry.Input);
            const state = self.view(std.meta.Child(@FieldType(Input, "state")));
            const input: Input = .{ .state = &state, .key = @backingInt(key) };
            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const value = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;

            return if (value) |id| @fromBackingInt(id) else null;
        }
        pub fn read(self: *const Self, key: Key, reads: []u64) ?node.ExpressionId {
            if (!generated) {
                const value = self.state.get(key) orelse return null;

                reads[@backingInt(key)] += 1;

                return value;
            }

            if (self.state.count == 0) return null;

            const entry = @import("generated_expression_cache_read");
            const Input = std.meta.Child(entry.Input);
            const state = self.view(std.meta.Child(@FieldType(Input, "state")));
            const input: Input = .{ .state = &state, .key = @backingInt(key), .reads = reads };
            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const result = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;

            if (result.reads) |next| {
                reads[@backingInt(key)] = next;
            }

            return if (result.value) |id| @fromBackingInt(id) else null;
        }
        pub fn countRead(key: Key, reads_arg: []u64) void {
            var reads = reads_arg;

            if (!generated) {
                reads[@backingInt(key)] += 1;

                return;
            }

            const entry = @import("generated_expression_cache_count");
            const input: std.meta.Child(entry.Input) = .{ .key = @backingInt(key), .reads = reads };
            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            reads[@backingInt(key)] = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;
        }

        pub fn contains(self: *const Self, key: Key) bool {
            if (!generated) return self.state.contains(key);

            return self.lookup(key) != null;
        }

        pub fn remove(self: *Self, key: Key) bool {
            if (!generated) return self.state.remove(key);

            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const result = @import("generated_cache_remove").executeState(fixed.allocator(), .{ .state = self.state, .key = @backingInt(key) }) catch unreachable;

            self.state = result.state;

            return result.removed;
        }
        pub fn removeKeys(self: *Self, keys: []const u32) void {
            if (keys.len == 0) return;

            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            self.state = @import("generated_cache_remove_keys").executeState(fixed.allocator(), .{
                .state = self.state,
                .keys = .{ .items = keys, .storage = .plain },
            }) catch unreachable;
        }
        pub fn snapshot(self: *const Self, allocator: std.mem.Allocator, keys: []const Key) std.mem.Allocator.Error![]const ?u32 {
            if (keys.len == 0) return &.{};

            if (!generated) {
                const values = try allocator.alloc(?u32, keys.len);

                for (keys, values) |key, *value| value.* = if (self.get(key)) |prior| @backingInt(prior) else null;

                return values;
            }

            const entry = @import("generated_cache_snapshot");
            const Input = std.meta.Child(entry.Input);
            const state = self.view(std.meta.Child(@FieldType(Input, "state")));
            const input: Input = .{ .state = &state, .keys = rawKeys(keys) };

            return zx.columns.invoke(entry.executeValue, allocator, &input) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };
        }
        pub fn restore(self: *Self, allocator: std.mem.Allocator, keys: []const Key, values: []const ?u32) void {
            if (keys.len == 0) return;

            if (!generated) {
                for (keys, values) |key, value| {
                    if (value) |prior| self.put(allocator, key, @fromBackingInt(prior)) catch unreachable else _ = self.remove(key);
                }

                return;
            }

            const entry = @import("generated_cache_restore");

            self.state = entry.executeState(allocator, .{
                .state = self.state,
                .keys = .{ .items = rawKeys(keys), .storage = .plain },
                .previous = .{ .items = values, .storage = .plain },
            }) catch unreachable;
        }

        fn rawKeys(keys: []const Key) []const u32 {
            return @as([*]const u32, @ptrCast(keys.ptr))[0..keys.len];
        }
        pub fn view(self: *const Self, comptime Target: type) Target {
            return .{
                .count = self.state.count,
                .metadata = self.state.metadata.items,
                .keys = self.state.keys.items,
                .values = self.state.values.items,
            };
        }
        fn lookup(self: *const Self, key: Key) ?usize {
            const querying = @import("generated_cache_lookup");
            const Input = std.meta.Child(querying.Input);

            const input: Input = .{
                .count = self.state.count,
                .metadata = self.state.metadata.items,
                .keys = self.state.keys.items,
                .key = @backingInt(key),
            };

            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const result = zx.columns.invoke(querying.executeValue, fixed.allocator(), &input) catch unreachable;

            return if (result) |slot| @intCast(slot) else null;
        }
    };
}

pub const ReadCounter = struct {
    const ir = zx.ir;
    const incrementing = @import("generated_counter_increment");
    const Result = if (generated) @typeInfo(@typeInfo(@TypeOf(incrementing.executeState)).@"fn".return_type.?).error_union.payload else void;
    const State = if (generated) @typeInfo(Result).optional.child else std.AutoHashMapUnmanaged(ir.ExprId, usize);
    const Self = @This();

    state: State = if (generated) .{
        .index = .{
            .count = 0,
            .keys = .{ .items = &.{}, .storage = .plain },
            .buckets = .{ .items = &.{}, .storage = .plain },
        },
        .values = .{ .items = &.{}, .storage = .plain },
    } else .empty,
    pub const empty: Self = .{};

    pub fn indexView(self: *const Self, comptime Index: type) Index {
        const index = &self.state.index;

        return .{ .count = index.count, .keys = index.keys.items, .buckets = index.buckets.items };
    }
    pub fn increment(self: *Self, allocator: std.mem.Allocator, key: ir.ExprId) std.mem.Allocator.Error!void {
        if (!generated) {
            const count = try self.state.getOrPut(allocator, key);

            if (!count.found_existing) count.value_ptr.* = 0;

            count.value_ptr.* += 1;

            return;
        }

        const result = incrementing.executeState(allocator, .{ .state = self.state, .key = @backingInt(key), .maximum = std.math.maxInt(usize) }) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.state = result orelse unreachable;
    }

    pub fn get(self: *const Self, key: ir.ExprId) ?usize {
        if (!generated) return self.state.get(key);

        const querying = @import("generated_counter_get");
        const Input = std.meta.Child(querying.Input);
        const View = std.meta.Child(@FieldType(Input, "state"));
        const Index = std.meta.Child(@FieldType(View, "index"));
        const index = self.indexView(Index);
        const state: View = .{ .index = &index, .values = self.state.values.items };
        const input: Input = .{ .state = &state, .key = @backingInt(key) };
        var fixed = std.heap.FixedBufferAllocator.init(&.{});
        const result = zx.columns.invoke(querying.executeValue, fixed.allocator(), &input) catch unreachable;

        return if (result) |value| @intCast(value) else null;
    }
};

pub fn Observation(comptime Store: type) type {
    return struct {
        const Self = @This();
        const State = std.meta.Child(Store);

        state: State = .{
            .operand = null,
            .prior = 0,
            .count = 0,
            .keys = &.{},
            .buckets = &.{},
            .reads = &.{},
        },
        pub fn commit(self: *Self, lowering: *@import("lower.zig"), pending: Store) std.mem.Allocator.Error!Store {
            const ir = zx.ir;

            if (pending.operand) |operand| {
                const expression: ir.ExprId = @fromBackingInt(operand.key);
                const value: node.ExpressionId = @fromBackingInt(operand.reference);

                if (operand.buffered) {
                    const context = lowering.iteration_value.?;

                    self.state.prior = try context.cache.observe(lowering.allocator, expression, value, null, &context.reads);
                } else {
                    self.state.prior = try lowering.cache.observe(lowering.allocator, expression, value, lowering.cache_reads, null);
                }
            } else {
                const counter = &lowering.iteration_value.?.reads.state;

                self.state.count = counter.index.count;
                self.state.keys = counter.index.keys.items;
                self.state.buckets = counter.index.buckets.items;
                self.state.reads = counter.values.items;
            }

            return &self.state;
        }
    };
}
