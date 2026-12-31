const std = @import("std");
const builtin = @import("builtin");
const rt = @This();
pub const enabled = builtin.mode == .debug or builtin.mode == .safe;
pub const scrub_bit: u8 = 1;
pub const nocache_bit: u8 = 2;
pub const guard_bit: u8 = 4;
var cached = std.atomic.Value(u8).init(0);

threadlocal var test_mask: ?u8 = null;

pub fn setTestOverride(mask: ?u8) void {
    if (comptime builtin.is_test) test_mask = mask;
}

pub fn flags() u8 {
    if (comptime !enabled) return 0;
    if (comptime builtin.is_test) if (test_mask) |mask| return mask;

    const value = cached.load(.acquire);

    if (value != 0) return value & 0x7f;

    var mask: u8 = 0;

    if (comptime builtin.os.tag == .macos or builtin.link_libc) {
        inline for (.{ "ZXC_RT_SCRUB", "ZXC_RT_NOCACHE", "ZXC_RT_GUARD" }, .{ scrub_bit, nocache_bit, guard_bit }) |name, bit| {
            if (std.c.getenv(name)) |val| {
                if (val[0] != 0 and val[0] != '0') mask |= bit;
            }
        }
    }

    cached.store(0x80 | mask, .release);

    return mask;
}

pub fn poison(memory: []u8) void {
    if (flags() & scrub_bit != 0) @memset(memory, 0xdd);
}

pub fn verify(memory: []const u8) void {
    if (flags() & scrub_bit == 0) return;

    for (memory) |byte| if (byte != 0xdd) @panic("ZXC_RT_SCRUB: corrupted reclaimed ScratchArena memory");
}

pub const guard = struct {
    const os = builtin.os.tag;
    const allocator = std.heap.page_allocator;
    pub const Mapping = []align(std.heap.page_size_min) u8;
    pub const supported = os != .windows and os != .wasi and os != .freestanding;

    const Entry = struct {
        chunk: *anyopaque,
        mapping: Mapping,
        next: ?*Entry,
    };

    var first: ?*Entry = null;
    var mutex: std.atomic.Mutex = .unlocked;

    fn register(chunk: *anyopaque, mapping: Mapping) !void {
        const entry = try allocator.create(Entry);

        while (!mutex.tryLock()) std.atomic.spinLoopHint();

        defer mutex.unlock();

        entry.* = .{ .chunk = chunk, .mapping = mapping, .next = first };
        first = entry;
    }

    fn lookup(chunk: *anyopaque, comptime remove: bool) ?Mapping {
        while (!mutex.tryLock()) std.atomic.spinLoopHint();

        var link = &first;

        while (link.*) |entry| : (link = &entry.next) {
            if (entry.chunk != chunk) continue;

            const mapping = entry.mapping;

            if (remove) link.* = entry.next;

            mutex.unlock();

            if (remove) allocator.destroy(entry);

            return mapping;
        }

        mutex.unlock();

        return null;
    }
    pub fn allocate(size: usize) ?[]u8 {
        const page = std.heap.pageSize();

        if (size > std.math.maxInt(usize) - 3 * page) return null;

        const usable = std.mem.alignForward(usize, size, page);
        const map_flags: std.posix.MAP = .{ .TYPE = .PRIVATE, .ANONYMOUS = true };
        const mapping = std.posix.mmap(null, usable + 2 * page, .{}, map_flags, -1, 0) catch return null;
        const middle: Mapping = @alignCast(mapping[page..][0..usable]);
        const rw: std.posix.PROT = .{ .READ = true, .WRITE = true };

        if (std.posix.system.mprotect(middle.ptr, usable, rw) != 0) {
            std.posix.munmap(mapping);

            return null;
        }

        register(@ptrCast(middle.ptr), mapping) catch {
            std.posix.munmap(mapping);

            return null;
        };

        return middle;
    }

    pub fn contains(chunk: *anyopaque) bool {
        return supported and (builtin.is_test or rt.flags() & rt.guard_bit != 0) and lookup(chunk, false) != null;
    }

    pub fn release(chunk: *anyopaque) bool {
        if (comptime !supported) return false;
        if (!builtin.is_test and rt.flags() & rt.guard_bit == 0) return false;

        const mapping = lookup(chunk, true) orelse return false;

        std.posix.munmap(mapping);

        return true;
    }
};

pub const hooks = struct {
    pub fn freshMode(len: usize) ?bool {
        const mask = rt.flags();

        if (guard.supported and mask & rt.guard_bit != 0 and len >= std.heap.pageSize()) return true;
        if (mask & rt.nocache_bit != 0) return false;

        return null;
    }
    pub fn fresh(self: anytype, header: usize, len: usize, alignment: std.mem.Alignment, guarded: bool) ?[*]u8 {
        const padding = alignment.toByteUnits() - 1;
        const size = std.math.add(usize, header + padding, len) catch return null;

        const memory = if (guard.supported and guarded)
            guard.allocate(size) orelse return null

        else
            (self.child.rawAlloc(size, .@"16", @returnAddress()) orelse return null)[0..size];

        const chunk: @TypeOf(self.first.?) = @ptrCast(@alignCast(memory.ptr));
        const base = @intFromPtr(memory.ptr) + header;
        const limit = @intFromPtr(memory.ptr) + memory.len;
        const start = alignment.backward(limit - len);

        rt.poison(memory[header..]);

        const link = if (self.current) |current| &current.next else &self.first;

        chunk.* = .{ .next = link.*, .size = limit - base };
        link.* = chunk;
        self.current = chunk;
        self.end = start + len - base;
        self.min_addr = @min(self.min_addr, base);
        self.max_addr = @max(self.max_addr, limit);

        return @ptrFromInt(start);
    }
};

pub const scrub = struct {
    pub fn reclaim(position: anytype, first: anytype, header: usize, retain: bool) void {
        if (rt.flags() & rt.scrub_bit == 0) return;
        if (!retain and position.chunk == null) return;

        var next = position.chunk orelse first;
        var offset = position.end;

        while (next) |chunk| : (next = chunk.next) {
            const bytes: [*]u8 = @ptrCast(chunk);

            @memset(bytes[header + offset .. header + chunk.size], 0xdd);

            if (!retain) break;

            offset = 0;
        }
    }

    pub fn release(chunk: *anyopaque, data: []u8) bool {
        rt.poison(data);

        return guard.release(chunk);
    }
    pub fn grow(chunk: anytype, header: usize, capacity: usize, end: usize, required: usize) void {
        const data = @as([*]u8, @ptrCast(chunk))[header..][0..capacity];

        rt.poison(data[chunk.size..]);
        rt.verify(data[end..@min(required, chunk.size)]);
    }

    pub fn resize(data: []u8, end: usize, required: usize) void {
        if (required < end) rt.poison(data[required..end]) else rt.verify(data[end..required]);
    }
};
