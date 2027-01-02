const std = @import("std");
const lint = @import("lint");
const lint_io_ops = @import("cli_source").lint_io_ops;
const Compile = @import("../compilation/state.zig");
const max_workers: usize = 8;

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
    files: []const []const u8,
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
    if (options.inputs.len == 1) {
        const single_is_dir = if (std.Io.Dir.cwd().statFile(io, options.inputs[0], .{ .follow_symlinks = true })) |info|
            info.kind == .directory

        else |_|
            false;

        if (!single_is_dir) {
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
    }

    var collect_arena = std.heap.ArenaAllocator.init(backing);

    defer collect_arena.deinit();

    const files = (try lint_io_ops.executeIn(collect_arena.allocator(), .{
        .op = .BatchCollect,
        .initial_source = null,
        .resolve_config = null,
        .batch_collect = .{
            .inputs = options.inputs,
            .linting = options.linting,
        },
        .workspace_run = null,
        .policy_check = null,
    }, io)).batch_collect.?;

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

    if (options.linting and files.len >= 2) {
        const tmp = collect_arena.allocator();
        var zx_paths: std.ArrayList([]const u8) = .empty;
        var zx_sources: std.ArrayList([]const u8) = .empty;

        for (files) |file_path| {
            if (!std.mem.endsWith(u8, file_path, ".zx")) continue;

            const src = std.Io.Dir.cwd().readFileAlloc(io, file_path, tmp, .limited(2 * 1024 * 1024)) catch continue;

            try zx_paths.append(tmp, file_path);
            try zx_sources.append(tmp, src);
        }

        if (zx_paths.items.len >= 2) {
            const findings = try lint.source.collectDuplicateBodies(tmp, zx_paths.items, zx_sources.items);

            for (findings) |item| {
                try stderr.print("warning[duplicate]: {s}:{d}:1: function body ({d} lines) duplicates {s}:{d}\n", .{ item.path, item.line, item.lines, item.other_path, item.other_line });
            }
        }
    }

    return all_ok;
}
