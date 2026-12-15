const std = @import("std");

pub const CHUNK_SHIFT: u4 = 6; // 64 slots per block
pub const CHUNK_SIZE: usize = 1 << CHUNK_SHIFT;
pub const MAX_CHUNKS: usize = 16; // up to 1024 slots per worker
pub const MAX_SLOTS: usize = CHUNK_SIZE * MAX_CHUNKS;
pub const READ_BUF_SIZE: usize = 8192;
pub const WRITE_BUF_SIZE: usize = 8192;
pub const MAX_BODY_SIZE: usize = 262144;
pub const INVALID_SLOT: u16 = std.math.maxInt(u16);
pub const SCRATCH_RETAIN_LIMIT: usize = 512 * 1024;

pub const large_128k: []const u8 = blk: {
    @setEvalBranchQuota(20000);

    var buf: [131072]u8 = undefined;
    const chunk = "0123456789abcdef";

    for (0..8192) |i| @memcpy(buf[i * 16 ..][0..16], chunk);

    const final = buf;

    break :blk &final;
};

pub const categories = [_][]const u8{ "compute", "storage", "network", "gateway" };

pub const EchoPayload = struct {
    count: i32,
    message: []const u8,
};

pub const OrderItem = struct {
    active: bool,
    category: []const u8,
    id: u64,
    price_cents: u64,
    qty: u64,
    sku: []const u8,
    title: []const u8,
};

pub const BizListResponse = struct {
    items: []const OrderItem,
    page: u64,
    total: u64,
};

pub const BizSubmitInput = struct {
    customer_id: []const u8,
    items: []const OrderItem,
    note: []const u8,
    order_id: []const u8,
};

pub const BizSubmitOutput = struct {
    customer_id: []const u8,
    item_count: u64,
    items: []const OrderItem,
    order_id: []const u8,
    status: []const u8,
    total_cents: u64,
};

pub const LargeGetOutput = struct {
    bytes: u64,
    data: []const u8,
};

pub const LargePostInput = struct {
    data: []const u8,
    id: u64,
};

pub const LargePostOutput = struct {
    bytes: u64,
    data: []const u8,
    id: u64,
};

pub const RESP_PLAINTEXT =
    "HTTP/1.1 200 OK\r\n" ++
    "content-type: application/json\r\n" ++
    "content-length: 15\r\n" ++
    "\r\n" ++
    "\"Hello, World!\"";

pub const RESP_PLAINTEXT_CLOSE =
    "HTTP/1.1 200 OK\r\n" ++
    "connection: close\r\n" ++
    "content-type: application/json\r\n" ++
    "content-length: 15\r\n" ++
    "\r\n" ++
    "\"Hello, World!\"";

pub const RESP_JSON =
    "HTTP/1.1 200 OK\r\n" ++
    "content-type: application/json\r\n" ++
    "content-length: 27\r\n" ++
    "\r\n" ++
    "{\"message\":\"Hello, World!\"}";

pub const RESP_JSON_CLOSE =
    "HTTP/1.1 200 OK\r\n" ++
    "connection: close\r\n" ++
    "content-type: application/json\r\n" ++
    "content-length: 27\r\n" ++
    "\r\n" ++
    "{\"message\":\"Hello, World!\"}";

pub const RESP_NOT_FOUND =
    "HTTP/1.1 404 Not Found\r\n" ++
    "content-length: 9\r\n" ++
    "\r\n" ++
    "Not Found";

pub const RESP_BAD_REQUEST =
    "HTTP/1.1 400 Bad Request\r\n" ++
    "connection: close\r\n" ++
    "content-type: application/json\r\n" ++
    "content-length: 16\r\n" ++
    "\r\n" ++
    "{\"error\":\"json\"}";

pub const SlabIndex = struct {
    read_ptr: *[READ_BUF_SIZE]u8 = undefined,
    write_ptr: *[WRITE_BUF_SIZE]u8 = undefined,
};

