const std = @import("std");
const zx = @import("zx");
const columns = zx.columns;
const generated = @import("genz_options").generated_analysis;
const Digest = @import("../memo.zig").Digest;
const touching = @import("generated_uniqueness_memo_touch");
const unused = @import("generated_uniqueness_memo_unused");
const Error = std.mem.Allocator.Error;

pub fn Table(comptime Value: type) type {
    if (!generated) return std.AutoHashMapUnmanaged(Digest, Value);

    return struct {
        const Self = @This();
        pub const empty: Self = .{};

        keys: std.ArrayList(Digest) = .empty,
        values: std.ArrayList(Value) = .empty,
        buckets: []u32 = &.{},
        limit: usize = 0,
        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.keys.deinit(allocator);
            self.values.deinit(allocator);
            allocator.free(self.buckets);
        }

        pub fn get(self: *const Self, key: Digest) ?Value {
            const row = self.rowFor(&key) orelse return null;

            return self.values.items[row];
        }
        pub fn use(self: *Self, key: Digest) ?Value {
            const row = self.touch(key) orelse return null;

            return self.values.items[row];
        }
        pub fn keep(self: *Self, key: Digest) void {
            _ = self.touch(key);
        }
        pub fn put(self: *Self, allocator: std.mem.Allocator, key: Digest, value: Value, changed: *bool) Error!u32 {
            return Publication.put(self, allocator, &key, &value, changed);
        }
        pub fn ensureUnusedCapacity(self: *Self, allocator: std.mem.Allocator, additional: u32) Error!void {
            if (additional <= self.limit - self.keys.items.len) return;

            return Reserve.grow(self, allocator, additional);
        }
        pub fn hasUnused(self: *const Self) bool {
            const used = zx.memory.borrowReadColumn(bool, "used", self.values.items);
            const input: std.meta.Child(unused.Input) = .{ .count = self.values.items.len, .used = @ptrCast(&used) };
            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            return unused.executeIn(scratch.allocator(), &input) catch unreachable;
        }
        fn touch(self: *Self, key: Digest) ?u32 {
            const row = self.rowFor(&key) orelse return null;

            self.values.items[row].used = true;

            return row;
        }
        pub fn probe(self: *const Self, comptime View: type) View {
            return .{
                .keys = std.mem.sliceAsBytes(self.keys.items),
                .buckets = self.buckets,
            };
        }
        fn rowFor(self: *const Self, key: *const Digest) ?u32 {
            const input: std.meta.Child(touching.Input) = .{
                .keys = std.mem.sliceAsBytes(self.keys.items),
                .buckets = self.buckets,
                .key = key,
            };

            var scratch = std.heap.FixedBufferAllocator.init(&.{});

            return columns.invoke(touching.executeValue, scratch.allocator(), &input) catch unreachable;
        }
    };
}

pub const Record = struct {
    const Memo = @import("../memo.zig");
    const publication = Publication;

    pub fn Frame(comptime kind: Memo.Kind, comptime Target: type) type {
        return struct {
            const Self = @This();

            table: Publication.Write(@FieldType(Memo, @tagName(kind))),
            value: Memo.Result(kind),
            target: Target,
            pub fn open(self: *Self, memo: *Memo) void {
                self.table.open(&@field(memo, @tagName(kind)), memo.arena.child_allocator, &memo.changed, &memo.key, std.mem.asBytes(&self.value));

                self.target = self.table.view(Target);
            }
        };
    }
};

