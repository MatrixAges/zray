const std = @import("std");
const builtin = @import("builtin");
const windows = std.os.windows;
const core = @import("http_core.zig");

pub const Mode = enum {
    auto,
    rio,
    iocp,
};

const HANDLE = windows.HANDLE;
const DWORD = windows.DWORD;
const BOOL = windows.BOOL;
const GUID = windows.GUID;
const SOCKET = usize;
const INVALID_SOCKET: SOCKET = ~@as(usize, 0);
const AF_INET: i32 = 2;
const SOCK_STREAM: i32 = 1;
const IPPROTO_TCP: i32 = 6;
const SOL_SOCKET: i32 = 0xffff;
const SO_REUSEADDR: i32 = 0x0004;
const TCP_NODELAY: i32 = 0x0001;
const WSA_FLAG_OVERLAPPED: u32 = 0x01;
const WSA_FLAG_REGISTERED_IO: u32 = 0x100;
const SIO_GET_MULTIPLE_EXTENSION_FUNCTION_POINTER: u32 = 0xC8000024;
const INFINITE: DWORD = 0xFFFFFFFF;
const WSA_IO_PENDING: i32 = 997;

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
    lpOverlapped: ?*OVERLAPPED,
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
    Type: u32, // 2 = RIO_IOCP_COMPLETION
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

comptime {
    if (@sizeOf(usize) == 8) {
        std.debug.assert(@sizeOf(RIO_EXTENSION_FUNCTION_TABLE) == 112);
        std.debug.assert(@sizeOf(RIORESULT) == 24);
    }
}

extern "ws2_32" fn WSAStartup(wVersionRequested: u16, lpWSAData: *anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
extern "ws2_32" fn WSASocketW(af: i32, kind: i32, protocol: i32, lpProtocolInfo: ?*anyopaque, g: u32, dwFlags: u32) callconv(.winapi) SOCKET;
extern "ws2_32" fn bind(s: SOCKET, name: *const anyopaque, namelen: i32) callconv(.winapi) i32;
extern "ws2_32" fn listen(s: SOCKET, backlog: i32) callconv(.winapi) i32;
extern "ws2_32" fn accept(s: SOCKET, addr: ?*anyopaque, addrlen: ?*i32) callconv(.winapi) SOCKET;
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
    lpOverlapped: ?*OVERLAPPED,
) callconv(.winapi) BOOL;

const WAKE_ACCEPT: usize = 0xFFFF_FFFE;
const WAKE_RIO: usize = 0xFFFF_FFFD;
const RIO_CTX_RECV: usize = 1;
const RIO_CTX_SEND: usize = 2;

const RioChunkReg = struct {
    read_id: RIO_BUFFERID = undefined,
    write_id: RIO_BUFFERID = undefined,
    registered: bool = false,
};