pub const Conn = struct {
    slot_idx: u16 = INVALID_SLOT,
    next_free: u16 = INVALID_SLOT,
    active: bool = false,
    closing: bool = false,
    close_after_write: bool = false,
    peer_eof: bool = false,
    write_armed: bool = false,
    send_in_flight: bool = false,
    in_flight: u32 = 0,
    os_handle: usize = 0,
    os_aux: usize = 0,
    read_len: usize = 0,
    write_sent: usize = 0,
    write_len: usize = 0,
    dyn_read: ?[]u8 = null,
    dyn_read_len: usize = 0,
    dyn_read_need: usize = 0,
    dyn_write: ?[]u8 = null,
    dyn_write_len: usize = 0,
    dyn_write_sent: usize = 0,
    read_buf: *[READ_BUF_SIZE]u8 = undefined,
    write_buf: *[WRITE_BUF_SIZE]u8 = undefined,
    backend_tag: usize = 0,
    pub inline fn hasPendingWrite(self: *const Conn) bool {
        return (self.write_len > self.write_sent) or (self.dyn_write != null and self.dyn_write_sent < self.dyn_write_len);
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

        return &.{};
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

    pub inline fn resetRequest(self: *WorkerScratch) void {
        _ = self.arena.reset(.{ .retain_with_limit = SCRATCH_RETAIN_LIMIT });
    }
};

pub const ChunkedConnPool = struct {
    allocator: std.mem.Allocator,
    chunks: [MAX_CHUNKS]?*ConnChunk = @splat(null),
    chunk_count: usize = 0,
    free_head: u16 = INVALID_SLOT,
    on_chunk_alloc: ?*const fn (ctx: ?*anyopaque, chunk_idx: usize, chunk: *ConnChunk) anyerror!void = null,
    on_chunk_ctx: ?*anyopaque = null,
    pub fn init(allocator: std.mem.Allocator) !ChunkedConnPool {
        var pool = ChunkedConnPool{ .allocator = allocator };

        try pool.grow();

        return pool;
    }
    pub fn initWithHook(
        allocator: std.mem.Allocator,
        ctx: ?*anyopaque,
        hook: *const fn (ctx: ?*anyopaque, chunk_idx: usize, chunk: *ConnChunk) anyerror!void,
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
                    if (slot.dyn_read) |dr| {
                        self.allocator.free(dr);

                        slot.dyn_read = null;
                    }

                    if (slot.dyn_write) |dw| {
                        self.allocator.free(dw);

                        slot.dyn_write = null;
                    }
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

        if (slot.dyn_read) |dr| {
            self.allocator.free(dr);

            slot.dyn_read = null;
        }

        if (slot.dyn_write) |dw| {
            self.allocator.free(dw);

            slot.dyn_write = null;
        }

        slot.active = false;
        slot.closing = false;
        slot.close_after_write = false;
        slot.peer_eof = false;
        slot.write_armed = false;
        slot.send_in_flight = false;
        slot.in_flight = 0;
        slot.os_handle = 0;
        slot.os_aux = 0;
        slot.read_len = 0;
        slot.write_sent = 0;
        slot.write_len = 0;
        slot.dyn_read_len = 0;
        slot.dyn_read_need = 0;
        slot.dyn_write_len = 0;
        slot.dyn_write_sent = 0;
        slot.next_free = self.free_head;
        self.free_head = slot.slot_idx;
    }
};

pub const ReadAction = enum {
    need_more_read,
    send_ready,
    close_now,
};

pub const WriteAction = enum {
    continue_write,
    send_ready,
    need_read,
    close_now,
};

pub fn commitRead(pool_alloc: std.mem.Allocator, conn: *Conn, n: usize, scratch: *WorkerScratch) ReadAction {
    if (n == 0) {
        conn.peer_eof = true;

        if (conn.hasPendingWrite()) return .send_ready;

        return .close_now;
    }

    if (conn.dyn_read != null) {
        conn.dyn_read_len += n;

        if (conn.dyn_read_len >= conn.dyn_read_need) {
            if (!processDynamicRequest(pool_alloc, conn, scratch)) {
                return if (conn.hasPendingWrite()) .send_ready else .close_now;
            }

            if (conn.dyn_read == null and conn.read_len > 0 and !conn.close_after_write) {
                if (!processRequests(pool_alloc, conn, scratch)) {
                    return if (conn.hasPendingWrite()) .send_ready else .close_now;
                }
            }
        }
    } else {
        conn.read_len += n;

        if (!processRequests(pool_alloc, conn, scratch)) {
            return if (conn.hasPendingWrite()) .send_ready else .close_now;
        }
    }

    if (conn.hasPendingWrite()) return .send_ready;
    if (conn.close_after_write or conn.peer_eof) return .close_now;
    if (conn.dyn_read == null and conn.read_len >= conn.read_buf.len) return .close_now;

    return .need_more_read;
}

pub fn commitFixedBufRead(pool_alloc: std.mem.Allocator, conn: *Conn, n: usize, scratch: *WorkerScratch) ReadAction {
    if (n == 0) {
        conn.peer_eof = true;

        if (conn.hasPendingWrite()) return .send_ready;

        return .close_now;
    }

    if (conn.dyn_read) |dr| {
        const avail = conn.dyn_read_need - conn.dyn_read_len;
        const take = @min(n, avail);

        @memcpy(dr[conn.dyn_read_len .. conn.dyn_read_len + take], conn.read_buf[0..take]);

        conn.dyn_read_len += take;

        if (n > take) {
            const rem = n - take;

            std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[take..n]);

            conn.read_len = rem;
        }

        if (conn.dyn_read_len >= conn.dyn_read_need) {
            if (!processDynamicRequest(pool_alloc, conn, scratch)) {
                return if (conn.hasPendingWrite()) .send_ready else .close_now;
            }

            if (conn.dyn_read == null and conn.read_len > 0 and !conn.close_after_write) {
                if (!processRequests(pool_alloc, conn, scratch)) {
                    return if (conn.hasPendingWrite()) .send_ready else .close_now;
                }
            }
        }

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write or conn.peer_eof) return .close_now;

        return .need_more_read;
    }

    return commitRead(pool_alloc, conn, n, scratch);
}

