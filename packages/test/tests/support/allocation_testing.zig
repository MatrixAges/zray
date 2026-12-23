const std = @import("std");

pub fn checkAllAllocationFailures(backing_allocator: std.mem.Allocator, comptime test_fn: anytype, extra_args: anytype) !void {
    const DeterministicBacking = struct {
        child: std.mem.Allocator,
        const min_align: std.mem.Alignment = .@"64";

        fn effectiveAlignment(alignment: std.mem.Alignment) std.mem.Alignment {
            return if (@backingInt(alignment) < @backingInt(min_align)) min_align else alignment;
        }
        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            return self.child.rawAlloc(len, effectiveAlignment(alignment), ret_addr);
        }
        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            self.child.rawFree(memory, effectiveAlignment(alignment), ret_addr);
        }
    };

    var deterministic: DeterministicBacking = .{ .child = backing_allocator };

    const allocator: std.mem.Allocator = .{
        .ptr = &deterministic,
        .vtable = &.{
            .alloc = DeterministicBacking.alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = DeterministicBacking.free,
        },
    };

    const Errors = @typeInfo(@typeInfo(@TypeOf(test_fn)).@"fn".return_type.?).error_union.error_set;

    const Checked = struct {
        fn run(memory: std.mem.Allocator, args: @TypeOf(extra_args)) (Errors || std.mem.Allocator.Error)!void {
            try @call(.auto, test_fn, .{memory} ++ args);
        }
    };

    try std.testing.checkAllAllocationFailures(allocator, Checked.run, .{extra_args});
}

threadlocal var tl_heap_alloc_count: u64 = 0;
threadlocal var tl_heap_alloc_bytes: u64 = 0;

pub fn heapAllocCount() u64 {
    return tl_heap_alloc_count;
}

pub fn heapAllocBytes() u64 {
    return tl_heap_alloc_bytes;
}

pub const CountingAllocator = struct {
    child: std.mem.Allocator,
    alloc_count: usize = 0,
    alloc_bytes: usize = 0,
    resize_count: usize = 0,
    remap_count: usize = 0,
    free_count: usize = 0,
    pub fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn record(self: *CountingAllocator, len: usize) void {
        self.alloc_count += 1;
        self.alloc_bytes += len;
        tl_heap_alloc_count += 1;
        tl_heap_alloc_bytes += len;
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const ptr = self.child.rawAlloc(len, alignment, addr) orelse return null;

        self.record(len);

        return ptr;
    }
    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.resize_count += 1;

        return self.child.rawResize(memory, alignment, len, addr);
    }
    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.remap_count += 1;
        const ptr = self.child.rawRemap(memory, alignment, len, addr) orelse return null;

        if (len > memory.len) self.record(if (ptr == memory.ptr) len - memory.len else len);

        return ptr;
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));

        self.free_count += 1;

        self.child.rawFree(memory, alignment, addr);
    }
};

fn BudgetResult(comptime Result: type, comptime Errors: type) type {
    return switch (@typeInfo(Result)) {
        .error_union => |eu| (Errors || eu.error_set)!eu.payload,
        else => Errors!Result,
    };
}

pub fn expectZeroHeapAllocs(backing: std.mem.Allocator, comptime f: anytype, args: anytype) BudgetResult(@TypeOf(@call(.auto, f, .{backing} ++ args)), error{UnexpectedHeapAllocation}) {
    var counting = CountingAllocator{ .child = backing };

    return expectZeroHeapAllocsWith(&counting, f, .{counting.allocator()} ++ args);
}

pub fn expectZeroHeapAllocsWith(counting: *CountingAllocator, comptime f: anytype, args: anytype) BudgetResult(@TypeOf(@call(.auto, f, args)), error{UnexpectedHeapAllocation}) {
    const count = counting.alloc_count;
    const bytes = counting.alloc_bytes;
    const thread_count = heapAllocCount();
    const thread_bytes = heapAllocBytes();
    const result = @call(.auto, f, args);
    const delta = @max(counting.alloc_count - count, heapAllocCount() - thread_count);

    if (delta != 0) {
        const size = @max(counting.alloc_bytes - bytes, heapAllocBytes() - thread_bytes);

        std.debug.print("expectZeroHeapAllocs violated: +{d} heap allocs (+{d} bytes)\n", .{ delta, size });

        return error.UnexpectedHeapAllocation;
    }

    return result;
}

const CopyStats = struct { count: u64, tag: u8, ret_addr: usize };

fn readCopyStats(comptime Program: type) CopyStats {
    const stats = if (@hasDecl(Program, "zx") and @hasDecl(Program.zx, "copyStats"))
        Program.zx.copyStats()

    else if (@hasDecl(Program, "zx_abi") and @hasDecl(Program.zx_abi, "zx") and @hasDecl(Program.zx_abi.zx, "copyStats"))
        Program.zx_abi.zx.copyStats()
    else
        return .{ .count = 0, .tag = 0, .ret_addr = 0 };

    return .{ .count = stats.count, .tag = stats.tag, .ret_addr = stats.ret_addr };
}

pub fn copyCount(comptime Program: type) u64 {
    return readCopyStats(Program).count;
}

fn copyLocation(allocator: std.mem.Allocator, addr: usize) ?[]const u8 {
    if (std.debug.SelfInfo == void or addr == 0) return null;

    const info = std.debug.getSelfDebugInfo() catch return null;
    var symbols: std.ArrayList(std.debug.Symbol) = .empty;

    info.getSymbols(std.Options.debug_io, allocator, allocator, addr - 1, false, &symbols) catch return null;

    for (symbols.items) |symbol| {
        if (symbol.source_location) |loc| {
            return std.fmt.allocPrint(allocator, "{s}:{d}:{d}", .{ loc.file_name, loc.line, loc.column }) catch null;
        }

        if (symbol.name) |name| return name;
    }

    return null;
}

pub fn expectZeroCopies(comptime Program: type, comptime f: anytype, args: anytype) BudgetResult(@TypeOf(@call(.auto, f, args)), error{UnexpectedCopy}) {
    const before = copyCount(Program);
    const result = @call(.auto, f, args);
    const after = readCopyStats(Program);

    if (after.count > before) {
        const tag: []const u8 = switch (after.tag) {
            1 => "duplicate",
            2 => "copySlice",
            3 => "copySliceShallow",
            4 => "copyMap",
            else => "unknown",
        };

        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        const loc = copyLocation(arena.allocator(), after.ret_addr) orelse "unknown";

        std.debug.print("expectZeroCopies violated: +{d} copies (last={s}, addr=0x{x}, loc={s})\n", .{
            after.count - before, tag, after.ret_addr, loc,
        });

        return error.UnexpectedCopy;
    }

    return result;
}

pub fn expectWarmArena(comptime f: fn (*std.heap.ArenaAllocator) anyerror!void) !void {
    var counting = CountingAllocator{ .child = std.testing.allocator };
    var arena = std.heap.ArenaAllocator.init(counting.allocator());

    defer arena.deinit();

    try f(&arena);
    try std.testing.expect(arena.reset(.retain_capacity));
    try expectZeroHeapAllocsWith(&counting, f, .{&arena});
}
