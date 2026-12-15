const std = @import("std");
pub const CHUNK_SHIFT: u4 = 6;
pub const CHUNK_SIZE: usize = 1 << CHUNK_SHIFT;
pub const MAX_CHUNKS: usize = 16;
pub const MAX_SLOTS: usize = CHUNK_SIZE * MAX_CHUNKS;
pub const READ_BUF_SIZE: usize = 8192;
pub const WRITE_BUF_SIZE: usize = 8192;
pub const INVALID_SLOT: u16 = std.math.maxInt(u16);
pub const SCRATCH_RETAIN_LIMIT: usize = 512 * 1024;
pub const INVALID_LARGE_SLOT: u8 = 0xFF;

pub const Conn = struct {
    slot_idx: u16 = INVALID_SLOT,
    next_free: u16 = INVALID_SLOT,
    active: bool = false,
    closing: bool = false,
    close_after_write: bool = false,
    peer_eof: bool = false,
    write_armed: bool = false,
    large_send_slot: u8 = INVALID_LARGE_SLOT,
    in_flight: u32 = 0,
    os_handle: usize = 0,
    os_aux: usize = 0,
    read_len: usize = 0,
    write_sent: usize = 0,
    write_len: usize = 0,
    scatter_body: ?[]const u8 = null,
    scatter_sent: usize = 0,
    dyn_read: ?[]u8 = null,
    dyn_read_len: usize = 0,
    dyn_read_need: usize = 0,
    dyn_write: ?[]u8 = null,
    dyn_write_len: usize = 0,
    dyn_write_sent: usize = 0,
    read_buf: *[READ_BUF_SIZE]u8 = undefined,
    write_buf: *[WRITE_BUF_SIZE]u8 = undefined,
    pub inline fn hasPendingWrite(self: *const Conn) bool {
        if (self.dyn_write != null and self.dyn_write_sent < self.dyn_write_len) return true;
        if (self.write_len > self.write_sent) return true;
        if (self.scatter_body) |sb| return self.scatter_sent < sb.len;

        return false;
    }
    pub inline fn pendingHeaderSlice(self: *const Conn) []const u8 {
        if (self.dyn_write != null) return &.{};
        if (self.write_sent < self.write_len) return self.write_buf[self.write_sent..self.write_len];

        return &.{};
    }

    pub inline fn pendingScatterSlice(self: *const Conn) []const u8 {
        if (self.dyn_write != null) return &.{};

        if (self.scatter_body) |sb| {
            if (self.scatter_sent < sb.len) return sb[self.scatter_sent..];
        }

        return &.{};
    }

    pub inline fn pendingWriteSlice(self: *const Conn) []const u8 {
        if (self.dyn_write) |dw| {
            if (self.dyn_write_sent < self.dyn_write_len) {
                return dw[self.dyn_write_sent..self.dyn_write_len];
            }
        }

        if (self.write_sent < self.write_len) {
            return self.write_buf[self.write_sent..self.write_len];
        }

        if (self.scatter_body) |sb| {
            if (self.scatter_sent < sb.len) return sb[self.scatter_sent..];
        }

        return &.{};
    }
    pub fn advanceWrite(self: *Conn, allocator: std.mem.Allocator, bytes_written: usize) void {
        var remaining = bytes_written;

        if (self.dyn_write) |dw| {
            const avail = self.dyn_write_len - self.dyn_write_sent;
            const take = @min(remaining, avail);
            self.dyn_write_sent += take;
            remaining -= take;

            if (self.dyn_write_sent >= self.dyn_write_len) {
                allocator.free(dw);

                self.dyn_write = null;
                self.dyn_write_len = 0;
                self.dyn_write_sent = 0;
            }
        }

        if (remaining > 0 and self.write_sent < self.write_len) {
            const avail = self.write_len - self.write_sent;
            const take = @min(remaining, avail);
            self.write_sent += take;
            remaining -= take;

            if (self.write_sent >= self.write_len) {
                self.write_sent = 0;
                self.write_len = 0;
            }
        }

        if (remaining > 0) {
            if (self.scatter_body) |sb| {
                const avail = sb.len - self.scatter_sent;
                const take = @min(remaining, avail);

                self.scatter_sent += take;

                if (self.scatter_sent >= sb.len) {
                    self.scatter_body = null;
                    self.scatter_sent = 0;
                }
            }
        }
    }
    pub fn spillScatterToDyn(self: *Conn, allocator: std.mem.Allocator) bool {
        const sb = self.scatter_body orelse return true;
        const hdr = self.pendingHeaderSlice();
        const body_rem = sb[self.scatter_sent..];
        const total = hdr.len + body_rem.len;

        if (total == 0) {
            self.write_sent = 0;
            self.write_len = 0;
            self.scatter_body = null;
            self.scatter_sent = 0;

            return true;
        }

        const buf = allocator.alloc(u8, total) catch return false;

        if (hdr.len > 0) @memcpy(buf[0..hdr.len], hdr);
        if (body_rem.len > 0) @memcpy(buf[hdr.len..], body_rem);
        if (self.dyn_write) |old| allocator.free(old);

        self.dyn_write = buf;
        self.dyn_write_len = total;
        self.dyn_write_sent = 0;
        self.write_sent = 0;
        self.write_len = 0;
        self.scatter_body = null;
        self.scatter_sent = 0;

        return true;
    }
    pub inline fn prepareReadSlice(self: *Conn) []u8 {
        if (self.dyn_read) |dr| {
            return dr[self.dyn_read_len..self.dyn_read_need];
        }

        return self.read_buf[self.read_len..];
    }

    pub inline fn prepareFixedReadSlice(self: *Conn) []u8 {
        if (self.dyn_read != null) {
            const need = self.dyn_read_need - self.dyn_read_len;

            return self.read_buf[0..@min(need, READ_BUF_SIZE)];
        }

        return self.read_buf[self.read_len..];
    }
    pub fn freeDynamic(self: *Conn, allocator: std.mem.Allocator) void {
        if (self.dyn_read) |dr| {
            allocator.free(dr);

            self.dyn_read = null;
        }

        if (self.dyn_write) |dw| {
            allocator.free(dw);

            self.dyn_write = null;
        }

        self.dyn_read_len = 0;
        self.dyn_read_need = 0;
        self.dyn_write_len = 0;
        self.dyn_write_sent = 0;
        self.scatter_body = null;
        self.scatter_sent = 0;
    }
};

