const std = @import("std");
const builtin = @import("builtin");

const kqueue_backend = if (builtin.os.tag.isDarwin() or builtin.os.tag == .freebsd)
    @import("backend_kqueue.zig")
else
    struct {};

const linux_backend = if (builtin.os.tag == .linux)
    @import("backend_linux.zig")

else
    struct {};

const windows_backend = if (builtin.os.tag == .windows)
    @import("backend_windows.zig")

else
    struct {};

fn announceReady(io: std.Io, backend_name: []const u8, port: u16, workers: usize) void {
    var buf: [128]u8 = undefined;

    const msg = std.fmt.bufPrint(&buf, "READY backend={s} port={d} workers={d}\n", .{
        backend_name,
        port,
        workers,
    }) catch return;

    std.Io.File.stdout().writeStreamingAll(io, msg) catch {};
}

pub fn main(init: std.process.Init) !void {
    var port: u16 = 18086;
    var workers: usize = 0;
    var backend_arg: []const u8 = "auto";
    var args_it = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);

    defer args_it.deinit();

    _ = args_it.skip();

    while (args_it.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--port=")) {
            port = try std.fmt.parseInt(u16, arg["--port=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--port")) {
            if (args_it.next()) |v| port = try std.fmt.parseInt(u16, v, 10);
        } else if (std.mem.startsWith(u8, arg, "--workers=")) {
            workers = try std.fmt.parseInt(usize, arg["--workers=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--workers")) {
            if (args_it.next()) |v| workers = try std.fmt.parseInt(usize, v, 10);
        } else if (std.mem.startsWith(u8, arg, "--backend=")) {
            backend_arg = try init.arena.allocator().dupe(u8, arg["--backend=".len..]);
        } else if (std.mem.eql(u8, arg, "--backend")) {
            if (args_it.next()) |v| backend_arg = try init.arena.allocator().dupe(u8, v);
        }
    }

    if (workers == 0) {
        const cpus = std.Thread.getCpuCount() catch 4;

        workers = @min(@max(cpus, 2), 8);
    }

    if (comptime builtin.os.tag.isDarwin() or builtin.os.tag == .freebsd) {
        if (!std.mem.eql(u8, backend_arg, "auto") and !std.mem.eql(u8, backend_arg, "kqueue")) {
            return error.UnsupportedBackend;
        }

        try kqueue_backend.serve(init.io, init.gpa, port, workers, announceReady);
    } else if (comptime builtin.os.tag == .linux) {
        const mode: linux_backend.Mode = if (std.mem.eql(u8, backend_arg, "auto"))
            .auto

        else if (std.mem.eql(u8, backend_arg, "io_uring"))
            .io_uring
        else if (std.mem.eql(u8, backend_arg, "epoll"))
            .epoll
        else
            return error.UnsupportedBackend;

        try linux_backend.serve(init.io, init.gpa, port, workers, mode, announceReady);
    } else if (comptime builtin.os.tag == .windows) {
        const mode: windows_backend.Mode = if (std.mem.eql(u8, backend_arg, "auto"))
            .auto

        else if (std.mem.eql(u8, backend_arg, "rio"))
            .rio
        else if (std.mem.eql(u8, backend_arg, "iocp"))
            .iocp
        else
            return error.UnsupportedBackend;

        try windows_backend.serve(init.io, init.gpa, port, workers, mode, announceReady);
    } else {
        @compileError("Unsupported operating system for zray_reactor");
    }
}
