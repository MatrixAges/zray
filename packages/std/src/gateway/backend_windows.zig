const std = @import("std");
const windows = std.os.windows;
const types = @import("types.zig");
const pool = @import("pool.zig");
const HANDLE = windows.HANDLE;
const DWORD = windows.DWORD;
const BOOL = windows.BOOL;
const GUID = windows.GUID;
const SOCKET = usize;
const INVALID_SOCKET: SOCKET = ~@as(usize, 0);
const AF_INET: i32 = 2;
const AF_INET6: i32 = 23;
const SOCK_STREAM: i32 = 1;
const IPPROTO_TCP: i32 = 6;
const SOL_SOCKET: i32 = 0xffff;
const SO_REUSEADDR: i32 = 0x0004;
const TCP_NODELAY: i32 = 0x0001;
const WSA_FLAG_OVERLAPPED: u32 = 0x01;
const WSA_FLAG_REGISTERED_IO: u32 = 0x100;
const SIO_GET_MULTIPLE_EXTENSION_FUNCTION_POINTER: u32 = 0xC8000024;
const WSA_IO_PENDING: i32 = 997;
const LARGE_SLAB_COUNT: usize = 8;
const LARGE_SLAB_SIZE: usize = 139264;

const WSAID_MULTIPLE_RIO: GUID = .{
    .Data1 = 0x8509e081,
    .Data2 = 0x96dd,
    .Data3 = 0x4005,
    .Data4 = .{ 0xb1, 0x65, 0x9e, 0x2e, 0xe8, 0xc7, 0x9e, 0x3f },
};

const SOCKADDR_IN = extern struct {
    sin_family: i16,
    sin_port: u16,
    sin_addr: u32,
    sin_zero: [8]u8 = @splat(0),
};

const SOCKADDR_IN6 = extern struct {
    sin6_family: i16,
    sin6_port: u16,
    sin6_flowinfo: u32 = 0,
    sin6_addr: [16]u8,
    sin6_scope_id: u32 = 0,
};

const WSABUF = extern struct {
    len: u32,
    buf: [*]u8,
};

const OVERLAPPED = extern struct {
    Internal: usize = 0,
    InternalHigh: usize = 0,
    Offset: u32 = 0,
    OffsetHigh: u32 = 0,
    hEvent: ?HANDLE = null,
};

const OVERLAPPED_ENTRY = extern struct {
    lpCompletionKey: usize,
    lpOverlapped: usize,
    Internal: usize,
    dwNumberOfBytesTransferred: u32,
};

const RIO_BUFFERID = *anyopaque;
const RIO_CQ = *anyopaque;
const RIO_RQ = *anyopaque;
const RIO_INVALID_CQ_ADDR: usize = 0;
const RIO_INVALID_RQ_ADDR: usize = 0;
const RIO_CORRUPT_CQ: u32 = 0xFFFFFFFF;

const RIO_BUF = extern struct {
    BufferId: RIO_BUFFERID,
    Offset: u32,
    Length: u32,
};

const RIORESULT = extern struct {
    Status: i32,
    BytesTransferred: u32,
    SocketContext: u64,
    RequestContext: u64,
};

const RIO_NOTIFICATION_COMPLETION = extern struct {
    Type: u32,
    u: extern union {
        Event: extern struct {
            EventHandle: ?HANDLE,
            NotifyReset: BOOL,
        },
        Iocp: extern struct {
            IocpHandle: ?HANDLE,
            CompletionKey: ?*anyopaque,
            Overlapped: ?*OVERLAPPED,
        },
    },
};

const FnRIOReceive = *const fn (RIO_RQ, *const RIO_BUF, u32, u32, usize) callconv(.winapi) BOOL;
const FnRIOReceiveEx = *const fn (RIO_RQ, ?*const RIO_BUF, u32, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, u32, usize) callconv(.winapi) BOOL;
const FnRIOSend = *const fn (RIO_RQ, *const RIO_BUF, u32, u32, usize) callconv(.winapi) BOOL;
const FnRIOSendEx = *const fn (RIO_RQ, ?*const RIO_BUF, u32, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, u32, usize) callconv(.winapi) BOOL;
const FnRIOCloseCompletionQueue = *const fn (RIO_CQ) callconv(.winapi) void;
const FnRIOCreateCompletionQueue = *const fn (u32, ?*const RIO_NOTIFICATION_COMPLETION) callconv(.winapi) ?RIO_CQ;
const FnRIOCreateRequestQueue = *const fn (SOCKET, u32, u32, u32, u32, RIO_CQ, RIO_CQ, usize) callconv(.winapi) ?RIO_RQ;
const FnRIODequeueCompletion = *const fn (RIO_CQ, [*]RIORESULT, u32) callconv(.winapi) u32;
const FnRIODeregisterBuffer = *const fn (RIO_BUFFERID) callconv(.winapi) void;
const FnRIONotify = *const fn (RIO_CQ) callconv(.winapi) i32;
const FnRIORegisterBuffer = *const fn ([*]u8, u32) callconv(.winapi) ?RIO_BUFFERID;
const FnRIOResizeCompletionQueue = *const fn (RIO_CQ, u32) callconv(.winapi) BOOL;
const FnRIOResizeRequestQueue = *const fn (RIO_RQ, u32, u32) callconv(.winapi) BOOL;

