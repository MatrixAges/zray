//! A generator that stays resident between builds. The first build runs the generator as usual and leaves a copy of
//! it serving requests on a Unix socket in the cache directory; later builds hand their request to that copy, which
//! keeps the parsed modules and cached sources in memory instead of reading and parsing them again. The copy analyzes
//! the first build's request again as it starts, so the next build, which usually changes little, already reuses it. A copy built from
//! another executable, idle for 180 seconds, or whose parent control pipe closes, exits. A request the resident copy cannot finish is run again here,
//! so its diagnostics reach the build. `ZXC_RESIDENT_GENERATOR=0` turns this off.
const std = @import("std");
const Resident = @import("state.zig");
const generator = @import("../generate_parser.zig");
const protocol = @import("compiler").resident_protocol;
const settings = protocol.settings;
const Watch = @import("watch.zig");
const SocketIo = @import("socket_io.zig");
const Request = generator.Request;
const Identity = protocol.Identity;
const Status = protocol.Status;

fn failService(stage: []const u8, target: []const u8, err: anyerror) anyerror {
    if (err != error.InvalidParserSource and err != error.InvalidParserModule) {
        std.debug.print("generate-parser: stage={s} target={s} err={s}\n", .{ stage, target, @errorName(err) });
    }

    return err;
}

/// Runs `request`, through the resident generator when one serves this executable.
pub fn run(init: std.process.Init, request: Request) !void {
    const allocator = init.arena.allocator();
    const enabled = !disabled(init.environ_map);

    if (enabled) if (forward(init.io, allocator, request) catch |err| return failService("resident_forward", request.manifest, err)) |summary| {
        return print(init.io, summary) catch |err| failService("write_summary", request.manifest, err);
    };

    const prof = @import("compiler").profile;

    prof.mark("00_start");

    const one_shot_gpa = if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.smp_allocator;
    var resident = Resident.initOneShot(init.io, one_shot_gpa) catch |err| return failService("resident_init", request.manifest, err);
    const summary = try generator.generate(init.io, allocator, &resident, request);

    prof.mark("08_after_generate");
    resident.endRequest();

    _ = resident.emission.reset(.free_all);

    resident.persist();
    prof.mark("09_after_persist");
    print(init.io, summary) catch |err| return failService("write_summary", request.manifest, err);

    if (enabled) start(init, allocator, request) catch {};
}

/// Serves requests on the socket in `cache` until idle or asked by another executable, after
/// analyzing `warm`. Requests arriving meanwhile wait on the socket.
pub fn serve(init: std.process.Init, cache: []const u8, warm: ?Request) !void {
    const io = init.io;
    const allocator = init.arena.allocator();
    const path = socketPath(allocator, cache) catch |err| return failService("serve_socket_path", cache, err);
    const address = std.Io.net.UnixAddress.init(path) catch return;
    const dir = std.Io.Dir.cwd();
    const lock_path = std.mem.concat(allocator, u8, &.{ path, ".lock" }) catch |err| return failService("serve_socket_path", cache, err);
    const lock_file = dir.createFile(io, lock_path, .{ .truncate = false }) catch |err| return failService("serve_lock_create", cache, err);

    // Keep the lock inode in place so competing opens always lock the same file.
    defer lock_file.close(io);

    if (!(lock_file.tryLock(io, .exclusive) catch |err| return failService("serve_lock", cache, err))) return;

    if (dir.statFile(io, path, .{ .follow_symlinks = false })) |stat| {
        if (stat.kind != .unix_domain_socket) return failService("serve_unlink_socket", cache, error.PathAlreadyExists);

        dir.deleteFile(io, path) catch |err| return failService("serve_unlink_socket", cache, err);
    } else |err| if (err != error.FileNotFound) return failService("serve_unlink_socket", cache, err);

    const wake = std.Io.Threaded.pipe2(.{ .CLOEXEC = true }) catch |err| return failService("serve_wake_pipe", cache, err);
    const wake_read: std.Io.File = .{ .handle = wake[0], .flags = .{ .nonblocking = false } };
    const wake_write: std.Io.File = .{ .handle = wake[1], .flags = .{ .nonblocking = false } };

    defer wake_read.close(io);
    defer wake_write.close(io);

    var server = address.listen(io, .{}) catch return;

    defer server.deinit(io);

    const socket_inode = (dir.statFile(io, path, .{ .follow_symlinks = false }) catch |err| return failService("serve_socket_path", cache, err)).inode;
    var watch: Watch = .{ .io = io, .path = path, .socket_inode = socket_inode, .wake = wake_write };

    defer if (watch.ownsSocket()) dir.deleteFile(io, path) catch {};

    var resident = Resident.init(io, init.gpa) catch |err| return failService("serve_init", cache, err);

    defer resident.deinit();
    defer resident.persist();

    resident.profile_memory = if (init.environ_map.get(settings.memory_name)) |value| std.mem.eql(u8, value, settings.memory_value) else false;
    const identity = ownIdentity(io, allocator) catch |err| return failService("serve_identity", cache, err);
    var watchers: std.Io.Group = .init;

    defer watchers.cancel(io);
    watch.start(&watchers) catch |err| return failService("serve_watch", cache, err);

    if (warm) |request| {
        _ = generator.generate(io, resident.requestAllocator(), &resident, request) catch {};

        resident.endRequest();
    }

    watch.finish();

    while (watch.accept(&server, wake_read.handle) catch |err| return failService("serve_watch", cache, err)) |stream| {
        defer stream.close(io);

        if (!watch.begin(stream)) break;

        defer watch.finish();
        setTimeouts(stream) catch continue;

        const status = answer(io, &resident, &identity, stream) catch .Failed;

        resident.logMemory();

        if (status == .Stale) break;
    }
}