pub fn commitWrite(pool_alloc: std.mem.Allocator, conn: *Conn, n: usize, scratch: *WorkerScratch) WriteAction {
    if (n == 0) return .close_now;

    if (conn.dyn_write) |dw| {
        conn.dyn_write_sent += n;

        if (conn.dyn_write_sent < conn.dyn_write_len) {
            return .continue_write;
        }

        pool_alloc.free(dw);

        conn.dyn_write = null;
        conn.dyn_write_len = 0;
        conn.dyn_write_sent = 0;
    } else if (conn.write_sent < conn.write_len) {
        conn.write_sent += n;

        if (conn.write_sent < conn.write_len) {
            return .continue_write;
        }

        conn.write_sent = 0;
        conn.write_len = 0;
    }

    if (conn.close_after_write or conn.peer_eof) return .close_now;

    if (conn.dyn_read == null and conn.read_len > 0) {
        _ = processRequests(pool_alloc, conn, scratch);

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write) return .close_now;
    }

    if (conn.dyn_read != null and conn.dyn_read_len >= conn.dyn_read_need) {
        _ = processDynamicRequest(pool_alloc, conn, scratch);

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write) return .close_now;
    }

    return .need_read;
}

fn queueBytes(pool_alloc: std.mem.Allocator, conn: *Conn, data: []const u8) bool {
    if (conn.dyn_write == null and conn.write_sent == 0 and conn.write_len + data.len <= conn.write_buf.len) {
        @memcpy(conn.write_buf[conn.write_len .. conn.write_len + data.len], data);

        conn.write_len += data.len;

        return true;
    }

    if (conn.dyn_write) |dw| {
        const new_len = conn.dyn_write_len + data.len;

        if (new_len <= dw.len) {
            @memcpy(dw[conn.dyn_write_len..new_len], data);

            conn.dyn_write_len = new_len;

            return true;
        }

        const grown = pool_alloc.alloc(u8, @max(new_len, dw.len * 2)) catch return false;

        @memcpy(grown[0..conn.dyn_write_len], dw[0..conn.dyn_write_len]);
        @memcpy(grown[conn.dyn_write_len..new_len], data);
        pool_alloc.free(dw);

        conn.dyn_write = grown;
        conn.dyn_write_len = new_len;

        return true;
    }

    const prefix_len = if (conn.write_len > conn.write_sent) conn.write_len - conn.write_sent else 0;
    const total = prefix_len + data.len;
    const out = pool_alloc.alloc(u8, total) catch return false;

    if (prefix_len > 0) {
        @memcpy(out[0..prefix_len], conn.write_buf[conn.write_sent..conn.write_len]);
    }

    @memcpy(out[prefix_len..total], data);

    conn.write_sent = 0;
    conn.write_len = 0;
    conn.dyn_write = out;
    conn.dyn_write_len = total;
    conn.dyn_write_sent = 0;

    return true;
}

