const std = @import("std");
const memory = @import("memory");
const budget = @import("allocation_testing");
const testing = std.testing;

// Leave guard page faults visible to the parent process.
pub const std_options: std.Options = .{ .enable_segfault_handler = false };

pub fn main(init: std.process.Init) !void {
    const mode = init.environ_map.get("PROBE_MODE") orelse return error.MissingMode;
    var counting = budget.CountingAllocator{ .child = init.gpa };
    var arena = memory.ScratchArena.init(counting.allocator());

    defer arena.deinit();

    const allocator = arena.allocator();

    if (std.mem.eql(u8, mode, "guard") or std.mem.eql(u8, mode, "overflow")) {
        const bytes = try allocator.alloc(u8, 2 * std.heap.pageSize());
        const ptr: [*]volatile u8 = bytes.ptr;

        for (0..bytes.len) |i| ptr[i] = @truncate(i);

        for (0..bytes.len) |i| {
            if (ptr[i] != @as(u8, @truncate(i))) return error.InvalidByte;
        }

        if (std.mem.eql(u8, mode, "overflow")) ptr[bytes.len] = 1;

        return;
    }

    const bytes = try allocator.alloc(u8, 64);

    @memset(bytes, 42);

    const stale: [*]volatile u8 = bytes.ptr;

    arena.reset(4096);

    if (std.mem.eql(u8, mode, "nocache")) {
        if (arena.queryCapacity() != 0 or counting.alloc_count == 0 or counting.free_count != counting.alloc_count)
            return error.RetainedChunk;

        return;
    }

    if (std.mem.eql(u8, mode, "corrupt")) stale[0] = 0;

    const reused = try allocator.alloc(u8, bytes.len);

    if (reused.ptr != bytes.ptr) return error.ExpectedReuse;
}

test "successful allocation and remap growth increment local and thread totals" {
    var buffer: [128]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    var counting = budget.CountingAllocator{ .child = fixed.allocator() };
    const allocator = counting.allocator();
    const count = budget.heapAllocCount();
    const bytes = budget.heapAllocBytes();
    const first = try allocator.alloc(u8, 16);
    const grown = allocator.remap(first, 32) orelse return error.ExpectedGrowth;

    try testing.expect(allocator.resize(grown, 8));

    allocator.free(grown[0..8]);

    try testing.expectEqual(2, counting.alloc_count);
    try testing.expectEqual(32, counting.alloc_bytes);
    try testing.expectEqual(1, counting.resize_count);
    try testing.expectEqual(1, counting.remap_count);
    try testing.expectEqual(1, counting.free_count);
    try testing.expectEqual(count + 2, budget.heapAllocCount());
    try testing.expectEqual(bytes + 32, budget.heapAllocBytes());
}

fn noAllocation(_: std.mem.Allocator, value: u32) !u32 {
    if (value == 0) return error.InvalidValue;

    return value;
}

fn allocate(allocator: std.mem.Allocator) !void {
    const bytes = try allocator.alloc(u8, 8);

    allocator.free(bytes);
}

test "heap budgets preserve results and errors and detect even freed allocations" {
    try testing.expectEqual(7, try budget.expectZeroHeapAllocs(testing.allocator, noAllocation, .{7}));
    try testing.expectError(error.InvalidValue, budget.expectZeroHeapAllocs(testing.allocator, noAllocation, .{0}));
    try testing.expectError(error.UnexpectedHeapAllocation, budget.expectZeroHeapAllocs(testing.allocator, allocate, .{}));

    var counting = budget.CountingAllocator{ .child = testing.allocator };
    var other = budget.CountingAllocator{ .child = testing.allocator };

    try allocate(counting.allocator());
    try testing.expectEqual(9, try budget.expectZeroHeapAllocsWith(&counting, noAllocation, .{ counting.allocator(), 9 }));
    try testing.expectError(error.UnexpectedHeapAllocation, budget.expectZeroHeapAllocsWith(&counting, allocate, .{counting.allocator()}));
    try testing.expectError(error.UnexpectedHeapAllocation, budget.expectZeroHeapAllocsWith(&counting, allocate, .{other.allocator()}));
}

const Mock = struct {
    pub const zx = struct {
        var count: u64 = 0;
        var address: usize = 0;

        pub fn copyStats() struct { count: u64, tag: u8, ret_addr: usize } {
            return .{ .count = count, .tag = 2, .ret_addr = address };
        }
    };
    fn access(copy: bool) usize {
        if (copy) {
            zx.count += 1;
            zx.address = @returnAddress();
        }

        return 42;
    }
};

test "copy budgets handle direct, shared and absent growth runtime" {
    const Shared = struct {
        pub const zx_abi = Mock;
    };

    try testing.expectEqual(0, budget.copyCount(struct {}));
    try testing.expectEqual(42, try budget.expectZeroCopies(Mock, Mock.access, .{false}));
    try testing.expectError(error.UnexpectedCopy, budget.expectZeroCopies(Mock, Mock.access, .{true}));
    try testing.expectEqual(1, budget.copyCount(Shared));
    try testing.expectError(error.UnexpectedCopy, budget.expectZeroCopies(Shared, Mock.access, .{true}));
}