pub const ConnChunk = struct {
    slots: [CHUNK_SIZE]Conn,
    read_slabs: [CHUNK_SIZE][READ_BUF_SIZE]u8,
    write_slabs: [CHUNK_SIZE][WRITE_BUF_SIZE]u8,
};

pub const WorkerScratch = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    pub fn init(gpa: std.mem.Allocator) WorkerScratch {
        return .{
            .gpa = gpa,
            .arena = std.heap.ArenaAllocator.init(gpa),
        };
    }

    pub fn deinit(self: *WorkerScratch) void {
        self.arena.deinit();
    }

    pub inline fn allocator(self: *WorkerScratch) std.mem.Allocator {
        return self.arena.allocator();
    }

    pub inline fn resetRequest(self: *WorkerScratch) void {
        _ = self.arena.reset(.{ .retain_with_limit = SCRATCH_RETAIN_LIMIT });
    }
};

pub const ChunkAllocHook = *const fn (ctx: ?*anyopaque, chunk_idx: usize, chunk: *ConnChunk) anyerror!void;

pub const ChunkedConnPool = struct {
    allocator: std.mem.Allocator,
    chunks: [MAX_CHUNKS]?*ConnChunk = @splat(null),
    chunk_count: usize = 0,
    free_head: u16 = INVALID_SLOT,
    on_chunk_alloc: ?ChunkAllocHook = null,
    on_chunk_ctx: ?*anyopaque = null,
    pub fn init(allocator: std.mem.Allocator) !ChunkedConnPool {
        var pool = ChunkedConnPool{ .allocator = allocator };

        try pool.grow();

        return pool;
    }
    pub fn initWithHook(
        allocator: std.mem.Allocator,
        ctx: ?*anyopaque,
        hook: ChunkAllocHook,
    ) !ChunkedConnPool {
        var pool = ChunkedConnPool{
            .allocator = allocator,
            .on_chunk_ctx = ctx,
            .on_chunk_alloc = hook,
        };

        try pool.grow();

        return pool;
    }

    pub fn deinit(self: *ChunkedConnPool) void {
        for (self.chunks[0..self.chunk_count]) |maybe_chunk| {
            if (maybe_chunk) |chunk| {
                for (&chunk.slots) |*slot| {
                    slot.freeDynamic(self.allocator);
                }

                self.allocator.destroy(chunk);
            }
        }
    }

    pub fn grow(self: *ChunkedConnPool) !void {
        if (self.chunk_count >= MAX_CHUNKS) return error.OutOfSlots;

        const chunk_idx = self.chunk_count;
        const chunk = try self.allocator.create(ConnChunk);

        errdefer self.allocator.destroy(chunk);

        if (self.on_chunk_alloc) |hook| {
            try hook(self.on_chunk_ctx, chunk_idx, chunk);
        }

        const base: u16 = @intCast(chunk_idx << CHUNK_SHIFT);

        for (&chunk.slots, 0..) |*slot, i| {
            slot.* = .{
                .slot_idx = base + @as(u16, @intCast(i)),
                .next_free = if (i + 1 < CHUNK_SIZE) base + @as(u16, @intCast(i + 1)) else self.free_head,
                .read_buf = &chunk.read_slabs[i],
                .write_buf = &chunk.write_slabs[i],
            };
        }

        self.chunks[chunk_idx] = chunk;
        self.chunk_count += 1;
        self.free_head = base;
    }

    pub inline fn get(self: *ChunkedConnPool, idx: u16) ?*Conn {
        if (idx == INVALID_SLOT) return null;

        const chunk_idx: usize = idx >> CHUNK_SHIFT;

        if (chunk_idx >= self.chunk_count) return null;

        const chunk = self.chunks[chunk_idx] orelse return null;

        return &chunk.slots[idx & (CHUNK_SIZE - 1)];
    }

    pub fn alloc(self: *ChunkedConnPool) ?*Conn {
        if (self.free_head == INVALID_SLOT) {
            self.grow() catch return null;
        }

        const idx = self.free_head;
        const slot = self.get(idx).?;
        const read_ptr = slot.read_buf;
        const write_ptr = slot.write_buf;
        self.free_head = slot.next_free;

        slot.* = .{
            .slot_idx = idx,
            .next_free = INVALID_SLOT,
            .active = true,
            .read_buf = read_ptr,
            .write_buf = write_ptr,
        };

        return slot;
    }

    pub fn release(self: *ChunkedConnPool, slot: *Conn) void {
        if (!slot.active) return;

        slot.freeDynamic(self.allocator);

        slot.active = false;
        slot.closing = false;
        slot.close_after_write = false;
        slot.peer_eof = false;
        slot.write_armed = false;
        slot.large_send_slot = INVALID_LARGE_SLOT;
        slot.in_flight = 0;
        slot.os_handle = 0;
        slot.os_aux = 0;
        slot.read_len = 0;
        slot.write_sent = 0;
        slot.write_len = 0;
        slot.next_free = self.free_head;
        self.free_head = slot.slot_idx;
    }
};