fn queueDynResponse(pool_alloc: std.mem.Allocator, conn: *Conn, keep_alive: bool, body: []const u8) bool {
    const ka_hdr = if (keep_alive) "" else "connection: close\r\n";
    var hdr_buf: [128]u8 = undefined;
    var hw: std.Io.Writer = .fixed(&hdr_buf);

    hw.print(
        "HTTP/1.1 200 OK\r\n{s}content-type: application/json\r\ncontent-length: {d}\r\n\r\n",
        .{ ka_hdr, body.len },
    ) catch return false;

    const hdr = hw.buffered();
    const total = hdr.len + body.len;

    if (conn.dyn_write == null and conn.write_sent == 0 and conn.write_len + total <= conn.write_buf.len) {
        @memcpy(conn.write_buf[conn.write_len .. conn.write_len + hdr.len], hdr);
        @memcpy(conn.write_buf[conn.write_len + hdr.len .. conn.write_len + total], body);

        conn.write_len += total;

        return true;
    }

    if (conn.dyn_write) |dw| {
        const new_len = conn.dyn_write_len + total;

        if (new_len <= dw.len) {
            @memcpy(dw[conn.dyn_write_len .. conn.dyn_write_len + hdr.len], hdr);
            @memcpy(dw[conn.dyn_write_len + hdr.len .. new_len], body);

            conn.dyn_write_len = new_len;

            return true;
        }

        const grown = pool_alloc.alloc(u8, @max(new_len, dw.len * 2)) catch return false;

        @memcpy(grown[0..conn.dyn_write_len], dw[0..conn.dyn_write_len]);
        @memcpy(grown[conn.dyn_write_len .. conn.dyn_write_len + hdr.len], hdr);
        @memcpy(grown[conn.dyn_write_len + hdr.len .. new_len], body);
        pool_alloc.free(dw);

        conn.dyn_write = grown;
        conn.dyn_write_len = new_len;

        return true;
    }

    const prefix_len = if (conn.write_len > conn.write_sent) conn.write_len - conn.write_sent else 0;
    const alloc_total = prefix_len + total;
    const out = pool_alloc.alloc(u8, alloc_total) catch return false;

    if (prefix_len > 0) {
        @memcpy(out[0..prefix_len], conn.write_buf[conn.write_sent..conn.write_len]);
    }

    @memcpy(out[prefix_len .. prefix_len + hdr.len], hdr);
    @memcpy(out[prefix_len + hdr.len .. alloc_total], body);

    conn.write_sent = 0;
    conn.write_len = 0;
    conn.dyn_write = out;
    conn.dyn_write_len = alloc_total;
    conn.dyn_write_sent = 0;

    return true;
}

fn processDynamicRequest(pool_alloc: std.mem.Allocator, conn: *Conn, scratch: *WorkerScratch) bool {
    const full = conn.dyn_read orelse return true;
    const need = conn.dyn_read_need;
    conn.dyn_read = null;
    conn.dyn_read_len = 0;
    conn.dyn_read_need = 0;

    defer pool_alloc.free(full);

    return dispatchBuffer(pool_alloc, conn, full[0..need], scratch);
}

fn processRequests(pool_alloc: std.mem.Allocator, conn: *Conn, scratch: *WorkerScratch) bool {
    var offset: usize = 0;

    while (offset < conn.read_len) {
        const buf = conn.read_buf[offset..conn.read_len];
        const hdr_end_rel = std.mem.indexOf(u8, buf, "\r\n\r\n") orelse break;
        const hdr_end = hdr_end_rel + 4;
        const head = buf[0..hdr_end_rel];

        const content_length = parseContentLength(head) catch {
            _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
            conn.close_after_write = true;

            return false;
        };

        const total_req_len = hdr_end + content_length;

        if (total_req_len > MAX_BODY_SIZE + 8192) {
            _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
            conn.close_after_write = true;

            return false;
        }

        if (total_req_len > conn.read_buf.len) {
            const dyn = pool_alloc.alloc(u8, total_req_len) catch {
                conn.close_after_write = true;

                return false;
            };

            const have = @min(buf.len, total_req_len);

            @memcpy(dyn[0..have], buf[0..have]);

            conn.dyn_read = dyn;
            conn.dyn_read_len = have;
            conn.dyn_read_need = total_req_len;
            const leftover = buf.len - have;

            if (leftover > 0) {
                std.mem.copyForwards(u8, conn.read_buf[0..leftover], buf[have..]);
            }

            conn.read_len = leftover;

            if (conn.dyn_read_len >= conn.dyn_read_need) {
                return processDynamicRequest(pool_alloc, conn, scratch);
            }

            return true;
        }

        if (buf.len < total_req_len) break;

        offset += total_req_len;

        if (!dispatchBuffer(pool_alloc, conn, buf[0..total_req_len], scratch)) return false;
        if (conn.close_after_write) break;
    }

    if (offset > 0) {
        const rem = conn.read_len - offset;

        if (rem > 0) {
            std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[offset..conn.read_len]);
        }

        conn.read_len = rem;
    }

    return true;
}

