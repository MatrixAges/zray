const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
pub const Facade = @import("generated_cache_facade");
pub const Request = @typeInfo(@TypeOf(Facade.executeState)).@"fn".param_types[1].?;
const State = @FieldType(Request, "state");

fn Argument(comptime field: []const u8) type {
    return std.meta.Child(@typeInfo(@FieldType(Request, field)).optional.child);
}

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
        const Self = @This();
        const WriteResult = struct { previous: ?u32, prior: u64 };

        state: State = .{
            .count = 0,
            .metadata = .{ .items = &.{}, .storage = .plain },
            .keys = .{ .items = &.{}, .storage = .plain },
            .values = .{ .items = &.{}, .storage = .plain },
        },
        allocator: ?std.mem.Allocator = null,
        pub const empty: Self = .{};
        pub const SnapshotBuffer = [256]u8;

        pub fn put(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!void {
            _ = try self.write(allocator, key, value, null, null);
        }
        pub fn observe(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!u64 {
            return (try self.write(allocator, key, value, dense, sparse)).prior;
        }
        fn write(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!WriteResult {
            self.allocator = allocator;

            const Input = Argument("aggregate_observe_operand");
            const Counter = std.meta.Child(@typeInfo(@FieldType(Input, "sparse")).optional.child);
            const Index = std.meta.Child(@FieldType(Counter, "index"));
            const index = if (sparse) |reads| reads.indexView(Index) else undefined;
            const counter: Counter = if (sparse) |reads| .{ .index = &index, .values = reads.state.values.items } else undefined;

            const input: Input = .{
                .key = @backingInt(key),
                .value = @backingInt(value),
                .dense = dense,
                .sparse = if (sparse != null) &counter else null,
            };

            const result = Facade.executeState(allocator, std.mem.zeroInit(Request, .{
                .op = .AggregateObserveOperand,
                .state = self.state,
                .aggregate_observe_operand = &input,
            })) catch |err| {
                if (err == error.OutOfMemory and dense == null and sparse == null) {
                    if (self.get(key)) |previous| {
                        if (self.overwrite(key, value)) return .{ .previous = @backingInt(previous), .prior = 0 };
                    }
                }

                return @import("construction/publication.zig").failure(err);
            };

            self.state = result.state;

            const output = result.aggregate_observe_operand.?;

            return .{ .previous = output.previous, .prior = output.prior };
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
            const result = try self.write(allocator, key, value, null, null);

            return if (result.previous) |previous| @fromBackingInt(previous) else null;
        }
        pub fn restoreEntry(self: *Self, allocator: std.mem.Allocator, key: Key, previous: ?node.ExpressionId) void {
            self.allocator = allocator;

            const result = Facade.executeState(allocator, std.mem.zeroInit(Request, .{
                .op = .CacheRestoreEntry,
                .state = self.state,
                .cache_restore_entry = @as(@typeInfo(@FieldType(Request, "cache_restore_entry")).optional.child, &.{
                    .key = @backingInt(key),
                    .previous = if (previous) |value| @backingInt(value) else null,
                }),
            })) catch |err| {
                if (err == error.OutOfMemory) if (previous) |value| {
                    if (self.overwrite(key, value)) return;
                };

                unreachable;
            };

            self.state = result.state;
        }
        fn overwrite(self: *Self, key: Key, value: node.ExpressionId) bool {
            if (self.state.count == 0) return false;

            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            const result = Facade.executeState(self.allocator orelse fixed.allocator(), std.mem.zeroInit(Request, .{
                .op = .CacheOverwrite,
                .state = self.state,
                .cache_overwrite = @as(@typeInfo(@FieldType(Request, "cache_overwrite")).optional.child, &.{ .key = @backingInt(key), .value = @backingInt(value) }),
            })) catch unreachable;

            if (result.cache_overwrite.?.value == null) return false;

            self.state = result.state;

            return true;
        }
        pub fn get(self: *const Self, key: Key) ?node.ExpressionId {
            return self.lookup(key, null, .{});
        }
        pub fn read(self: *const Self, key: Key, reads: []u64, probe: Probe) ?node.ExpressionId {
            return self.lookup(key, reads, probe);
        }
        fn lookup(self: *const Self, key: Key, reads: ?[]u64, probe: Probe) ?node.ExpressionId {
            if (probe.checked and probe.value == null) return null;
            if (!probe.checked and self.state.count == 0) return null;

            const Input = Argument("expression_cache_read");
            const input: Input = .{ .key = @backingInt(key), .reads = reads, .probe = &probe.view(std.meta.Child(@FieldType(Input, "probe"))) };
            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            const result = Facade.executeState(fixed.allocator(), std.mem.zeroInit(Request, .{
                .op = .ExpressionCacheRead,
                .state = self.state,
                .expression_cache_read = &input,
            })) catch unreachable;

            const output = result.expression_cache_read.?;

            if (output.reads) |next| reads.?[@backingInt(key)] = next;

            return if (output.value) |id| @fromBackingInt(id) else null;
        }
        pub fn contains(self: *const Self, key: Key) bool {
            return self.get(key) != null;
        }

        pub fn remove(self: *Self, key: Key) bool {
            return self.state.remove(key);
        }
        pub fn removeKeys(self: *Self, keys: []const u32) void {
            if (keys.len == 0 or self.state.count == 0) return;

            var fixed = std.heap.FixedBufferAllocator.init(&.{});

            const result = Facade.executeState(self.allocator orelse fixed.allocator(), std.mem.zeroInit(Request, .{
                .op = .CacheRemoveKeys,
                .state = self.state,
                .cache_remove_keys = @as(@typeInfo(@FieldType(Request, "cache_remove_keys")).optional.child, &.{ .keys = keys }),
            })) catch unreachable;

            self.state = result.state;
        }
        pub fn snapshot(self: *const Self, allocator: std.mem.Allocator, keys: []const Key) std.mem.Allocator.Error![]const ?u32 {
            if (keys.len == 0) return &.{};

            const result = Facade.executeState(allocator, std.mem.zeroInit(Request, .{
                .op = .CacheSnapshot,
                .state = self.state,
                .cache_snapshot = @as(@typeInfo(@FieldType(Request, "cache_snapshot")).optional.child, &.{ .keys = rawKeys(keys) }),
            })) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return result.cache_snapshot.?.items;
        }
        pub fn restore(self: *Self, allocator: std.mem.Allocator, keys: []const Key, values: []const ?u32) void {
            if (keys.len == 0) return;

            self.allocator = allocator;

            const result = Facade.executeState(allocator, std.mem.zeroInit(Request, .{
                .op = .CacheRestore,
                .state = self.state,
                .cache_restore = @as(@typeInfo(@FieldType(Request, "cache_restore")).optional.child, &.{ .keys = rawKeys(keys), .previous = values }),
            })) catch unreachable;

            self.state = result.state;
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
    const CounterInput = @typeInfo(@FieldType(Request, "counter_increment")).optional.child;
    const CounterState = @FieldType(CounterInput, "state");
    const Self = @This();

    state: CounterState = .{
        .index = .{
            .count = 0,
            .keys = .{ .items = &.{}, .storage = .plain },
            .buckets = .{ .items = &.{}, .storage = .plain },
        },
        .values = .{ .items = &.{}, .storage = .plain },
    },
    pub const empty: Self = .{};

    pub fn indexView(self: *const Self, comptime Index: type) Index {
        const index = &self.state.index;

        return .{ .count = index.count, .keys = index.keys.items, .buckets = index.buckets.items };
    }
    pub fn increment(self: *Self, allocator: std.mem.Allocator, key: ir.ExprId) std.mem.Allocator.Error!void {
        const result = Facade.executeState(allocator, std.mem.zeroInit(Request, .{
            .op = .CounterIncrement,
            .counter_increment = @as(@typeInfo(@FieldType(Request, "counter_increment")).optional.child, .{ .state = self.state, .key = @backingInt(key), .maximum = std.math.maxInt(usize) }),
        })) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.state = result.counter_increment.?.value orelse unreachable;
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