pub const LimitedAllocator = struct {
    child: std.mem.Allocator,
    limit: usize,
    used: usize = 0,
    pub fn init(child: std.mem.Allocator, limit: usize) LimitedAllocator {
        return .{
            .child = child,
            .limit = limit,
        };
    }

    pub fn allocator(self: *LimitedAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &vtable,
        };
    }

    const vtable: std.mem.Allocator.VTable = .{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *LimitedAllocator = @ptrCast(@alignCast(ctx));

        if (len > self.limit -| self.used) return null;

        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;

        self.used += len;

        return ptr;
    }
    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *LimitedAllocator = @ptrCast(@alignCast(ctx));

        if (new_len > memory.len) {
            const delta = new_len - memory.len;

            if (delta > self.limit -| self.used) return false;
            if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;

            self.used += delta;

            return true;
        }

        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;

        self.used -|= memory.len - new_len;

        return true;
    }
    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *LimitedAllocator = @ptrCast(@alignCast(ctx));

        if (new_len > memory.len) {
            const delta = new_len - memory.len;

            if (delta > self.limit -| self.used) return null;

            const ptr = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;

            self.used += delta;

            return ptr;
        }

        const ptr = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;

        self.used -|= memory.len - new_len;

        return ptr;
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *LimitedAllocator = @ptrCast(@alignCast(ctx));

        self.child.rawFree(memory, alignment, ret_addr);

        self.used -|= memory.len;
    }
};