const RIO_EXTENSION_FUNCTION_TABLE = extern struct {
    cbSize: u32 = @sizeOf(RIO_EXTENSION_FUNCTION_TABLE),
    RIOReceive: ?FnRIOReceive = null,
    RIOReceiveEx: ?FnRIOReceiveEx = null,
    RIOSend: ?FnRIOSend = null,
    RIOSendEx: ?FnRIOSendEx = null,
    RIOCloseCompletionQueue: ?FnRIOCloseCompletionQueue = null,
    RIOCreateCompletionQueue: ?FnRIOCreateCompletionQueue = null,
    RIOCreateRequestQueue: ?FnRIOCreateRequestQueue = null,
    RIODequeueCompletion: ?FnRIODequeueCompletion = null,
    RIODeregisterBuffer: ?FnRIODeregisterBuffer = null,
    RIONotify: ?FnRIONotify = null,
    RIORegisterBuffer: ?FnRIORegisterBuffer = null,
    RIOResizeCompletionQueue: ?FnRIOResizeCompletionQueue = null,
    RIOResizeRequestQueue: ?FnRIOResizeRequestQueue = null,
};

extern "ws2_32" fn WSAStartup(wVersionRequested: u16, lpWSAData: *anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
extern "ws2_32" fn WSASocketW(af: i32, kind: i32, protocol: i32, lpProtocolInfo: ?*anyopaque, g: u32, dwFlags: u32) callconv(.winapi) SOCKET;
extern "ws2_32" fn bind(s: SOCKET, name: *const anyopaque, namelen: i32) callconv(.winapi) i32;
extern "ws2_32" fn listen(s: SOCKET, backlog: i32) callconv(.winapi) i32;
extern "ws2_32" fn accept(s: SOCKET, addr: ?*anyopaque, addrlen: ?*i32) callconv(.winapi) SOCKET;
extern "ws2_32" fn getsockname(s: SOCKET, name: *anyopaque, namelen: *i32) callconv(.winapi) i32;
extern "ws2_32" fn closesocket(s: SOCKET) callconv(.winapi) i32;
extern "ws2_32" fn setsockopt(s: SOCKET, level: i32, optname: i32, optval: *const anyopaque, optlen: i32) callconv(.winapi) i32;

extern "ws2_32" fn WSAIoctl(
    s: SOCKET,
    dwIoControlCode: u32,
    lpvInBuffer: ?*const anyopaque,
    cbInBuffer: u32,
    lpvOutBuffer: ?*anyopaque,
    cbOutBuffer: u32,
    lpcbBytesReturned: *u32,
    lpOverlapped: ?*OVERLAPPED,
    lpCompletionRoutine: ?*anyopaque,
) callconv(.winapi) i32;

extern "ws2_32" fn WSARecv(
    s: SOCKET,
    lpBuffers: [*]WSABUF,
    dwBufferCount: u32,
    lpNumberOfBytesRecvd: ?*u32,
    lpFlags: *u32,
    lpOverlapped: ?*OVERLAPPED,
    lpCompletionRoutine: ?*anyopaque,
) callconv(.winapi) i32;

extern "ws2_32" fn WSASend(
    s: SOCKET,
    lpBuffers: [*]WSABUF,
    dwBufferCount: u32,
    lpNumberOfBytesSent: ?*u32,
    dwFlags: u32,
    lpOverlapped: ?*OVERLAPPED,
    lpCompletionRoutine: ?*anyopaque,
) callconv(.winapi) i32;

extern "kernel32" fn CreateIoCompletionPort(
    FileHandle: HANDLE,
    ExistingCompletionPort: ?HANDLE,
    CompletionKey: usize,
    NumberOfConcurrentThreads: u32,
) callconv(.winapi) ?HANDLE;

extern "kernel32" fn GetQueuedCompletionStatusEx(
    CompletionPort: HANDLE,
    lpCompletionPortEntries: [*]OVERLAPPED_ENTRY,
    ulCount: u32,
    ulNumEntriesRemoved: *u32,
    dwMilliseconds: DWORD,
    fAlertable: BOOL,
) callconv(.winapi) BOOL;

extern "kernel32" fn PostQueuedCompletionStatus(
    CompletionPort: HANDLE,
    dwNumberOfBytesTransferred: u32,
    dwCompletionKey: usize,
    lpOverlapped: usize,
) callconv(.winapi) BOOL;

extern "kernel32" fn Sleep(dwMilliseconds: DWORD) callconv(.winapi) void;

const WAKE_ACCEPT: usize = 0xFFFF_FFFE;
const WAKE_RIO: usize = 0xFFFF_FFFD;
const WAKE_STOP: usize = 0xFFFF_FFFC;
const RIO_CTX_RECV: usize = 1;
const RIO_CTX_SEND: usize = 2;

const RioChunkReg = struct {
    read_id: RIO_BUFFERID = undefined,
    write_id: RIO_BUFFERID = undefined,
    registered: bool = false,
};

const IocpSlotExt = struct {
    ov: OVERLAPPED = .{},
    op: u8 = 0,
    slot_idx: u16 = pool.INVALID_SLOT,
};

fn queryRio(sock: SOCKET) ?RIO_EXTENSION_FUNCTION_TABLE {
    var table = RIO_EXTENSION_FUNCTION_TABLE{};
    var returned: u32 = 0;
    var guid = WSAID_MULTIPLE_RIO;

    const rc = WSAIoctl(
        sock,
        SIO_GET_MULTIPLE_EXTENSION_FUNCTION_POINTER,
        &guid,
        @sizeOf(GUID),
        &table,
        @sizeOf(RIO_EXTENSION_FUNCTION_TABLE),
        &returned,
        null,
        null,
    );

    if (rc != 0) return null;

    if (table.RIOCreateCompletionQueue == null or
        table.RIOCreateRequestQueue == null or
        table.RIORegisterBuffer == null or
        table.RIODeregisterBuffer == null or
        table.RIOCloseCompletionQueue == null or
        table.RIODequeueCompletion == null or
        table.RIONotify == null or
        table.RIOReceive == null or
        table.RIOSend == null)
    {
        return null;
    }

    return table;
}

pub fn WindowsReactor(comptime Handler: type) type {
    return struct {
        const RioWorker = struct {
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            control: ?*types.ServerControl,
            iocp: HANDLE,
            rio: RIO_EXTENSION_FUNCTION_TABLE,
            cq: RIO_CQ,
            notify_ov: OVERLAPPED = .{},
            pool: pool.ChunkedConnPool = undefined,
            states: []Handler.ConnState,
            scratch: pool.WorkerScratch,
            chunk_regs: [pool.MAX_CHUNKS]RioChunkReg = @splat(.{}),
            large_bufs: ?[][LARGE_SLAB_SIZE]u8 = null,
            large_reg_id: ?RIO_BUFFERID = null,
            large_free_mask: u8 = 0xFF,
            fn onChunkAlloc(ctx_ptr: ?*anyopaque, chunk_idx: usize, chunk: *pool.ConnChunk) anyerror!void {
                const self: *RioWorker = @ptrCast(@alignCast(ctx_ptr.?));
                const reg_fn = self.rio.RIORegisterBuffer.?;
                const dereg_fn = self.rio.RIODeregisterBuffer.?;
                const read_bytes = std.mem.asBytes(&chunk.read_slabs);
                const read_id = reg_fn(read_bytes.ptr, @intCast(read_bytes.len)) orelse return error.RioRegisterBufferFailed;

                if (@intFromPtr(read_id) == 0xFFFFFFFF) return error.RioRegisterBufferFailed;

                errdefer dereg_fn(read_id);

                const write_bytes = std.mem.asBytes(&chunk.write_slabs);
                const write_id = reg_fn(write_bytes.ptr, @intCast(write_bytes.len)) orelse return error.RioRegisterBufferFailed;

                if (@intFromPtr(write_id) == 0xFFFFFFFF) return error.RioRegisterBufferFailed;

                self.chunk_regs[chunk_idx] = .{
                    .read_id = read_id,
                    .write_id = write_id,
                    .registered = true,
                };
            }
            fn init(
                gpa: std.mem.Allocator,
                ctx: Handler.Context,
                control: ?*types.ServerControl,
                rio: RIO_EXTENSION_FUNCTION_TABLE,
            ) !*RioWorker {
                const self = try gpa.create(RioWorker);

                errdefer gpa.destroy(self);

                const iocp = CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.IocpCreateFailed;

                errdefer windows.CloseHandle(iocp);

                const states = try gpa.alloc(Handler.ConnState, pool.MAX_SLOTS);

                errdefer gpa.free(states);

                self.* = .{
                    .gpa = gpa,
                    .ctx = ctx,
                    .control = control,
                    .iocp = iocp,
                    .rio = rio,
                    .cq = undefined,
                    .states = states,
                    .scratch = pool.WorkerScratch.init(gpa),
                };

                var notif = RIO_NOTIFICATION_COMPLETION{
                    .Type = 2,
                    .u = .{ .Iocp = .{
                        .IocpHandle = iocp,
                        .CompletionKey = @ptrFromInt(WAKE_RIO),
                        .Overlapped = &self.notify_ov,
                    } },
                };

                const cq = rio.RIOCreateCompletionQueue.?(pool.MAX_SLOTS * 2, &notif) orelse return error.RioCqCreateFailed;

                if (@intFromPtr(cq) == RIO_INVALID_CQ_ADDR) return error.RioCqCreateFailed;

                self.cq = cq;

                errdefer rio.RIOCloseCompletionQueue.?(cq);

                self.pool = try pool.ChunkedConnPool.initWithHook(gpa, self, onChunkAlloc);

                return self;
            }
            fn deinit(self: *RioWorker) void {
                const dereg = self.rio.RIODeregisterBuffer.?;

                for (self.pool.chunks[0..self.pool.chunk_count]) |maybe_chunk| {
                    if (maybe_chunk) |chunk| {
                        for (&chunk.slots) |*slot| {
                            if (slot.active) {
                                if (slot.os_handle != 0 and slot.os_handle != INVALID_SOCKET) {
                                    _ = closesocket(slot.os_handle);
                                }

                                Handler.onClose(self.ctx, self.gpa, slot, &self.states[slot.slot_idx]);
                                self.pool.release(slot);
                            }
                        }
                    }
                }

                self.rio.RIOCloseCompletionQueue.?(self.cq);

                for (self.chunk_regs[0..self.pool.chunk_count]) |reg| {
                    if (reg.registered) {
                        dereg(reg.read_id);
                        dereg(reg.write_id);
                    }
                }

                if (self.large_reg_id) |lid| dereg(lid);
                if (self.large_bufs) |lb| self.gpa.free(lb);

                self.pool.deinit();
                windows.CloseHandle(self.iocp);
                self.scratch.deinit();
                self.gpa.free(self.states);
                self.gpa.destroy(self);
            }
            fn ensureLargeSlabs(self: *RioWorker) ?RIO_BUFFERID {
                if (self.large_reg_id) |lid| return lid;

                const slabs = self.gpa.alloc([LARGE_SLAB_SIZE]u8, LARGE_SLAB_COUNT) catch return null;
                const bytes = std.mem.sliceAsBytes(slabs);

                const reg_id = self.rio.RIORegisterBuffer.?(bytes.ptr, @intCast(bytes.len)) orelse {
                    self.gpa.free(slabs);

                    return null;
                };

                if (@intFromPtr(reg_id) == 0xFFFFFFFF) {
                    self.gpa.free(slabs);

                    return null;
                }

                self.large_bufs = slabs;
                self.large_reg_id = reg_id;

                return reg_id;
            }
            fn releaseLargeSlot(self: *RioWorker, conn: *pool.Conn) void {
                if (conn.large_send_slot != pool.INVALID_LARGE_SLOT) {
                    const bit: u8 = @as(u8, 1) << @as(u3, @intCast(conn.large_send_slot));
                    self.large_free_mask |= bit;
                    conn.large_send_slot = pool.INVALID_LARGE_SLOT;
                }
            }
            fn closeConn(self: *RioWorker, conn: *pool.Conn) void {
                conn.closing = true;

                self.releaseLargeSlot(conn);

                if (conn.os_handle != 0 and conn.os_handle != INVALID_SOCKET) {
                    _ = closesocket(conn.os_handle);
                    conn.os_handle = INVALID_SOCKET;
                }

                if (conn.in_flight == 0 and conn.active) {
                    Handler.onClose(self.ctx, self.gpa, conn, &self.states[conn.slot_idx]);
                    self.pool.release(conn);
                }
            }
            fn issueRecv(self: *RioWorker, conn: *pool.Conn) void {
                if (conn.closing) return;

                const rq: RIO_RQ = @ptrFromInt(conn.os_aux);
                const slice = conn.prepareFixedReadSlice();

                if (slice.len == 0) {
                    self.closeConn(conn);

                    return;
                }

                const chunk_idx = conn.slot_idx >> pool.CHUNK_SHIFT;
                const elem_idx = conn.slot_idx & (pool.CHUNK_SIZE - 1);
                const base_off: u32 = @intCast(elem_idx * pool.READ_BUF_SIZE);
                const delta: u32 = @intCast(@intFromPtr(slice.ptr) - @intFromPtr(conn.read_buf));

                const rbuf = RIO_BUF{
                    .BufferId = self.chunk_regs[chunk_idx].read_id,
                    .Offset = base_off + delta,
                    .Length = @intCast(slice.len),
                };

                conn.in_flight += 1;

                if (self.rio.RIOReceive.?(rq, &rbuf, 1, 0, RIO_CTX_RECV) == .FALSE) {
                    conn.in_flight -= 1;

                    self.closeConn(conn);
                }
            }
            fn issueSend(self: *RioWorker, conn: *pool.Conn) void {
                if (conn.closing) return;

                if (!conn.hasPendingWrite()) {
                    if (conn.close_after_write or conn.peer_eof) {
                        self.closeConn(conn);
                    } else {
                        self.issueRecv(conn);
                    }

                    return;
                }

                const rq: RIO_RQ = @ptrFromInt(conn.os_aux);
                const hdr = conn.pendingHeaderSlice();
                const body = conn.pendingScatterSlice();

                const total_pending = if (conn.dyn_write) |dw|
                    dw.len - conn.dyn_write_sent

                else
                    hdr.len + body.len;

                if (total_pending > pool.WRITE_BUF_SIZE and self.large_free_mask != 0) {
                    if (self.ensureLargeSlabs()) |large_id| {
                        const slot_idx_u3: u3 = @intCast(@ctz(self.large_free_mask));
                        const bit: u8 = @as(u8, 1) << slot_idx_u3;
                        const slab = &self.large_bufs.?[slot_idx_u3];
                        var packed_len: usize = 0;

                        if (conn.dyn_write) |dw| {
                            const rem = dw[conn.dyn_write_sent..conn.dyn_write_len];
                            const copy_len = @min(rem.len, LARGE_SLAB_SIZE);

                            @memcpy(slab[0..copy_len], rem[0..copy_len]);

                            packed_len = copy_len;
                        } else {
                            if (hdr.len > 0) {
                                const htake = @min(hdr.len, LARGE_SLAB_SIZE);

                                @memcpy(slab[0..htake], hdr[0..htake]);

                                packed_len += htake;
                            }

                            if (body.len > 0 and packed_len < LARGE_SLAB_SIZE) {
                                const btake = @min(body.len, LARGE_SLAB_SIZE - packed_len);

                                @memcpy(slab[packed_len .. packed_len + btake], body[0..btake]);

                                packed_len += btake;
                            }

                            if (hdr.len + body.len > packed_len) {
                                if (!conn.spillScatterToDyn(self.gpa)) {
                                    self.closeConn(conn);

                                    return;
                                }
                            } else {
                                conn.write_sent = 0;
                                conn.write_len = 0;
                                conn.scatter_body = slab[0..packed_len];
                                conn.scatter_sent = 0;
                            }
                        }

                        self.large_free_mask &= ~bit;
                        conn.large_send_slot = @intCast(slot_idx_u3);

                        const lbuf = RIO_BUF{
                            .BufferId = large_id,
                            .Offset = @intCast(@as(usize, slot_idx_u3) * LARGE_SLAB_SIZE),
                            .Length = @intCast(packed_len),
                        };

                        conn.in_flight += 1;

                        if (self.rio.RIOSend.?(rq, &lbuf, 1, 0, RIO_CTX_SEND) == .FALSE) {
                            conn.in_flight -= 1;

                            self.closeConn(conn);
                        }

                        return;
                    }
                }

                if (conn.scatter_body != null and !conn.spillScatterToDyn(self.gpa)) {
                    self.closeConn(conn);

                    return;
                }

                const pending = conn.pendingWriteSlice();

                if (pending.len == 0) {
                    if (conn.close_after_write or conn.peer_eof) {
                        self.closeConn(conn);
                    } else {
                        self.issueRecv(conn);
                    }

                    return;
                }

                const chunk_idx = conn.slot_idx >> pool.CHUNK_SHIFT;
                const elem_idx = conn.slot_idx & (pool.CHUNK_SIZE - 1);
                const base_off: u32 = @intCast(elem_idx * pool.WRITE_BUF_SIZE);
                var rbuf: RIO_BUF = undefined;

                if (conn.dyn_write != null) {
                    const copy_len = @min(pending.len, pool.WRITE_BUF_SIZE);

                    @memcpy(conn.write_buf[0..copy_len], pending[0..copy_len]);

                    rbuf = .{
                        .BufferId = self.chunk_regs[chunk_idx].write_id,
                        .Offset = base_off,
                        .Length = @intCast(copy_len),
                    };
                } else {
                    const delta: u32 = @intCast(conn.write_sent);

                    rbuf = .{
                        .BufferId = self.chunk_regs[chunk_idx].write_id,
                        .Offset = base_off + delta,
                        .Length = @intCast(pending.len),
                    };
                }

                conn.in_flight += 1;

                if (self.rio.RIOSend.?(rq, &rbuf, 1, 0, RIO_CTX_SEND) == .FALSE) {
                    conn.in_flight -= 1;

                    self.closeConn(conn);
                }
            }
            fn run(self: *RioWorker) void {
                var results: [256]RIORESULT = undefined;
                var entries: [64]OVERLAPPED_ENTRY = undefined;
                var removed: u32 = 0;
                var notify_armed: bool = false;

                while (self.control == null or !self.control.?.isStopped()) {
                    while (true) {
                        const n = self.rio.RIODequeueCompletion.?(self.cq, &results, results.len);

                        if (n == 0 or n == RIO_CORRUPT_CQ) break;

                        for (results[0..n]) |res| {
                            if (res.SocketContext == 0) continue;

                            const slot_idx: u16 = @intCast(res.SocketContext - 1);
                            const conn = self.pool.get(slot_idx) orelse continue;

                            if (conn.in_flight > 0) conn.in_flight -= 1;

                            if (!conn.active) {
                                if (res.RequestContext == RIO_CTX_SEND) self.releaseLargeSlot(conn);

                                continue;
                            }

                            if (conn.closing or res.Status != 0 or (res.BytesTransferred == 0 and res.RequestContext == RIO_CTX_SEND)) {
                                if (res.RequestContext == RIO_CTX_SEND) self.releaseLargeSlot(conn);

                                self.closeConn(conn);

                                continue;
                            }

                            const bytes: usize = res.BytesTransferred;

                            if (res.RequestContext == RIO_CTX_RECV) {
                                switch (Handler.onRead(self.ctx, self.gpa, conn, &self.states[slot_idx], bytes, &self.scratch, true)) {
                                    .need_more_read => self.issueRecv(conn),
                                    .send_ready => self.issueSend(conn),
                                    .close_now => self.closeConn(conn),
                                }
                            } else if (res.RequestContext == RIO_CTX_SEND) {
                                const action = Handler.onWrite(self.ctx, self.gpa, conn, &self.states[slot_idx], bytes, &self.scratch);

                                if (conn.scatter_body != null and conn.large_send_slot != pool.INVALID_LARGE_SLOT) {
                                    if (!conn.spillScatterToDyn(self.gpa)) {
                                        self.releaseLargeSlot(conn);
                                        self.closeConn(conn);

                                        continue;
                                    }
                                }

                                self.releaseLargeSlot(conn);

                                switch (action) {
                                    .continue_write, .send_ready => self.issueSend(conn),
                                    .need_read => self.issueRecv(conn),
                                    .close_now => self.closeConn(conn),
                                }
                            }

                            if (conn.active and conn.scatter_body != null and conn.large_send_slot == pool.INVALID_LARGE_SLOT and !conn.spillScatterToDyn(self.gpa)) {
                                self.closeConn(conn);
                            }
                        }

                        self.scratch.resetRequest();
                    }

                    if (!notify_armed) {
                        if (self.rio.RIONotify.?(self.cq) == 0) notify_armed = true;
                    }

                    if (GetQueuedCompletionStatusEx(self.iocp, &entries, entries.len, &removed, 50, .FALSE) == .FALSE) {
                        continue;
                    }

                    var stop_now = false;

                    for (entries[0..removed]) |ent| {
                        if (ent.lpCompletionKey == WAKE_STOP) {
                            stop_now = true;
                        } else if (ent.lpCompletionKey == WAKE_RIO) {
                            notify_armed = false;
                        } else if (ent.lpCompletionKey == WAKE_ACCEPT) {
                            const sock: SOCKET = ent.lpOverlapped;

                            const conn = self.pool.alloc() orelse {
                                _ = closesocket(sock);

                                continue;
                            };

                            conn.os_handle = sock;

                            Handler.onAccept(self.ctx, conn, &self.states[conn.slot_idx]);

                            const rq = self.rio.RIOCreateRequestQueue.?(
                                sock,
                                1,
                                1,
                                1,
                                1,
                                self.cq,
                                self.cq,
                                @as(usize, conn.slot_idx) + 1,
                            ) orelse {
                                self.closeConn(conn);

                                continue;
                            };

                            if (@intFromPtr(rq) == RIO_INVALID_RQ_ADDR) {
                                self.closeConn(conn);

                                continue;
                            }

                            conn.os_aux = @intFromPtr(rq);

                            self.issueRecv(conn);
                        }
                    }

                    if (stop_now) break;
                }
            }
        };
        const IocpWorker = struct {
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            control: ?*types.ServerControl,
            iocp: HANDLE,
            pool: pool.ChunkedConnPool,
            states: []Handler.ConnState,
            scratch: pool.WorkerScratch,
            slot_exts: [pool.MAX_SLOTS]IocpSlotExt = @splat(.{}),
            fn init(gpa: std.mem.Allocator, ctx: Handler.Context, control: ?*types.ServerControl) !*IocpWorker {
                const self = try gpa.create(IocpWorker);

                errdefer gpa.destroy(self);

                const iocp = CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.IocpCreateFailed;

                errdefer windows.CloseHandle(iocp);

                var conn_pool = try pool.ChunkedConnPool.init(gpa);

                errdefer conn_pool.deinit();

                const states = try gpa.alloc(Handler.ConnState, pool.MAX_SLOTS);

                errdefer gpa.free(states);

                self.* = .{
                    .gpa = gpa,
                    .ctx = ctx,
                    .control = control,
                    .iocp = iocp,
                    .pool = conn_pool,
                    .states = states,
                    .scratch = pool.WorkerScratch.init(gpa),
                };

                return self;
            }
            fn deinit(self: *IocpWorker) void {
                for (self.pool.chunks[0..self.pool.chunk_count]) |maybe_chunk| {
                    if (maybe_chunk) |chunk| {
                        for (&chunk.slots) |*slot| {
                            if (slot.active) {
                                if (slot.os_handle != 0 and slot.os_handle != INVALID_SOCKET) {
                                    _ = closesocket(slot.os_handle);
                                }

                                Handler.onClose(self.ctx, self.gpa, slot, &self.states[slot.slot_idx]);
                                self.pool.release(slot);
                            }
                        }
                    }
                }

                self.pool.deinit();
                windows.CloseHandle(self.iocp);
                self.scratch.deinit();
                self.gpa.free(self.states);
                self.gpa.destroy(self);
            }
            fn closeConn(self: *IocpWorker, conn: *pool.Conn) void {
                conn.closing = true;

                if (conn.os_handle != 0 and conn.os_handle != INVALID_SOCKET) {
                    _ = closesocket(conn.os_handle);
                    conn.os_handle = INVALID_SOCKET;
                }

                if (conn.in_flight == 0 and conn.active) {
                    Handler.onClose(self.ctx, self.gpa, conn, &self.states[conn.slot_idx]);
                    self.pool.release(conn);
                }
            }
            fn issueRecv(self: *IocpWorker, conn: *pool.Conn) void {
                if (conn.closing) return;

                const slice = conn.prepareReadSlice();

                if (slice.len == 0) {
                    self.closeConn(conn);

                    return;
                }

                const ext = &self.slot_exts[conn.slot_idx];
                ext.* = .{ .ov = .{}, .op = 1, .slot_idx = conn.slot_idx };
                var wbuf = WSABUF{ .len = @intCast(slice.len), .buf = slice.ptr };
                var flags: u32 = 0;
                conn.in_flight += 1;

                const rc = WSARecv(conn.os_handle, @ptrCast(&wbuf), 1, null, &flags, &ext.ov, null);

                if (rc != 0 and WSAGetLastError() != WSA_IO_PENDING) {
                    conn.in_flight -= 1;

                    self.closeConn(conn);
                }
            }
            fn issueSend(self: *IocpWorker, conn: *pool.Conn) void {
                if (conn.closing) return;

                if (conn.scatter_body != null and !conn.spillScatterToDyn(self.gpa)) {
                    self.closeConn(conn);

                    return;
                }

                const slice = conn.pendingWriteSlice();

                if (slice.len == 0) {
                    if (conn.close_after_write or conn.peer_eof) {
                        self.closeConn(conn);
                    } else {
                        self.issueRecv(conn);
                    }

                    return;
                }

                const ext = &self.slot_exts[conn.slot_idx];
                ext.* = .{ .ov = .{}, .op = 2, .slot_idx = conn.slot_idx };
                var wbuf = WSABUF{ .len = @intCast(slice.len), .buf = @constCast(slice.ptr) };
                conn.in_flight += 1;

                const rc = WSASend(conn.os_handle, @ptrCast(&wbuf), 1, null, 0, &ext.ov, null);

                if (rc != 0 and WSAGetLastError() != WSA_IO_PENDING) {
                    conn.in_flight -= 1;

                    self.closeConn(conn);
                }
            }
            fn run(self: *IocpWorker) void {
                var entries: [64]OVERLAPPED_ENTRY = undefined;
                var removed: u32 = 0;

                while (self.control == null or !self.control.?.isStopped()) {
                    if (GetQueuedCompletionStatusEx(self.iocp, &entries, entries.len, &removed, 50, .FALSE) == .FALSE) {
                        continue;
                    }

                    var stop_now = false;

                    for (entries[0..removed]) |ent| {
                        if (ent.lpCompletionKey == WAKE_STOP) {
                            stop_now = true;

                            continue;
                        }

                        if (ent.lpCompletionKey == WAKE_ACCEPT) {
                            const sock: SOCKET = ent.lpOverlapped;

                            const conn = self.pool.alloc() orelse {
                                _ = closesocket(sock);

                                continue;
                            };

                            conn.os_handle = sock;

                            Handler.onAccept(self.ctx, conn, &self.states[conn.slot_idx]);

                            if (CreateIoCompletionPort(@ptrFromInt(sock), self.iocp, conn.slot_idx, 0) == null) {
                                self.closeConn(conn);

                                continue;
                            }

                            self.issueRecv(conn);

                            continue;
                        }

                        if (ent.lpOverlapped == 0) continue;

                        const ov_ptr: *OVERLAPPED = @ptrFromInt(ent.lpOverlapped);
                        const ext: *IocpSlotExt = @fieldParentPtr("ov", ov_ptr);
                        const conn = self.pool.get(ext.slot_idx) orelse continue;

                        if (conn.in_flight > 0) conn.in_flight -= 1;
                        if (!conn.active) continue;

                        const bytes: usize = ent.dwNumberOfBytesTransferred;
                        const nt_err = (ent.Internal & 0x8000_0000) != 0;

                        if (conn.closing or nt_err or (bytes == 0 and ext.op != 1)) {
                            self.closeConn(conn);

                            continue;
                        }

                        if (ext.op == 1) {
                            switch (Handler.onRead(self.ctx, self.gpa, conn, &self.states[ext.slot_idx], bytes, &self.scratch, false)) {
                                .need_more_read => self.issueRecv(conn),
                                .send_ready => self.issueSend(conn),
                                .close_now => self.closeConn(conn),
                            }
                        } else if (ext.op == 2) {
                            switch (Handler.onWrite(self.ctx, self.gpa, conn, &self.states[ext.slot_idx], bytes, &self.scratch)) {
                                .continue_write, .send_ready => self.issueSend(conn),
                                .need_read => self.issueRecv(conn),
                                .close_now => self.closeConn(conn),
                            }
                        }

                        if (conn.active and conn.scatter_body != null and !conn.spillScatterToDyn(self.gpa)) {
                            self.closeConn(conn);
                        }
                    }

                    self.scratch.resetRequest();

                    if (stop_now) break;
                }
            }
        };
        fn openListenSocket(listen_addr: types.ListenAddr, want_rio: bool, backlog: i32) !struct { fd: SOCKET, port: u16 } {
            const af: i32 = switch (listen_addr) {
                .v4 => AF_INET,
                .v6 => AF_INET6,
            };

            var sock: SOCKET = INVALID_SOCKET;

            if (want_rio) {
                sock = WSASocketW(af, SOCK_STREAM, IPPROTO_TCP, null, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_REGISTERED_IO);
            }

            if (sock == INVALID_SOCKET) {
                sock = WSASocketW(af, SOCK_STREAM, IPPROTO_TCP, null, 0, WSA_FLAG_OVERLAPPED);

                if (sock == INVALID_SOCKET) return error.SocketFailed;
            }

            errdefer _ = closesocket(sock);
            const one: i32 = 1;

            _ = setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &one, @sizeOf(i32));

            switch (listen_addr) {
                .v4 => |v4| {
                    const addr = SOCKADDR_IN{
                        .sin_family = AF_INET,
                        .sin_port = std.mem.nativeToBig(u16, v4.port),
                        .sin_addr = @bitCast(v4.addr),
                    };

                    if (bind(sock, &addr, @sizeOf(SOCKADDR_IN)) != 0) return error.BindFailed;
                    if (listen(sock, backlog) != 0) return error.ListenFailed;

                    var bound: SOCKADDR_IN = undefined;
                    var slen: i32 = @sizeOf(SOCKADDR_IN);

                    if (getsockname(sock, &bound, &slen) != 0) return error.BindFailed;

                    return .{ .fd = sock, .port = std.mem.bigToNative(u16, bound.sin_port) };
                },
                .v6 => |v6| {
                    const addr6 = SOCKADDR_IN6{
                        .sin6_family = AF_INET6,
                        .sin6_port = std.mem.nativeToBig(u16, v6.port),
                        .sin6_addr = v6.addr,
                    };

                    if (bind(sock, &addr6, @sizeOf(SOCKADDR_IN6)) != 0) return error.BindFailed;
                    if (listen(sock, backlog) != 0) return error.ListenFailed;

                    var bound6: SOCKADDR_IN6 = undefined;
                    var slen: i32 = @sizeOf(SOCKADDR_IN6);

                    if (getsockname(sock, &bound6, &slen) != 0) return error.BindFailed;

                    return .{ .fd = sock, .port = std.mem.bigToNative(u16, bound6.sin6_port) };
                },
            }
        }
        const StopWatcherCtx = struct {
            control: *types.ServerControl,
            listen_slot: *std.atomic.Value(SOCKET),
            accept_done: *std.atomic.Value(bool),
        };
        fn runStopWatcher(ctx: StopWatcherCtx) void {
            while (!ctx.accept_done.load(.acquire)) {
                if (ctx.control.isStopped()) {
                    const sock = ctx.listen_slot.swap(INVALID_SOCKET, .acq_rel);

                    if (sock != INVALID_SOCKET) _ = closesocket(sock);

                    break;
                }

                Sleep(15);
            }
        }
        pub fn serve(
            gpa: std.mem.Allocator,
            config: types.ListenConfig,
            handler_ctx: Handler.Context,
        ) !void {
            var wsa_data: [512]u8 align(8) = undefined;

            if (WSAStartup(0x0202, &wsa_data) != 0) return error.WsaStartupFailed;

            const listen_addr = try types.ListenAddr.parse(config.listen);
            const backlog: i32 = @intCast(@max(@as(usize, 128), @min(config.max_connections, 4096)));
            const want_rio = (config.backend_mode == .auto or config.backend_mode == .primary);
            const bound = try openListenSocket(listen_addr, want_rio, backlog);
            const listen_sock = bound.fd;
            var listen_slot = std.atomic.Value(SOCKET).init(listen_sock);

            defer {
                const sock = listen_slot.swap(INVALID_SOCKET, .acq_rel);

                if (sock != INVALID_SOCKET) _ = closesocket(sock);
            }

            if (config.control) |ctrl| ctrl.setPort(bound.port);

            var rio_table: ?RIO_EXTENSION_FUNCTION_TABLE = if (want_rio) queryRio(listen_sock) else null;

            if (config.backend_mode == .primary and rio_table == null) return error.RioUnavailable;
            if (config.backend_mode == .fallback) rio_table = null;

            const worker_count = config.resolveWorkerCount();
            const iocps = try gpa.alloc(HANDLE, worker_count);

            defer gpa.free(iocps);

            const threads = try gpa.alloc(std.Thread, worker_count);

            defer gpa.free(threads);

            var rio_workers: ?[]*RioWorker = null;
            var iocp_workers: ?[]*IocpWorker = null;

            if (rio_table) |rio| {
                const ws = try gpa.alloc(*RioWorker, worker_count);
                var n_init: usize = 0;

                errdefer {
                    for (ws[0..n_init]) |w| w.deinit();

                    gpa.free(ws);
                }

                for (ws, 0..) |*slot, i| {
                    const w = try RioWorker.init(gpa, handler_ctx, config.control, rio);
                    slot.* = w;
                    iocps[i] = w.iocp;
                    n_init += 1;
                }

                rio_workers = ws;

                for (ws, 0..) |w, i| threads[i] = try std.Thread.spawn(.{}, RioWorker.run, .{w});
            } else {
                const ws = try gpa.alloc(*IocpWorker, worker_count);
                var n_init: usize = 0;

                errdefer {
                    for (ws[0..n_init]) |w| w.deinit();

                    gpa.free(ws);
                }

                for (ws, 0..) |*slot, i| {
                    const w = try IocpWorker.init(gpa, handler_ctx, config.control);
                    slot.* = w;
                    iocps[i] = w.iocp;
                    n_init += 1;
                }

                iocp_workers = ws;

                for (ws, 0..) |w, i| threads[i] = try std.Thread.spawn(.{}, IocpWorker.run, .{w});
            }

            if (config.ready_cb) |cb| {
                cb(config.ready_ctx, bound.port, if (rio_workers != null) "rio" else "iocp", worker_count);
            }

            var accept_done = std.atomic.Value(bool).init(false);
            var watcher_thread: ?std.Thread = null;

            if (config.control) |ctrl| {
                watcher_thread = try std.Thread.spawn(.{}, runStopWatcher, .{StopWatcherCtx{
                    .control = ctrl,
                    .listen_slot = &listen_slot,
                    .accept_done = &accept_done,
                }});
            }

            defer {
                accept_done.store(true, .release);

                if (watcher_thread) |wt| wt.join();
            }

            var rr: usize = 0;
            const one: i32 = 1;

            while (config.control == null or !config.control.?.isStopped()) {
                const client_sock = accept(listen_sock, null, null);

                if (client_sock == INVALID_SOCKET) {
                    if (config.control != null and config.control.?.isStopped()) break;
                    if (listen_slot.load(.acquire) == INVALID_SOCKET) break;

                    continue;
                }

                _ = setsockopt(client_sock, IPPROTO_TCP, TCP_NODELAY, &one, @sizeOf(i32));

                const target_iocp = iocps[rr];
                rr = (rr + 1) % worker_count;

                if (PostQueuedCompletionStatus(target_iocp, 0, WAKE_ACCEPT, client_sock) == .FALSE) {
                    _ = closesocket(client_sock);
                }
            }

            accept_done.store(true, .release);

            for (iocps) |h| _ = PostQueuedCompletionStatus(h, 0, WAKE_STOP, 0);
            for (threads) |t| t.join();

            if (rio_workers) |ws| {
                for (ws) |w| w.deinit();

                gpa.free(ws);
            }

            if (iocp_workers) |ws| {
                for (ws) |w| w.deinit();

                gpa.free(ws);
            }
        }
    };
}