pub fn parseContentLength(head: []const u8) !usize {
    const line_end = std.mem.indexOf(u8, head, "\r\n") orelse return 0;
    var lines = std.mem.splitSequence(u8, head[line_end + 2 ..], "\r\n");

    while (lines.next()) |hdr| {
        if (hdr.len == 0) break;

        const colon = std.mem.indexOfScalar(u8, hdr, ':') orelse continue;

        if (std.ascii.eqlIgnoreCase(hdr[0..colon], "content-length")) {
            const val = std.mem.trim(u8, hdr[colon + 1 ..], " \t");

            return try std.fmt.parseInt(usize, val, 10);
        }
    }

    return 0;
}

pub fn dispatchBuffer(
    pool_alloc: std.mem.Allocator,
    conn: *Conn,
    req_bytes: []const u8,
    scratch: *WorkerScratch,
) bool {
    const hdr_end_rel = std.mem.indexOf(u8, req_bytes, "\r\n\r\n") orelse {
        conn.close_after_write = true;

        return false;
    };

    const hdr_end = hdr_end_rel + 4;
    const head = req_bytes[0..hdr_end_rel];
    const body = req_bytes[hdr_end..];
    const line_end = std.mem.indexOf(u8, head, "\r\n") orelse head.len;
    const req_line = head[0..line_end];

    const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse {
        _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
        conn.close_after_write = true;

        return false;
    };

    const method = req_line[0..sp1];
    const rest_line = req_line[sp1 + 1 ..];

    const sp2 = std.mem.indexOfScalar(u8, rest_line, ' ') orelse {
        _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
        conn.close_after_write = true;

        return false;
    };

    const target = rest_line[0..sp2];
    const version = rest_line[sp2 + 1 ..];
    var keep_alive = std.mem.eql(u8, version, "HTTP/1.1");

    if (line_end < head.len) {
        var lines = std.mem.splitSequence(u8, head[line_end + 2 ..], "\r\n");

        while (lines.next()) |hdr| {
            if (hdr.len == 0) break;

            const colon = std.mem.indexOfScalar(u8, hdr, ':') orelse continue;

            if (std.ascii.eqlIgnoreCase(hdr[0..colon], "connection")) {
                const val = std.mem.trim(u8, hdr[colon + 1 ..], " \t");
                keep_alive = !std.ascii.eqlIgnoreCase(val, "close");
            }
        }
    }

    if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, target, "/plaintext")) {
        const resp = if (keep_alive) RESP_PLAINTEXT else RESP_PLAINTEXT_CLOSE;

        if (!queueBytes(pool_alloc, conn, resp)) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, target, "/json")) {
        const resp = if (keep_alive) RESP_JSON else RESP_JSON_CLOSE;

        if (!queueBytes(pool_alloc, conn, resp)) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, target, "/echo")) {
        var fba_buf: [2048]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&fba_buf);

        const parsed = std.json.parseFromSliceLeaky(EchoPayload, fba.allocator(), body, .{ .ignore_unknown_fields = true }) catch {
            _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
            conn.close_after_write = true;

            return false;
        };

        var json_buf: [2048]u8 = undefined;
        var jw: std.Io.Writer = .fixed(&json_buf);

        std.json.Stringify.value(parsed, .{}, &jw) catch {
            conn.close_after_write = true;

            return false;
        };

        if (!queueDynResponse(pool_alloc, conn, keep_alive, jw.buffered())) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, target, "/biz/list")) {
        var items: [32]OrderItem = undefined;

        for (&items, 0..) |*slot, idx| {
            const id: u64 = idx + 1;

            slot.* = .{
                .active = (idx % 2) == 0,
                .category = categories[idx % 4],
                .id = id,
                .price_cents = 1000 + id * 125,
                .qty = (idx % 4) + 1,
                .sku = "SKU-BENCH-ITEM-0001",
                .title = "High-performance zray Gateway cloud compute instance unit",
            };
        }

        var json_buf: [7680]u8 = undefined;
        var jw: std.Io.Writer = .fixed(&json_buf);

        std.json.Stringify.value(BizListResponse{
            .items = &items,
            .page = 1,
            .total = 32,
        }, .{}, &jw) catch {
            conn.close_after_write = true;

            return false;
        };

        if (!queueDynResponse(pool_alloc, conn, keep_alive, jw.buffered())) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, target, "/biz/submit")) {
        var fba_buf: [16384]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&fba_buf);

        const parsed = std.json.parseFromSliceLeaky(BizSubmitInput, fba.allocator(), body, .{ .ignore_unknown_fields = true }) catch {
            _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
            conn.close_after_write = true;

            return false;
        };

        var total_cents: u64 = 0;

        for (parsed.items) |it| {
            total_cents += it.price_cents * it.qty;
        }

        var json_buf: [7680]u8 = undefined;
        var jw: std.Io.Writer = .fixed(&json_buf);

        std.json.Stringify.value(BizSubmitOutput{
            .customer_id = parsed.customer_id,
            .item_count = parsed.items.len,
            .items = parsed.items,
            .order_id = parsed.order_id,
            .status = "accepted",
            .total_cents = total_cents,
        }, .{}, &jw) catch {
            conn.close_after_write = true;

            return false;
        };

        if (!queueDynResponse(pool_alloc, conn, keep_alive, jw.buffered())) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, target, "/large")) {
        defer scratch.resetRequest();

        const json_out = std.json.Stringify.valueAlloc(scratch.arena.allocator(), LargeGetOutput{
            .bytes = large_128k.len,
            .data = large_128k,
        }, .{}) catch {
            conn.close_after_write = true;

            return false;
        };

        if (!queueDynResponse(pool_alloc, conn, keep_alive, json_out)) {
            conn.close_after_write = true;

            return false;
        }
    } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, target, "/large")) {
        defer scratch.resetRequest();

        const alloc = scratch.arena.allocator();

        const parsed = std.json.parseFromSliceLeaky(LargePostInput, alloc, body, .{ .ignore_unknown_fields = true }) catch {
            _ = queueBytes(pool_alloc, conn, RESP_BAD_REQUEST);
            conn.close_after_write = true;

            return false;
        };

        const json_out = std.json.Stringify.valueAlloc(alloc, LargePostOutput{
            .bytes = parsed.data.len,
            .data = parsed.data,
            .id = parsed.id,
        }, .{}) catch {
            conn.close_after_write = true;

            return false;
        };

        if (!queueDynResponse(pool_alloc, conn, keep_alive, json_out)) {
            conn.close_after_write = true;

            return false;
        }
    } else {
        if (!queueBytes(pool_alloc, conn, RESP_NOT_FOUND)) {
            conn.close_after_write = true;

            return false;
        }
    }

    if (!keep_alive) conn.close_after_write = true;

    return true;
}

