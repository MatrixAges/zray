//! A bump allocator owned by one thread. `std.heap.ArenaAllocator` is shared safely between threads, which costs an
//! atomic read-modify-write on every allocation; generated code allocates in small pieces from the arena its host
//! hands it, so a host that keeps the arena on one thread allocates here with a pointer bump instead. Memory comes from
//! `child` in geometrically growing chunks. The page allocator rounds each chunk, including its header, up to whole pages.
const std = @import("std");
const Self = @This();
const rt = @import("debug_rt.zig");
const scrub = rt.scrub;
const hooks = rt.hooks;
const guard = rt.guard;

child: std.mem.Allocator,
/// The oldest chunk; the chunks follow in the order they were made.
first: ?*Chunk = null,
/// The chunk allocated from. A reset starts again from the first chunk, and the later ones are used again in order
/// before a new chunk is made.
current: ?*Chunk = null,
/// Bytes used in the current chunk.
end: usize = 0,

/// Bounding box of all live chunks `[min_addr, max_addr)` for O(1) fast-reject in `contains`.
min_addr: usize = std.math.maxInt(usize),
max_addr: usize = 0,
minimum_chunk: usize = smallest - header,
const Chunk = struct { next: ?*Chunk, size: usize };
const header = std.mem.alignForward(usize, @sizeOf(Chunk), 16);
/// Default minimum chunk size including the header for non-page allocators.
const smallest = 4 << 10;
pub const Checkpoint = struct { chunk: ?*Chunk, end: usize };

pub fn init(child: std.mem.Allocator) Self {
    return .{ .child = child };
}

pub fn initSmall(child: std.mem.Allocator) Self {
    return .{ .child = child, .minimum_chunk = 0 };
}

/// Starts with one chunk of at least `size` usable bytes.
pub fn initCapacity(child: std.mem.Allocator, size: usize) std.mem.Allocator.Error!Self {
    const aligned_size = if (child.vtable == std.heap.page_allocator.vtable) blk: {
        const page = std.heap.pageSize();

        if (size > std.math.maxInt(usize) - header - (page - 1)) return error.OutOfMemory;

        break :blk std.mem.alignForward(usize, header + size, page) - header;
    } else size;

    const memory = child.rawAlloc(header + aligned_size, .@"16", @returnAddress()) orelse return error.OutOfMemory;
    const chunk: *Chunk = @ptrCast(@alignCast(memory));

    chunk.* = .{ .next = null, .size = aligned_size };

    if (comptime rt.enabled) rt.poison(bytes(chunk)[header..]);

    const start = base(chunk);

    return .{ .child = child, .first = chunk, .current = chunk, .min_addr = start, .max_addr = start + aligned_size };
}

pub fn deinit(self: *Self) void {
    self.release(self.first);

    self.* = undefined;
}

/// Saves an append position. A rewind releases every later chunk and invalidates later checkpoints.
pub fn checkpoint(self: *const Self) Checkpoint {
    return .{ .chunk = self.current, .end = self.end };
}

pub fn rewind(self: *Self, position: Checkpoint) void {
    if (comptime rt.enabled) scrub.reclaim(position, self.first, header, false);

    const link = if (position.chunk) |chunk| &chunk.next else &self.first;

    self.release(link.*);

    link.* = null;
    self.current = position.chunk;
    self.end = position.end;

    self.recomputeBounds();
}

/// Reuses the chunks beyond this checkpoint for the next scoped allocation.
pub fn rewindRetainingCapacity(self: *Self, position: Checkpoint) void {
    if (comptime rt.enabled) {
        if (rt.flags() & rt.nocache_bit != 0) return self.rewind(position);

        scrub.reclaim(position, self.first, header, true);
    }

    self.current = position.chunk orelse self.first;
    self.end = position.end;
}

/// Reuse all unguarded chunks within budget, otherwise keep at most one, shrinking it in place if needed.
pub fn reset(self: *Self, limit: usize) void {
    if (comptime rt.enabled) if (rt.flags() & rt.nocache_bit != 0) return self.rewind(.{ .chunk = null, .end = 0 });
    if (limit == 0) return self.rewind(.{ .chunk = null, .end = 0 });

    var total: usize = 0;
    var has_guarded = false;
    var best: ?*Chunk = null;
    var oversized: ?*Chunk = null;
    var next = self.first;

    while (next) |chunk| : (next = chunk.next) {
        total += chunk.size;

        if (rt.enabled and guard.contains(chunk)) {
            has_guarded = true;
        } else if (chunk.size <= limit and (best == null or chunk.size > best.?.size)) {
            best = chunk;
        } else if (chunk.size > limit and (oversized == null or chunk.size < oversized.?.size)) {
            oversized = chunk;
        }
    }

    next = self.first;

    if (!has_guarded and total <= limit) {
        if (comptime rt.enabled) {
            while (next) |chunk| : (next = chunk.next) rt.poison(bytes(chunk)[header..]);
        }

        self.current = self.first;
        self.end = 0;

        return;
    }

    if (best == null or best.?.size < limit / 2) if (oversized) |over| {
        const page_backed = self.child.vtable == std.heap.page_allocator.vtable;

        const target_total = if (page_backed)
            std.mem.alignBackward(usize, limit, std.heap.pageSize())
        else
            header +| limit;

        if (target_total > header and self.child.rawResize(bytes(over), .@"16", target_total, @returnAddress())) {
            over.size = target_total - header;
            best = over;
        }
    };

    while (next) |chunk| {
        next = chunk.next;

        if (chunk != best) self.releaseOne(chunk);
    }

    if (best) |chunk| {
        chunk.next = null;

        if (comptime rt.enabled) rt.poison(bytes(chunk)[header..]);
    }

    self.first = best;
    self.current = best;
    self.end = 0;

    self.recomputeBounds();
}