/// Reads one request, runs it, and replies with its status and summary.
fn answer(io: std.Io, resident: *Resident, identity: *const Identity, stream: std.Io.net.Stream) !Status {
    const allocator = resident.requestAllocator();

    defer resident.endRequest();

    var input_buffer: [4096]u8 = undefined;
    var output_buffer: [4096]u8 = undefined;
    var socket = SocketIo.init(stream, &input_buffer, &output_buffer);
    const message = try protocol.receive(allocator, &socket.reader);
    const here = try std.process.currentPathAlloc(io, allocator);
    var status = protocol.admit(identity, &message, here);
    var summary: []const u8 = "";

    if (status == .Done) {
        if (generator.generate(io, allocator, resident, message.request)) |generated| {
            summary = generated;
        } else |_| status = .Failed;
    }

    try protocol.reply(allocator, &socket.writer, status, summary);
    try socket.writer.flush();

    return status;
}

/// Hands `request` to the resident generator; null when none answers for this executable and directory.
fn forward(io: std.Io, allocator: std.mem.Allocator, request: Request) !?[]const u8 {
    const path = try socketPath(allocator, request.cache);
    const address = std.Io.net.UnixAddress.init(path) catch return null;
    const stream = address.connect(io) catch return null;

    defer stream.close(io);

    // A resident generator that stops answering must not hold up the build: past the limit the request runs here.
    setTimeouts(stream) catch return null;

    const identity = try ownIdentity(io, allocator);
    var input_buffer: [4096]u8 = undefined;
    var output_buffer: [4096]u8 = undefined;
    var socket = SocketIo.init(stream, &input_buffer, &output_buffer);
    const cwd = try std.process.currentPathAlloc(io, allocator);

    protocol.send(allocator, &socket.writer, identity, cwd, request) catch return null;
    socket.writer.flush() catch return null;

    return protocol.readSummary(allocator, &socket.reader) catch null;
}

fn setTimeouts(stream: std.Io.net.Stream) !void {
    const limit = std.c.timeval{ .sec = @intCast(settings.reply_timeout_seconds), .usec = 0 };

    for ([_]u32{ std.c.SO.RCVTIMEO, std.c.SO.SNDTIMEO }) |option| {
        try std.posix.setsockopt(stream.socket.handle, std.c.SOL.SOCKET, option, std.mem.asBytes(&limit));
    }
}

/// Starts a resident copy of this executable for later builds, detached from the build that ran `request`.
fn start(init: std.process.Init, allocator: std.mem.Allocator, request: Request) !void {
    const executable = try std.process.executablePathAlloc(init.io, allocator);
    var environ = try init.environ_map.clone(allocator);

    // The build runner reads this process's progress pipe until every holder closes it, so the copy must not inherit it.
    if (environ.get("ZIG_PROGRESS")) |descriptor| {
        _ = std.c.fcntl(try std.fmt.parseInt(std.c.fd_t, descriptor, 10), std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
        _ = environ.swapRemove("ZIG_PROGRESS");
    }

    _ = try std.process.spawn(init.io, .{
        .argv = &.{ executable, settings.serve_command, request.cache, request.manifest, request.output, try std.fmt.allocPrint(allocator, "{d}", .{request.partitions}) },
        .environ_map = &environ,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .pgid = 0,
    });
}

fn ownIdentity(io: std.Io, allocator: std.mem.Allocator) !Identity {
    const path = try std.process.executablePathAlloc(io, allocator);
    const stat = try std.Io.Dir.cwd().statFile(io, path, .{});

    return Identity.init(stat.size, stat.mtime.nanoseconds, path);
}

fn socketPath(allocator: std.mem.Allocator, cache: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ cache, settings.socket_name });
}

fn disabled(environ: *const std.process.Environ.Map) bool {
    const value = environ.get(settings.enabled_name) orelse return false;

    return std.mem.eql(u8, value, settings.disabled_value);
}

fn print(io: std.Io, summary: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, summary);
}