const RioWorker = struct {
    gpa: std.mem.Allocator,
    iocp: HANDLE,
    rio: RIO_EXTENSION_FUNCTION_TABLE,
    cq: RIO_CQ,
    notify_ov: OVERLAPPED = .{},
    pool: core.ChunkedConnPool = undefined,
    scratch: core.WorkerScratch,
    chunk_regs: [core.MAX_CHUNKS]RioChunkReg = @splat(.{}),
    fn onChunkAlloc(ctx_ptr: ?*anyopaque, chunk_idx: usize, chunk: *core.ConnChunk) anyerror!void {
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
    fn init(gpa: std.mem.Allocator, rio: RIO_EXTENSION_FUNCTION_TABLE) !*RioWorker {
        const self = try gpa.create(RioWorker);

        errdefer gpa.destroy(self);

        const iocp = CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.IocpCreateFailed;

        errdefer windows.CloseHandle(iocp);

        self.* = .{
            .gpa = gpa,
            .iocp = iocp,
            .rio = rio,
            .cq = undefined,
            .scratch = core.WorkerScratch.init(gpa),
        };

        var notif = RIO_NOTIFICATION_COMPLETION{
            .Type = 2,
            .u = .{ .Iocp = .{
                .IocpHandle = iocp,
                .CompletionKey = @ptrFromInt(WAKE_RIO),
                .Overlapped = &self.notify_ov,
            } },
        };

        const cq = rio.RIOCreateCompletionQueue.?(4096, &notif) orelse return error.RioCqCreateFailed;

        if (@intFromPtr(cq) == RIO_INVALID_CQ_ADDR) return error.RioCqCreateFailed;

        self.cq = cq;

        errdefer rio.RIOCloseCompletionQueue.?(cq);

        self.pool = try core.ChunkedConnPool.initWithHook(gpa, self, onChunkAlloc);

        return self;
    }
    fn closeConn(self: *RioWorker, conn: *core.Conn) void {
        conn.closing = true;

        if (conn.os_handle != 0 and conn.os_handle != INVALID_SOCKET) {
            _ = closesocket(conn.os_handle);
            conn.os_handle = INVALID_SOCKET;
        }

        if (conn.in_flight == 0) {
            self.pool.release(conn);
        }
    }

    fn issueRecv(self: *RioWorker, conn: *core.Conn) void {
        if (conn.closing) return;

        const rq: RIO_RQ = @ptrFromInt(conn.os_aux);
        const slice = conn.prepareFixedReadSlice();

        if (slice.len == 0) {
            self.closeConn(conn);

            return;
        }

        const chunk_idx = conn.slot_idx >> core.CHUNK_SHIFT;
        const elem_idx = conn.slot_idx & (core.CHUNK_SIZE - 1);
        const base_off: u32 = @intCast(elem_idx * core.READ_BUF_SIZE);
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

    fn issueSend(self: *RioWorker, conn: *core.Conn) void {
        if (conn.closing) return;

        const rq: RIO_RQ = @ptrFromInt(conn.os_aux);
        const pending = conn.pendingWriteSlice();

        if (pending.len == 0) {
            if (conn.close_after_write or conn.peer_eof) {
                self.closeConn(conn);
            } else {
                self.issueRecv(conn);
            }

            return;
        }

        const chunk_idx = conn.slot_idx >> core.CHUNK_SHIFT;
        const elem_idx = conn.slot_idx & (core.CHUNK_SIZE - 1);
        const base_off: u32 = @intCast(elem_idx * core.WRITE_BUF_SIZE);
        var rbuf: RIO_BUF = undefined;

        if (conn.dyn_write != null) {
            const copy_len = @min(pending.len, core.WRITE_BUF_SIZE);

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

        while (true) {
            while (true) {
                const n = self.rio.RIODequeueCompletion.?(self.cq, &results, results.len);

                if (n == 0 or n == RIO_CORRUPT_CQ) break;

                for (results[0..n]) |res| {
                    if (res.SocketContext == 0) continue;

                    const slot_idx: u16 = @intCast(res.SocketContext - 1);
                    const conn = self.pool.get(slot_idx) orelse continue;

                    if (conn.in_flight > 0) conn.in_flight -= 1;
                    if (!conn.active) continue;

                    if (conn.closing or res.Status != 0 or res.BytesTransferred == 0) {
                        self.closeConn(conn);

                        continue;
                    }

                    const bytes: usize = res.BytesTransferred;

                    if (res.RequestContext == RIO_CTX_RECV) {
                        switch (core.commitFixedBufRead(self.gpa, conn, bytes, &self.scratch)) {
                            .need_more_read => self.issueRecv(conn),
                            .send_ready => self.issueSend(conn),
                            .close_now => self.closeConn(conn),
                        }
                    } else if (res.RequestContext == RIO_CTX_SEND) {
                        switch (core.commitWrite(self.gpa, conn, bytes, &self.scratch)) {
                            .continue_write, .send_ready => self.issueSend(conn),
                            .need_read => self.issueRecv(conn),
                            .close_now => self.closeConn(conn),
                        }
                    }
                }
            }

            if (!notify_armed) {
                if (self.rio.RIONotify.?(self.cq) == 0) {
                    notify_armed = true;
                }
            }

            if (GetQueuedCompletionStatusEx(self.iocp, &entries, entries.len, &removed, INFINITE, .FALSE) == .FALSE) {
                continue;
            }

            for (entries[0..removed]) |ent| {
                if (ent.lpCompletionKey == WAKE_RIO) {
                    notify_armed = false;
                } else if (ent.lpCompletionKey == WAKE_ACCEPT) {
                    const sock: SOCKET = @intFromPtr(ent.lpOverlapped);

                    const conn = self.pool.alloc() orelse {
                        _ = closesocket(sock);

                        continue;
                    };

                    conn.os_handle = sock;

                    const rq = self.rio.RIOCreateRequestQueue.?(sock, 1, 1, 1, 1, self.cq, self.cq, @as(usize, conn.slot_idx) + 1) orelse {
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
        }
    }
};

const IocpSlotExt = struct {
    ov: OVERLAPPED = .{},
    op: u8 = 0, // 1 = recv, 2 = send

    slot_idx: u16 = core.INVALID_SLOT,
};

const IocpWorker = struct {
    gpa: std.mem.Allocator,
    iocp: HANDLE,
    pool: core.ChunkedConnPool,
    scratch: core.WorkerScratch,
    slot_exts: [core.MAX_SLOTS]IocpSlotExt = @splat(.{}),
    fn init(gpa: std.mem.Allocator) !*IocpWorker {
        const self = try gpa.create(IocpWorker);

        errdefer gpa.destroy(self);

        const iocp = CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.IocpCreateFailed;

        errdefer windows.CloseHandle(iocp);

        const pool = try core.ChunkedConnPool.init(gpa);

        self.* = .{
            .gpa = gpa,
            .iocp = iocp,
            .pool = pool,
            .scratch = core.WorkerScratch.init(gpa),
        };

        return self;
    }
    fn closeConn(self: *IocpWorker, conn: *core.Conn) void {
        conn.closing = true;

        if (conn.os_handle != 0 and conn.os_handle != INVALID_SOCKET) {
            _ = closesocket(conn.os_handle);
            conn.os_handle = INVALID_SOCKET;
        }

        if (conn.in_flight == 0) {
            self.pool.release(conn);
        }
    }

    fn issueRecv(self: *IocpWorker, conn: *core.Conn) void {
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

        if (rc != 0) {
            const err = WSAGetLastError();

            if (err != WSA_IO_PENDING) {
                conn.in_flight -= 1;

                self.closeConn(conn);
            }
        }
    }

    fn issueSend(self: *IocpWorker, conn: *core.Conn) void {
        if (conn.closing) return;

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

        if (rc != 0) {
            const err = WSAGetLastError();

            if (err != WSA_IO_PENDING) {
                conn.in_flight -= 1;

                self.closeConn(conn);
            }
        }
    }
    fn run(self: *IocpWorker) void {
        var entries: [64]OVERLAPPED_ENTRY = undefined;
        var removed: u32 = 0;

        while (true) {
            if (GetQueuedCompletionStatusEx(self.iocp, &entries, entries.len, &removed, INFINITE, .FALSE) == .FALSE) {
                continue;
            }

            for (entries[0..removed]) |ent| {
                if (ent.lpCompletionKey == WAKE_ACCEPT) {
                    const sock: SOCKET = @intFromPtr(ent.lpOverlapped);

                    const conn = self.pool.alloc() orelse {
                        _ = closesocket(sock);

                        continue;
                    };

                    conn.os_handle = sock;

                    if (CreateIoCompletionPort(@ptrFromInt(sock), self.iocp, conn.slot_idx, 0) == null) {
                        self.closeConn(conn);

                        continue;
                    }

                    self.issueRecv(conn);

                    continue;
                }

                const ov_ptr = ent.lpOverlapped orelse continue;
                const ext: *IocpSlotExt = @fieldParentPtr("ov", ov_ptr);
                const conn = self.pool.get(ext.slot_idx) orelse continue;

                if (conn.in_flight > 0) conn.in_flight -= 1;
                if (!conn.active) continue;

                const bytes: usize = ent.dwNumberOfBytesTransferred;
                const nt_err = (ent.Internal & 0x8000_0000) != 0;

                if (conn.closing or nt_err or bytes == 0) {
                    self.closeConn(conn);

                    continue;
                }

                if (ext.op == 1) {
                    switch (core.commitRead(self.gpa, conn, bytes, &self.scratch)) {
                        .need_more_read => self.issueRecv(conn),
                        .send_ready => self.issueSend(conn),
                        .close_now => self.closeConn(conn),
                    }
                } else if (ext.op == 2) {
                    switch (core.commitWrite(self.gpa, conn, bytes, &self.scratch)) {
                        .continue_write, .send_ready => self.issueSend(conn),
                        .need_read => self.issueRecv(conn),
                        .close_now => self.closeConn(conn),
                    }
                }
            }
        }
    }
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
        table.RIODequeueCompletion == null or
        table.RIONotify == null or
        table.RIOReceive == null or
        table.RIOSend == null)
    {
        return null;
    }

    return table;
}

pub fn serve(
    io: std.Io,
    gpa: std.mem.Allocator,
    port: u16,
    worker_count: usize,
    mode: Mode,
    ready_cb: *const fn (std.Io, []const u8, u16, usize) void,
) !void {
    var wsa_data: [512]u8 align(8) = undefined;

    if (WSAStartup(0x0202, &wsa_data) != 0) return error.WsaStartupFailed;

    const want_rio = (mode == .auto or mode == .rio);
    var listen_sock: SOCKET = INVALID_SOCKET;

    if (want_rio) {
        listen_sock = WSASocketW(AF_INET, SOCK_STREAM, IPPROTO_TCP, null, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_REGISTERED_IO);

        if (listen_sock == INVALID_SOCKET and mode == .rio) return error.RioSocketFailed;
    }

    if (listen_sock == INVALID_SOCKET) {
        listen_sock = WSASocketW(AF_INET, SOCK_STREAM, IPPROTO_TCP, null, 0, WSA_FLAG_OVERLAPPED);

        if (listen_sock == INVALID_SOCKET) return error.SocketFailed;
    }

    defer _ = closesocket(listen_sock);
    var rio_table: ?RIO_EXTENSION_FUNCTION_TABLE = if (want_rio) queryRio(listen_sock) else null;

    if (mode == .rio and rio_table == null) return error.RioUnavailable;
    if (mode == .iocp) rio_table = null;

    const one: i32 = 1;

    _ = setsockopt(listen_sock, SOL_SOCKET, SO_REUSEADDR, &one, @sizeOf(i32));

    const addr = SOCKADDR_IN{
        .sin_family = AF_INET,
        .sin_port = std.mem.nativeToBig(u16, port),
        .sin_addr = std.mem.nativeToBig(u32, 0x7f000001),
    };

    if (bind(listen_sock, &addr, @sizeOf(SOCKADDR_IN)) != 0) return error.BindFailed;
    if (listen(listen_sock, 4096) != 0) return error.ListenFailed;

    const iocps = try gpa.alloc(HANDLE, worker_count);

    if (rio_table) |rio| {
        for (iocps) |*h| {
            const w = try RioWorker.init(gpa, rio);
            h.* = w.iocp;

            const t = try std.Thread.spawn(.{}, RioWorker.run, .{w});

            t.detach();
        }

        ready_cb(io, "rio", port, worker_count);
    } else {
        for (iocps) |*h| {
            const w = try IocpWorker.init(gpa);
            h.* = w.iocp;

            const t = try std.Thread.spawn(.{}, IocpWorker.run, .{w});

            t.detach();
        }

        ready_cb(io, "iocp", port, worker_count);
    }

    var rr: usize = 0;

    while (true) {
        const client_sock = accept(listen_sock, null, null);

        if (client_sock == INVALID_SOCKET) continue;

        _ = setsockopt(client_sock, IPPROTO_TCP, TCP_NODELAY, &one, @sizeOf(i32));

        const target_iocp = iocps[rr];

        rr = (rr + 1) % worker_count;

        if (PostQueuedCompletionStatus(target_iocp, 0, WAKE_ACCEPT, @ptrFromInt(client_sock)) == .FALSE) {
            _ = closesocket(client_sock);
        }
    }
}