/// Shrinks the tail page-backed chunk to the live high-water mark so long-lived adopted arenas keep no slack pages.
pub fn trim(self: *Self) void {
    const cur = self.current orelse return;

    if (cur.next) |extra| {
        self.release(extra);

        cur.next = null;
    }

    const guarded = if (comptime rt.enabled) guard.contains(cur) else false;

    if (!guarded and self.child.vtable == std.heap.page_allocator.vtable) {
        const page = std.heap.pageSize();
        const target_total = std.mem.alignForward(usize, header + self.end, page);

        if (target_total > header and target_total < header + cur.size) {
            if (self.child.rawResize(bytes(cur), .@"16", target_total, @returnAddress())) {
                cur.size = target_total - header;
            }
        }
    }

    self.recomputeBounds();
}

pub fn contains(self: *const Self, address: usize) bool {
    if (address < self.min_addr or address >= self.max_addr) return false;

    const active = self.current orelse return false;
    const first = self.first orelse return false;

    if (first == active) {
        const start = base(first);

        return address >= start and address < start + self.end;
    }

    var next: ?*Chunk = first;

    while (next) |chunk| : (next = chunk.next) {
        const start = base(chunk);
        const used = if (chunk == active) self.end else chunk.size;

        if (address >= start and address < start + used) return true;
        if (chunk == active) break;
    }

    return false;
}

pub fn containsSlice(self: *const Self, ptr: anytype, len: usize) bool {
    if (len == 0) return false;

    return self.contains(@intFromPtr(ptr));
}

fn recordChunk(self: *Self, chunk: *Chunk) void {
    const start = base(chunk);
    const limit = start + chunk.size;

    if (start < self.min_addr) self.min_addr = start;
    if (limit > self.max_addr) self.max_addr = limit;
}

fn recomputeBounds(self: *Self) void {
    var min_addr: usize = std.math.maxInt(usize);
    var max_addr: usize = 0;
    var next = self.first;

    while (next) |chunk| : (next = chunk.next) {
        const start = base(chunk);
        const limit = start + chunk.size;

        if (start < min_addr) min_addr = start;
        if (limit > max_addr) max_addr = limit;
    }

    self.min_addr = min_addr;
    self.max_addr = max_addr;
}

pub fn allocator(self: *Self) std.mem.Allocator {
    return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
}

pub fn queryCapacity(self: *const Self) usize {
    var total: usize = 0;
    var next = self.first;

    while (next) |chunk| : (next = chunk.next) total += chunk.size;

    return total;
}

fn release(self: *Self, from: ?*Chunk) void {
    var next = from;

    while (next) |chunk| {
        next = chunk.next;

        self.releaseOne(chunk);
    }
}

fn releaseOne(self: *Self, chunk: *Chunk) void {
    if (comptime rt.enabled) if (scrub.release(chunk, bytes(chunk)[header..])) return;

    self.child.rawFree(bytes(chunk), .@"16", @returnAddress());
}

fn bytes(chunk: *Chunk) []u8 {
    return @as([*]u8, @ptrCast(chunk))[0 .. header + chunk.size];
}

fn base(chunk: *Chunk) usize {
    return @intFromPtr(chunk) + header;
}

fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
    const self: *Self = @ptrCast(@alignCast(context));
    var current = self.current;
    var end = self.end;

    if (comptime rt.enabled) if (hooks.freshMode(len)) |guarded| return hooks.fresh(self, header, len, alignment, guarded);

    while (current) |chunk| {
        const start = alignment.forward(base(chunk) + end);

        if (start + len <= base(chunk) + chunk.size) {
            if (comptime rt.enabled) rt.verify(bytes(chunk)[header + start - base(chunk) ..][0..len]);

            self.current = chunk;
            self.end = start + len - base(chunk);

            return @ptrFromInt(start);
        }

        current = chunk.next orelse break;
        end = 0;
    }

    const previous = if (current) |chunk| chunk.size else 0;
    const page_backed = self.child.vtable == std.heap.page_allocator.vtable;
    const step = previous + previous / 2;
    const min_chunk = if (page_backed and self.minimum_chunk != 0) std.heap.pageSize() - header else self.minimum_chunk;
    const raw_size = @max(len + alignment.toByteUnits(), step, min_chunk);

    const size = if (page_backed) blk: {
        const page = std.heap.pageSize();

        if (raw_size > std.math.maxInt(usize) - header - (page - 1)) return null;

        break :blk std.mem.alignForward(usize, header + raw_size, page) - header;
    } else raw_size;

    if (self.minimum_chunk == 0) {
        if (current) |chunk| {
            const start = alignment.forward(base(chunk) + end);
            const required = start - base(chunk) + len;

            if (self.growChunk(chunk, required, size)) return @ptrFromInt(start);
        }
    }

    const memory = self.child.rawAlloc(header + size, .@"16", @returnAddress()) orelse return null;
    const chunk: *Chunk = @ptrCast(@alignCast(memory));

    chunk.* = .{ .next = null, .size = size };

    if (comptime rt.enabled) rt.poison(bytes(chunk)[header..]);
    if (current) |tail| tail.next = chunk else self.first = chunk;

    self.recordChunk(chunk);

    self.current = chunk;

    const start = alignment.forward(base(chunk));

    if (comptime rt.enabled) rt.verify(bytes(chunk)[header + start - base(chunk) ..][0..len]);

    self.end = start + len - base(chunk);

    return @ptrFromInt(start);
}

/// Whether `memory` is the last allocation of the current chunk, which alone can change size.
fn last(self: *const Self, memory: []u8) bool {
    const chunk = self.current orelse return false;

    return @intFromPtr(memory.ptr) + memory.len == base(chunk) + self.end;
}

fn growChunk(self: *Self, chunk: *Chunk, required: usize, target: usize) bool {
    if (comptime rt.enabled) if (guard.contains(chunk)) return false;

    const grown = @max(required, target);

    const capacity = if (grown <= std.math.maxInt(usize) - header and self.child.rawResize(bytes(chunk), .@"16", header + grown, @returnAddress()))
        grown

    else if (grown != required and required <= std.math.maxInt(usize) - header and self.child.rawResize(bytes(chunk), .@"16", header + required, @returnAddress()))
        required
    else
        return false;

    if (comptime rt.enabled) scrub.grow(chunk, header, capacity, if (self.current == chunk) self.end else 0, required);

    chunk.size = capacity;

    self.recordChunk(chunk);

    self.current = chunk;
    self.end = required;

    return true;
}

fn resize(context: *anyopaque, memory: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
    const self: *Self = @ptrCast(@alignCast(context));

    if (!self.last(memory)) return new_len <= memory.len;

    const chunk = self.current.?;
    const start = @intFromPtr(memory.ptr) - base(chunk);
    const required = std.math.add(usize, start, new_len) catch return false;

    if (required <= chunk.size) {
        if (comptime rt.enabled) scrub.resize(bytes(chunk)[header..], self.end, required);

        self.end = required;

        return true;
    }

    return self.growChunk(chunk, required, chunk.size +| chunk.size / 2);
}

fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, return_address: usize) ?[*]u8 {
    return if (resize(context, memory, alignment, new_len, return_address)) memory.ptr else null;
}

fn free(context: *anyopaque, memory: []u8, _: std.mem.Alignment, _: usize) void {
    const self: *Self = @ptrCast(@alignCast(context));

    if (comptime rt.enabled) if (self.last(memory)) rt.poison(memory);
    if (self.last(memory)) self.end -= memory.len;
}

pub const Scope = struct {
    const Allocator = std.mem.Allocator;
    const Alignment = std.mem.Alignment;
    active: Allocator,
    pub fn allocator(self: *Scope) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = Scope.allocate, .resize = Scope.resize, .remap = Scope.remap, .free = Scope.free } };
    }
    fn target(context: *anyopaque) Allocator {
        const self: *const Scope = @ptrCast(@alignCast(context));

        return self.active;
    }
    fn allocate(context: *anyopaque, size: usize, alignment: Alignment, address: usize) ?[*]u8 {
        return target(context).rawAlloc(size, alignment, address);
    }
    fn resize(context: *anyopaque, buffer: []u8, alignment: Alignment, size: usize, address: usize) bool {
        return target(context).rawResize(buffer, alignment, size, address);
    }
    fn remap(context: *anyopaque, buffer: []u8, alignment: Alignment, size: usize, address: usize) ?[*]u8 {
        return target(context).rawRemap(buffer, alignment, size, address);
    }
    fn free(context: *anyopaque, buffer: []u8, alignment: Alignment, address: usize) void {
        target(context).rawFree(buffer, alignment, address);
    }
};
