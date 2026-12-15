const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const backend_kqueue = @import("backend_kqueue.zig");
const backend_linux = @import("backend_linux.zig");
const backend_windows = @import("backend_windows.zig");

/// Instantiates a statically-dispatched cross-platform event reactor for `Handler`.
///
/// `Handler` must provide:
/// - `pub const Context: type`
/// - `pub const ConnState: type`
/// - `pub fn onAccept(ctx: Context, conn: *pool.Conn, state: *ConnState) void`
/// - `pub fn onRead(ctx: Context, gpa: std.mem.Allocator, conn: *pool.Conn, state: *ConnState, bytes_read: usize, scratch: *pool.WorkerScratch, is_fixed_buf: bool) types.ReadAction`
/// - `pub fn onWrite(ctx: Context, gpa: std.mem.Allocator, conn: *pool.Conn, state: *ConnState, bytes_written: usize, scratch: *pool.WorkerScratch) types.WriteAction`
/// - `pub fn onClose(ctx: Context, gpa: std.mem.Allocator, conn: *pool.Conn, state: *ConnState) void`
pub fn Reactor(comptime Handler: type) type {
    const Impl = switch (builtin.os.tag) {
        .linux => backend_linux.LinuxReactor(Handler),
        .windows => backend_windows.WindowsReactor(Handler),
        else => backend_kqueue.KqueueReactor(Handler),
    };

    return struct {
        pub fn serve(
            gpa: std.mem.Allocator,
            config: types.ListenConfig,
            handler_ctx: Handler.Context,
        ) !void {
            return Impl.serve(gpa, config, handler_ctx);
        }
    };
}