pub const Publication = struct {
    const entry = @import("generated_uniqueness_memo_store");
    const Input = std.meta.Child(entry.Input);

    pub fn StoreHost(comptime Entry: type) type {
        const State = std.meta.Child(@FieldType(Entry.zx_pending, "store_0"));
        const Value = std.meta.Child(State);

        return struct {
            const Self = @This();

            value: Value = .{ .row = 0, .bucket = null, .buckets = &.{}, .used = 0, .limit = 0, .changed = false },
            state: State = undefined,
            store_0: *State = undefined,
            pub fn init(self: *Self, used: u32, limit: u64, changed: bool) void {
                self.value = .{ .row = 0, .bucket = null, .buckets = &.{}, .used = used, .limit = limit, .changed = changed };
                self.state = &self.value;
                self.store_0 = &self.state;
            }
            pub fn commit(self: *Self, pending: anytype) error{}!void {
                if (pending.store_0) |next| self.store_0.* = next;
            }
        };
    }

    pub fn Write(comptime TableType: type) type {
        return struct {
            const Self = @This();
            table: *TableType,
            allocator: std.mem.Allocator,
            initial_used: u32,
            changed: *bool,
            key: []const u8,
            value: []const u8,
            pub fn open(self: *Self, table: *TableType, allocator: std.mem.Allocator, changed: *bool, key: []const u8, value: []const u8) void {
                self.* = .{
                    .table = table,
                    .allocator = allocator,
                    .initial_used = @intCast(table.keys.items.len),
                    .changed = changed,
                    .key = key,
                    .value = value,
                };
            }
            pub fn view(self: *Self, comptime View: type) View {
                return .{
                    .keys = std.mem.sliceAsBytes(self.table.keys.items),
                    .buckets = self.table.buckets,
                    .current = self.initial_used,
                    .limit = self.table.limit,
                    .digest = self.key,
                };
            }
            pub fn finish(self: *Self, state: anytype) std.mem.Allocator.Error!void {
                if (!state.changed) return;

                const table = self.table;
                const limit: usize = @intCast(state.limit);

                const buckets = if (state.buckets.len == 0)
                    table.buckets
                else
                    try Reserve.prepare(table, self.allocator, limit, state.buckets);

                const row: usize = @intCast(state.row);

                if (state.bucket) |bucket| {
                    @memcpy(std.mem.asBytes(&table.keys.allocatedSlice()[row]), self.key);

                    buckets[bucket] = @intCast(row + 1);
                }

                @memcpy(std.mem.asBytes(&table.values.allocatedSlice()[row]), self.value);

                if (state.buckets.len != 0) {
                    self.allocator.free(table.buckets);

                    table.buckets = buckets;
                }

                table.keys.items.len = state.used;
                table.values.items.len = state.used;
                table.limit = limit;
                self.changed.* = true;
            }
        };
    }
    pub fn put(table: anytype, allocator: std.mem.Allocator, key: anytype, value: anytype, changed: *bool) std.mem.Allocator.Error!u32 {
        var frame: Write(@TypeOf(table.*)) = undefined;
        var host: StoreHost(entry) = .{};

        frame.open(table, allocator, changed, key, std.mem.asBytes(value));
        host.init(frame.initial_used, 0, false);

        const input = frame.view(Input);
        var scratch_buf: [256]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

        const row = entry.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("memo publication failed: {s}", .{@errorName(err)}),
        };

        try frame.finish(host.state.*);

        return @intCast(row);
    }
};

const Reserve = struct {
    const entry = @import("generated_uniqueness_memo_reserve");
    const Input = std.meta.Child(entry.Input);

    pub fn grow(table: anytype, allocator: std.mem.Allocator, additional: u32) std.mem.Allocator.Error!void {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const input: Input = .{
            .keys = std.mem.sliceAsBytes(table.keys.items),
            .current = table.keys.items.len,
            .additional = additional,
        };

        const result = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("memo table could not be rehashed: {s}", .{@errorName(err)}),
        };

        const limit: usize = @intCast(result.limit);
        const buckets = try prepare(table, allocator, limit, result.buckets);

        allocator.free(table.buckets);

        table.buckets = buckets;
        table.limit = limit;
    }
    pub fn prepare(table: anytype, allocator: std.mem.Allocator, limit: usize, buckets: []const u32) std.mem.Allocator.Error![]u32 {
        try table.keys.ensureTotalCapacity(allocator, limit);
        try table.values.ensureTotalCapacity(allocator, limit);

        return allocator.dupe(u32, buckets);
    }
};
