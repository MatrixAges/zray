const std = @import("std");
const Compile = @import("../compilation/state.zig");
const max_workers: usize = 8;

const skipped_dirs = [_][]const u8{
    ".git",
    ".zig-cache",
    ".zxc",
    "zig-out",
    "node_modules",
    "docs",
};

fn isSkippedDir(name: []const u8) bool {
    for (skipped_dirs) |skip| {
        if (std.mem.eql(u8, name, skip)) return true;
    }

    return false;
}

fn isSupportedFile(name: []const u8, linting: bool) bool {
    if (std.mem.endsWith(u8, name, ".zx")) return true;
    if (std.mem.endsWith(u8, name, ".rx")) return true;
    if (std.mem.eql(u8, name, "pkg.yaml")) return true;
    if (linting and std.mem.eql(u8, name, "pkg.lock.json")) return true;

    return false;
}

fn isDirectory(io: std.Io, path: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch return false;

    return stat.kind == .directory;
}

fn joinPath(allocator: std.mem.Allocator, base: []const u8, name: []const u8) ![]u8 {
    if (std.mem.eql(u8, base, ".")) return allocator.dupe(u8, name);

    return std.fs.path.join(allocator, &.{ base, name });
}

fn walkDirectory(
    io: std.Io,
    allocator: std.mem.Allocator,
    dir_path: []const u8,
    linting: bool,
    out: *std.ArrayList([]u8),
) !void {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;

    defer dir.close(io);

    var subdirs: std.ArrayList([]u8) = .empty;

    defer {
        for (subdirs.items) |sub| allocator.free(sub);

        subdirs.deinit(allocator);
    }

    var it = dir.iterate();

    while (try it.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (isSkippedDir(entry.name)) continue;
            try subdirs.append(allocator, try joinPath(allocator, dir_path, entry.name));
        } else if (entry.kind == .file or entry.kind == .sym_link) {
            if (!isSupportedFile(entry.name, linting)) continue;
            try out.append(allocator, try joinPath(allocator, dir_path, entry.name));
        }
    }

    for (subdirs.items) |sub| {
        try walkDirectory(io, allocator, sub, linting, out);
    }
}

fn lessThanString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn collectFiles(
    io: std.Io,
    allocator: std.mem.Allocator,
    inputs: []const []const u8,
    linting: bool,
) ![]const []u8 {
    var files: std.ArrayList([]u8) = .empty;

    errdefer {
        for (files.items) |path| allocator.free(path);

        files.deinit(allocator);
    }

    for (inputs) |input| {
        if (isDirectory(io, input)) {
            try walkDirectory(io, allocator, input, linting, &files);
        } else {
            try files.append(allocator, try allocator.dupe(u8, input));
        }
    }

    std.mem.sort([]u8, files.items, {}, lessThanString);

    // Deduplicate sorted paths.
    var unique: usize = 0;

    for (files.items) |path| {
        if (unique > 0 and std.mem.eql(u8, files.items[unique - 1], path)) {
            allocator.free(path);

            continue;
        }

        files.items[unique] = path;
        unique += 1;
    }

    files.items.len = unique;

    return files.toOwnedSlice(allocator);
}

const FileOutcome = struct {
    ok: bool = true,
    stdout: []u8 = &.{},
    stderr: []u8 = &.{},
    err: ?anyerror = null,
};

const WorkerContext = struct {
    io: std.Io,
    backing: std.mem.Allocator,
    options: Compile.Options,
    environment: *const std.process.Environ.Map,
    files: []const []u8,
    results: []FileOutcome,
    next: std.atomic.Value(usize),
    fn runWorker(self: *WorkerContext) void {
        var arena = std.heap.ArenaAllocator.init(self.backing);

        defer arena.deinit();

        while (true) {
            const idx = self.next.fetchAdd(1, .monotonic);

            if (idx >= self.files.len) break;

            _ = arena.reset(.retain_capacity);
            var out_buf: std.Io.Writer.Allocating = .init(self.backing);
            var err_buf: std.Io.Writer.Allocating = .init(self.backing);
            var file_options = self.options;
            file_options.input = self.files[idx];

            const status = Compile.run(.{
                .io = self.io,
                .allocator = arena.allocator(),
                .backing = self.backing,
                .concurrent_analysis = false,
                .options = file_options,
                .environment = self.environment,
                .stdout = &out_buf.writer,
                .stderr = &err_buf.writer,
            }) catch |err| {
                out_buf.deinit();
                err_buf.deinit();

                self.results[idx] = .{ .ok = false, .err = err };

                continue;
            };

            const stdout_bytes = out_buf.toOwnedSlice() catch |err| {
                out_buf.deinit();
                err_buf.deinit();

                self.results[idx] = .{ .ok = false, .err = err };

                continue;
            };

            const stderr_bytes = err_buf.toOwnedSlice() catch |err| {
                self.backing.free(stdout_bytes);
                err_buf.deinit();

                self.results[idx] = .{ .ok = false, .err = err };

                continue;
            };

            self.results[idx] = .{
                .ok = status == .success,
                .stdout = stdout_bytes,
                .stderr = stderr_bytes,
                .err = null,
            };
        }
    }
};

pub fn run(
    io: std.Io,
    backing: std.mem.Allocator,
    options: Compile.Options,
    environment: *const std.process.Environ.Map,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !bool {
    // Fast path: single non-directory input runs directly with zero extra overhead.
    if (options.inputs.len == 1 and !isDirectory(io, options.inputs[0])) {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const result = try Compile.run(.{
            .io = io,
            .allocator = arena.allocator(),
            .backing = backing,
            .concurrent_analysis = true,
            .options = options,
            .environment = environment,
            .stdout = stdout,
            .stderr = stderr,
        });

        return result == .success;
    }

    const files = try collectFiles(io, backing, options.inputs, options.linting);

    defer {
        for (files) |path| backing.free(path);

        backing.free(files);
    }

    if (files.len == 0) return true;

    if (files.len == 1) {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        var single_options = options;
        single_options.input = files[0];

        const result = try Compile.run(.{
            .io = io,
            .allocator = arena.allocator(),
            .backing = backing,
            .concurrent_analysis = true,
            .options = single_options,
            .environment = environment,
            .stdout = stdout,
            .stderr = stderr,
        });

        return result == .success;
    }

    const results = try backing.alloc(FileOutcome, files.len);

    defer {
        for (results) |item| {
            if (item.stdout.len != 0) backing.free(item.stdout);
            if (item.stderr.len != 0) backing.free(item.stderr);
        }

        backing.free(results);
    }

    @memset(results, .{});

    var ctx: WorkerContext = .{
        .io = io,
        .backing = backing,
        .options = options,
        .environment = environment,
        .files = files,
        .results = results,
        .next = std.atomic.Value(usize).init(0),
    };

    const cpu_count = std.Thread.getCpuCount() catch 4;
    const desired_workers = @min(files.len, @min(cpu_count, max_workers));
    var threads: [max_workers - 1]?std.Thread = @splat(null);

    for (0..desired_workers - 1) |i| {
        threads[i] = std.Thread.spawn(.{}, WorkerContext.runWorker, .{&ctx}) catch null;
    }

    // Current thread also participates as a worker.
    ctx.runWorker();

    for (0..desired_workers - 1) |i| {
        if (threads[i]) |thread| thread.join();
    }

    var all_ok = true;

    for (results) |item| {
        if (item.err) |err| return err;
        if (item.stdout.len != 0) try stdout.writeAll(item.stdout);
        if (item.stderr.len != 0) try stderr.writeAll(item.stderr);
        if (!item.ok) all_ok = false;
    }

    return all_ok;
}