fn drainWritesForTest(alloc: std.mem.Allocator, conn: *Conn, scratch: *WorkerScratch, out: *std.ArrayList(u8)) !WriteAction {
    while (conn.hasPendingWrite()) {
        const s = conn.pendingWriteSlice();

        try out.appendSlice(alloc, s);

        const wact = commitWrite(alloc, conn, s.len, scratch);

        if (wact == .need_read or wact == .close_now) return wact;
    }

    return .need_read;
}

test "http_core 7 routes, 16x pipeline, and fragmented 64KB body" {
    const alloc = std.testing.allocator;
    var pool = try ChunkedConnPool.init(alloc);

    defer pool.deinit();

    var scratch = WorkerScratch.init(alloc);

    defer scratch.deinit();

    // 1. 16x pipelined GET /plaintext
    {
        const conn = pool.alloc().?;

        defer pool.release(conn);

        const single = "GET /plaintext HTTP/1.1\r\nHost: localhost\r\n\r\n";
        const dst = conn.prepareReadSlice();
        var pos: usize = 0;

        for (0..16) |_| {
            @memcpy(dst[pos .. pos + single.len], single);

            pos += single.len;
        }

        try std.testing.expectEqual(ReadAction.send_ready, commitRead(alloc, conn, pos, &scratch));

        var out: std.ArrayList(u8) = .empty;

        defer out.deinit(alloc);

        _ = try drainWritesForTest(alloc, conn, &scratch, &out);

        try std.testing.expectEqual(@as(usize, 16 * RESP_PLAINTEXT.len), out.items.len);
        try std.testing.expectEqualStrings(RESP_PLAINTEXT, out.items[0..RESP_PLAINTEXT.len]);
    }

    // 2. GET /biz/list & GET /large + Connection: close
    {
        const conn = pool.alloc().?;

        defer pool.release(conn);

        const req = "GET /biz/list HTTP/1.1\r\nHost: localhost\r\n\r\n" ++
            "GET /large HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n";

        const dst = conn.prepareReadSlice();

        @memcpy(dst[0..req.len], req);

        try std.testing.expectEqual(ReadAction.send_ready, commitRead(alloc, conn, req.len, &scratch));

        var out: std.ArrayList(u8) = .empty;

        defer out.deinit(alloc);

        const wact = try drainWritesForTest(alloc, conn, &scratch, &out);

        try std.testing.expectEqual(WriteAction.close_now, wact);
        try std.testing.expect(std.mem.indexOf(u8, out.items, "\"total\":32") != null);
        try std.testing.expect(std.mem.indexOf(u8, out.items, "\"bytes\":131072") != null);
    }

    // 3. Fragmented 64KB POST /large using commitFixedBufRead (RIO/IOCP simulation)
    {
        const conn = pool.alloc().?;

        defer pool.release(conn);

        var payload_arena = std.heap.ArenaAllocator.init(alloc);

        defer payload_arena.deinit();

        const body = try std.json.Stringify.valueAlloc(payload_arena.allocator(), LargePostInput{
            .data = large_128k[0..65536],
            .id = 42,
        }, .{});

        const hdr = try std.fmt.allocPrint(
            payload_arena.allocator(),
            "POST /large HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {d}\r\n\r\n",
            .{body.len},
        );

        const full = try std.mem.concat(payload_arena.allocator(), u8, &.{ hdr, body });
        var sent: usize = 0;
        var last_act: ReadAction = .need_more_read;

        while (sent < full.len) {
            const win = conn.prepareFixedReadSlice();
            const take = @min(win.len, @min(full.len - sent, 1024));

            @memcpy(win[0..take], full[sent .. sent + take]);

            sent += take;
            last_act = commitFixedBufRead(alloc, conn, take, &scratch);
        }

        try std.testing.expectEqual(ReadAction.send_ready, last_act);

        var out: std.ArrayList(u8) = .empty;

        defer out.deinit(alloc);

        while (conn.hasPendingWrite()) {
            const chunk = conn.pendingWriteSlice();
            const n = @min(chunk.len, 4096);

            try out.appendSlice(alloc, chunk[0..n]);

            const wact = commitWrite(alloc, conn, n, &scratch);

            if (wact == .need_read) break;
        }

        try std.testing.expect(std.mem.indexOf(u8, out.items, "\"bytes\":65536") != null);
        try std.testing.expect(std.mem.indexOf(u8, out.items, "\"id\":42") != null);
    }
    // 4. 404 & 400
    {
        const conn = pool.alloc().?;

        defer pool.release(conn);

        const req404 = "GET /missing HTTP/1.1\r\nHost: localhost\r\n\r\n";

        @memcpy(conn.prepareReadSlice()[0..req404.len], req404);

        try std.testing.expectEqual(ReadAction.send_ready, commitRead(alloc, conn, req404.len, &scratch));
        try std.testing.expectEqualStrings(RESP_NOT_FOUND, conn.pendingWriteSlice());
    }

    {
        const conn = pool.alloc().?;

        defer pool.release(conn);

        const bad = "POST /echo HTTP/1.1\r\nContent-Length: 4\r\n\r\n{bad";

        @memcpy(conn.prepareReadSlice()[0..bad.len], bad);

        try std.testing.expectEqual(ReadAction.send_ready, commitRead(alloc, conn, bad.len, &scratch));
        try std.testing.expectEqualStrings(RESP_BAD_REQUEST, conn.pendingWriteSlice());
    }
}
