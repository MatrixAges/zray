const std = @import("std");
const zx = @import("zx");
const generation = @import("../partition.zig");
const Scanning = @import("../partition.zig").Scanning;
const generated = @import("parser_options").generated_parser;
const worker = if (generated) @import("generated_bootstrap_output_worker") else void;
const Input = if (generated) std.meta.Child(worker.Input) else void;
const PartitionOutput = if (generated) std.meta.Child(@import("generated_bootstrap_partition").Output) else void;
const Publication = if (generated) std.meta.Child(@typeInfo(@FieldType(PartitionOutput, "files")).optional.child) else void;
const Jobs = if (generated) @FieldType(Publication, "jobs") else void;
pub const Request = if (generated) std.meta.Child(@FieldType(Input, "jobs")) else void;

/// One arena per worker, so steps running at once never share an allocator; the workers are `io`'s pooled threads.
pub const Arenas = struct {
    io: std.Io,
    items: []std.heap.ArenaAllocator,
    /// Workers for `jobs` steps: at most one per core, and at least one.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, jobs: usize) std.mem.Allocator.Error!Arenas {
        const items = try allocator.alloc(std.heap.ArenaAllocator, @max(@min(std.Thread.getCpuCount() catch 1, jobs), 1));

        for (items) |*arena| arena.* = .init(std.heap.smp_allocator);

        return .{ .io = io, .items = items };
    }

    pub fn deinit(self: Arenas) void {
        for (self.items) |*arena| arena.deinit();
    }
};

pub const HashOutput = struct { paths: [][]const u8, hashes: []u64 };

pub const Rendering = struct {
    owner: std.mem.Allocator,
    workspace: std.mem.Allocator,
    columns: generation.layout.FunctionFiles,
    jobs: Jobs,
    files: []generation.File,
    fn publish(self: Rendering, job: std.meta.Elem(Jobs), file: anytype) !void {
        const source = switch (file.kind) {
            .Stub => blk: {
                const stub = job.stub.?;

                break :blk try generation.namedStub(self.owner, self.workspace, stub.name, stub.variants, stub.comptime_entry);
            },
            .Exports => blk: {
                const root = job.root.?;

                break :blk try generation.indexedExports(self.owner, self.workspace, self.columns.names, root.entries, root.variants);
            },
            .Modules => try generation.indexedRoot(self.owner, self.workspace, self.columns, job.root.?.callees),
        };

        self.files[@intCast(file.destination)].source = source;
    }
};

pub fn eachRender(arenas: Arenas, rendering: Rendering) !void {
    var work: Work = .{
        .request = .{ .count = rendering.jobs.len, .scan = null, .hash = null, .write = null },
        .render = rendering,
    };

    return spread(arenas, &work, Work.run);
}

pub fn eachWrite(arenas: Arenas, request: Request, directory: std.Io.Dir) !void {
    var work: Work = .{ .request = request, .write = .{ .io = arenas.io, .directory = directory } };

    return spread(arenas, &work, Work.run);
}

pub fn eachHash(arenas: Arenas, request: Request, hash_output: HashOutput) !void {
    var work: Work = .{ .request = request, .hash_output = hash_output };

    return spread(arenas, &work, Work.run);
}

pub fn eachScan(arenas: Arenas, functions: []const generation.File, scanner: *const Scanning, output: Scanning.Columns) !void {
    const sources = zx.memory.borrowTextColumn("source", functions);
    const Scan = std.meta.Child(@typeInfo(@FieldType(Request, "scan")).optional.child);
    const index = zx.columns.borrow(std.meta.Child(@FieldType(Scan, "index")), &scanner.index);
    const batches = std.math.divCeil(usize, functions.len, Scanning.batch_size) catch unreachable;

    var work: Work = .{
        .request = .{
            .count = batches,
            .hash = null,
            .write = null,
            .scan = &.{ .sources = @ptrCast(&sources), .index = &index, .length = functions.len },
        },
        .scan_output = output,
    };

    return spread(arenas, &work, Work.run);
}

const Work = struct {
    request: Request,
    hash_output: ?HashOutput = null,
    scan_output: ?Scanning.Columns = null,
    write: ?struct { io: std.Io, directory: std.Io.Dir } = null,
    render: ?Rendering = null,
    next: std.atomic.Value(usize) = .init(0),
    failure: std.atomic.Value(u32) = .init(0),
    fn run(self: *Work, arena: *std.heap.ArenaAllocator) void {
        const allocator = arena.allocator();

        while (self.failure.load(.monotonic) == 0) {
            const row = self.next.fetchAdd(1, .monotonic);

            if (row >= self.request.count) return;

            const job = if (self.render) |rendering| rendering.jobs[row] else null;

            const input: Input = .{
                .jobs = &self.request,
                .row = row,
                .render = if (job) |item| &.{ .destination = item.destination, .root = item.root != null } else null,
            };

            const outcome = worker.executeIn(allocator, &input) catch |err| {
                self.fail(@intFromError(Scanning.failure(err)));

                return;
            };

            if (outcome.partition) |files| {
                const rendering = self.render.?;

                for (files) |file| rendering.publish(job.?, file) catch |err| {
                    self.fail(@intFromError(err));

                    return;
                };
            }

            if (outcome.file) |file| {
                const target = self.write.?;

                target.directory.writeFile(target.io, .{ .sub_path = file.path, .data = file.body }) catch |err| {
                    self.fail(@intFromError(err));

                    return;
                };
            }

            if (self.hash_output) |output| if (outcome.marked) |marked| {
                const start: usize = @intCast(marked.offset);

                @memcpy(output.paths[start..][0..marked.paths.len], marked.paths);
                @memcpy(output.hashes[start..][0..marked.hashes.len], marked.hashes);
            };

            if (outcome.scanned) |scanned| {
                Scanning.valid(scanned.status) catch |err| {
                    self.fail(@intFromError(err));

                    return;
                };

                const start: usize = @intCast(scanned.offset);

                self.scan_output.?.range(start, start + scanned.rows.len).publish(scanned.rows);
            }
        }
    }
    fn fail(self: *Work, code: u32) void {
        _ = self.failure.cmpxchgStrong(0, code, .monotonic, .monotonic);
    }
};

pub fn eachSeed(arenas: Arenas, count: usize, context: anytype) !void {
    const Context = @TypeOf(context);

    const Seed = struct {
        context: Context,
        count: usize,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u16) = .init(0),
        fn run(work: *@This(), arena: *std.heap.ArenaAllocator) void {
            while (work.failure.load(.monotonic) == 0) {
                const index = work.next.fetchAdd(1, .monotonic);

                if (index >= work.count) return;

                work.context.step(arena.allocator(), index) catch |err| {
                    _ = work.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                    return;
                };
            }
        }
    };

    var work = Seed{ .context = context, .count = count };

    return spread(arenas, &work, Seed.run);
}

fn spread(arenas: Arenas, work: anytype, comptime run: anytype) !void {
    var group: std.Io.Group = .init;

    for (arenas.items[1..]) |*arena| group.async(arenas.io, run, .{ work, arena });

    run(work, &arenas.items[0]);
    group.await(arenas.io) catch {};

    const code = work.failure.load(.monotonic);

    if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
}
