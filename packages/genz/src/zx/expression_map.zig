const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const generated = @import("genz_options").generated_analysis;
const writing = @import("generated_aggregate_observe_operand");
const restoring = @import("generated_cache_restore_entry");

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
        const State = if (generated) @typeInfo(@typeInfo(@TypeOf(restoring.executeState)).@"fn".return_type.?).error_union.payload else std.AutoHashMapUnmanaged(Key, node.ExpressionId);
        const Self = @This();
        const WriteResult = struct { previous: ?u32, prior: u64 };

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

            _ = try self.write(allocator, key, value, null, null);
        }
        pub fn observe(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!u64 {
            return (try self.write(allocator, key, value, dense, sparse)).prior;
        }
        fn write(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!WriteResult {
            const Parameter = @typeInfo(@TypeOf(writing.executeState)).@"fn".param_types[1].?;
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

            const result = writing.executeState(allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| {
                if (err == error.OutOfMemory and dense == null and sparse == null) {
                    if (self.get(key)) |previous| {
                        if (self.overwrite(key, value)) return .{ .previous = @backingInt(previous), .prior = 0 };
                    }
                }

                return @import("construction/publication.zig").failure(err);
            };

            self.state = zx.columns.view(State, result.state);

            return .{ .previous = result.previous, .prior = result.prior };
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

            const result = try self.write(allocator, key, value, null, null);

            return if (result.previous) |previous| @fromBackingInt(previous) else null;
        }
        pub fn restoreEntry(self: *Self, allocator: std.mem.Allocator, key: Key, previous: ?node.ExpressionId) void {
            if (!generated) {
                if (previous) |value| self.put(allocator, key, value) catch unreachable else _ = self.remove(key);

                return;
            }

            self.state = restoring.executeState(allocator, .{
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

            return self.lookup(key, null, .{});
        }
        pub fn read(self: *const Self, key: Key, reads: []u64, probe: Probe) ?node.ExpressionId {
            if (!generated) {
                const value = if (probe.checked) probe.value orelse return null else @backingInt(self.state.get(key) orelse return null);

                reads[@backingInt(key)] += 1;

                return @fromBackingInt(value);
            }

            return self.lookup(key, reads, probe);
        }
        fn lookup(self: *const Self, key: Key, reads: ?[]u64, probe: Probe) ?node.ExpressionId {
            if (probe.checked and probe.value == null) return null;
            if (!probe.checked and self.state.count == 0) return null;

            const entry = @import("generated_expression_cache_read");
            const Input = std.meta.Child(entry.Input);
            const state = self.view(std.meta.Child(@FieldType(Input, "state")));
            const input: Input = .{ .state = &state, .key = @backingInt(key), .reads = reads, .probe = &probe.view(std.meta.Child(@FieldType(Input, "probe"))) };
            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const result = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;

            if (result.reads) |next| reads.?[@backingInt(key)] = next;

            return if (result.value) |id| @fromBackingInt(id) else null;
        }
        pub fn contains(self: *const Self, key: Key) bool {
            if (!generated) return self.state.contains(key);

            return self.get(key) != null;
        }

        pub fn remove(self: *Self, key: Key) bool {
            return self.state.remove(key);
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
        return self.state.get(key);
    }
};

pub fn lowerOperands(comptime entry: type, lowering: *@import("lower.zig"), allocator: std.mem.Allocator, input: std.meta.Child(entry.Input)) @import("lower.zig").Error!entry.Output {
    const Progress = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Input), "operands")).optional.child);
    const publication = @import("construction/publication.zig");
    var request = input;
    var outcome = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);

    while (outcome.operands) |step| {
        const cursor = step.cursor.?;
        var progress: Progress = .{ .cursor = cursor, .prepared = null, .value = null, .operand = null, .prior = null };

        if (step.prepared) |prepared| {
            const expression = try lowering.expr(@fromBackingInt(prepared.key));

            progress.prepared = prepared;
            progress.value = @backingInt(expression);
        } else {
            const operand = step.operand.?;
            const key: zx.ir.ExprId = @fromBackingInt(operand.key);
            const reference: node.ExpressionId = @fromBackingInt(operand.reference);
            progress.operand = operand;

            progress.prior = if (cursor.buffered) buffered: {
                const context = lowering.iteration_value.?;

                break :buffered try context.cache.observe(lowering.allocator, key, reference, null, &context.reads);
            } else try lowering.cache.observe(lowering.allocator, key, reference, lowering.cache_reads, null);
        }

        request.operands = &progress;
        outcome = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);
    }

    return outcome;
}
