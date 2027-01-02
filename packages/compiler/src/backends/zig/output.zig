const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");

pub const tree = struct {
    const Bundle = @import("library.zig").Bundle;
    const facade = @import("generated_execution_rx_facade");

    pub fn write(io: std.Io, allocator: std.mem.Allocator, output: []const u8, bundle: Bundle, partitions: u32) !void {
        var tree_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer tree_scratch.deinit();

        const files = try generated(tree_scratch.allocator(), &bundle, partitions);

        try Mirror.write(io, allocator, output, files);
    }

    fn generated(scratch: std.mem.Allocator, bundle: *const Bundle, partitions: u32) !Mirror.Sections {
        const entry = zx.facade.OperationWith(facade, "BootstrapTree", "bootstrap_tree", .{ .wrap_out = true });
        const TreeInput = entry.ValueInput;
        const AssemblyInput = @FieldType(TreeInput, "assembly");
        const modules = zx.memory.borrowReadFields(.{ .names = "name", .bodies = "source", .imports = "imports", .variants = "variants", .inline_names = "inline_names" }, bundle.modules);
        const paths = zx.memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const bodies = zx.memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, bundle.public_modules);
        const public_imports = zx.memory.borrowNestedColumn([]const []const u8, &.{ "file", "imports" }, bundle.public_modules);
        const companions = zx.memory.borrowTextColumn("state_companion", bundle.public_modules);

        const public = zx.memory.borrowReadFields(.{
            .member = "name",
            .value_entry = "value_entry",
            .state_entry = "state_entry",
            .allocator_entry = "allocator_entry",
            .pending_entry = "pending_entry",
            .constant_only = "constant_only",
        }, bundle.public_modules);

        const Raw = @typeInfo(@FieldType(TreeInput, "type_declarations")).optional.child;
        const type_decls: ?Raw = if (bundle.type_declarations) |td| .{ .names = td.names, .sources = td.sources, .exported = td.exported, .dep_targets = td.dep_targets, .dep_starts = td.dep_starts, .dep_counts = td.dep_counts } else null;
        const sig_decls: ?Raw = if (bundle.signature_declarations) |sd| .{ .names = sd.names, .sources = sd.sources, .exported = sd.exported, .dep_targets = sd.dep_targets, .dep_starts = sd.dep_starts, .dep_counts = sd.dep_counts } else null;

        const input: TreeInput = .{
            .partitions = partitions,
            .assembly = .{
                .inventory = modules.bind(@FieldType(AssemblyInput, "inventory")),
                .types = bundle.types,
            },
            .paths = zx.columns.pointer(@FieldType(TreeInput, "paths"), &paths),
            .bodies = zx.columns.pointer(@FieldType(TreeInput, "bodies"), &bodies),
            .companions = zx.columns.pointer(@FieldType(TreeInput, "companions"), &companions),
            .public_imports = zx.columns.pointer(@FieldType(TreeInput, "public_imports"), &public_imports),
            .signatures = bundle.signatures,
            .public = public.bind(@FieldType(TreeInput, "public")),
            .type_declarations = type_decls,
            .signature_declarations = sig_decls,
        };

        const published = (entry.executeCanonical(scratch, input) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;

        return .{
            .head = zx.columns.slice(Mirror.FileRows, published.head),
            .functions = zx.columns.slice(Mirror.FileRows, published.functions),
        };
    }
    pub const RawSource = struct {
        names: []const []const u8,
        sources: []const []const u8,
        exported: []const bool,
        dep_targets: []const u64,
        dep_starts: []const u64,
        dep_counts: []const u64,
    };
    pub const RawSourceMerger = struct {
        non_exported: std.StringHashMapUnmanaged(u64) = .empty,
        names: std.ArrayList([]const u8) = .empty,
        sources: std.ArrayList([]const u8) = .empty,
        exported: std.ArrayList(bool) = .empty,
        dep_targets: std.ArrayList(u64) = .empty,
        dep_starts: std.ArrayList(u64) = .empty,
        dep_counts: std.ArrayList(u64) = .empty,
        pub fn append(self: *RawSourceMerger, workspace: std.mem.Allocator, owned: std.mem.Allocator, chunk: RawSource) !void {
            const base_offset = self.names.items.len;
            const row_map = try workspace.alloc(u64, chunk.names.len);

            for (chunk.names, chunk.sources, chunk.exported, chunk.dep_counts, 0..) |name, src, is_exported, dep_count, i| {
                if (!is_exported) {
                    if (self.non_exported.get(name)) |existing| {
                        row_map[i] = existing;

                        continue;
                    }
                }

                const new_idx: u64 = @intCast(self.names.items.len);
                const duped_name = try owned.dupe(u8, name);

                row_map[i] = new_idx;

                try self.names.append(workspace, duped_name);
                try self.sources.append(workspace, try owned.dupe(u8, src));
                try self.exported.append(workspace, is_exported);
                try self.dep_counts.append(workspace, dep_count);
                if (!is_exported) try self.non_exported.put(workspace, duped_name, new_idx);
            }

            for (chunk.dep_starts, chunk.dep_counts, 0..) |start, count, i| {
                if (row_map[i] < base_offset) continue;
                try self.dep_starts.append(workspace, self.dep_targets.items.len);

                for (chunk.dep_targets[@intCast(start)..][0..@intCast(count)]) |target| {
                    try self.dep_targets.append(workspace, row_map[@intCast(target)]);
                }
            }
        }
        pub fn finish(self: *const RawSourceMerger, owned: std.mem.Allocator) !RawSource {
            return .{
                .names = try owned.dupe([]const u8, self.names.items),
                .sources = try owned.dupe([]const u8, self.sources.items),
                .exported = try owned.dupe(bool, self.exported.items),
                .dep_targets = try owned.dupe(u64, self.dep_targets.items),
                .dep_starts = try owned.dupe(u64, self.dep_starts.items),
                .dep_counts = try owned.dupe(u64, self.dep_counts.items),
            };
        }
    };

    pub fn extractRawSource(owned: std.mem.Allocator, ast_bundle: *const @import("genz").zx.modules.PureAstBundle) (std.mem.Allocator.Error || error{InternalOverflow})!RawSource {
        return extractRawSourceWith(owned, ast_bundle, true);
    }
    pub fn extractRawSourceWith(owned: std.mem.Allocator, ast_bundle: *const @import("genz").zx.modules.PureAstBundle, compact: bool) (std.mem.Allocator.Error || error{InternalOverflow})!RawSource {
        var names: []const []const u8 = undefined;
        var exported: []const bool = undefined;
        var dep_targets: []const u64 = undefined;
        var dep_starts: []const u64 = undefined;
        var dep_counts: []const u64 = undefined;
        var rows_copy: []const u32 = undefined;
        {
            const prepare = zx.facade.OperationWith(facade, "TypeShardsPrepare", "type_shards_prepare", .{ .wrap_out = true });
            const AstSource = @typeInfo(@FieldType(prepare.ValueInput, "ast")).optional.child;
            const borrowed = ast_bundle.borrow(@FieldType(AstSource, "ast"));
            const source: AstSource = .{ .ast = borrowed.bind(), .range_starts = ast_bundle.range_starts, .range_lens = ast_bundle.range_lens };
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

            defer arena.deinit();

            const res = (prepare.executeCanonical(arena.allocator(), .{ .types = null, .ast = source, .root_files = null, .part_files = null }) catch |err| return switch (Mirror.generationFailure(err)) {
                error.OutOfMemory => error.OutOfMemory,
                error.InternalOverflow => error.InternalOverflow,
                else => |unexpected| std.debug.panic("type shard preparation failed with unexpected internal error: {s}", .{@errorName(unexpected)}),
            }) orelse return error.OutOfMemory;

            const rows = res.rows orelse return error.OutOfMemory;
            const copied_names = try owned.alloc([]const u8, res.types.names.len);
            var total_name_bytes: usize = 0;

            for (res.types.names) |n| total_name_bytes += n.len;

            const name_buf = try owned.alloc(u8, total_name_bytes);
            var cursor: usize = 0;

            for (res.types.names, copied_names) |n, *dst| {
                @memcpy(name_buf[cursor..][0..n.len], n);

                dst.* = name_buf[cursor..][0..n.len];
                cursor += n.len;
            }

            names = copied_names;
            exported = try owned.dupe(bool, res.types.exported);
            dep_targets = try owned.dupe(u64, res.types.dep_targets);
            dep_starts = try owned.dupe(u64, res.types.dep_starts);
            dep_counts = try owned.dupe(u64, res.types.dep_counts);
            rows_copy = try default_backing.dupe(u32, rows);
        }

        defer default_backing.free(rows_copy);

        const render = @import("genz").zx.modules.PureAstBundle.render;
        const sources = try render.renderPureSlicesWith(owned, std.heap.page_allocator, ast_bundle, rows_copy, compact);

        if (names.len != sources.len) return error.OutOfMemory;

        return .{
            .names = names,
            .sources = sources,
            .exported = exported,
            .dep_targets = dep_targets,
            .dep_starts = dep_starts,
            .dep_counts = dep_counts,
        };
    }
};

const Mirror = struct {
    const manifest_name = ".zxc-files";
    const Sections = @FieldType(zx.facade.Operation(@import("generated_execution_rx_facade"), "BootstrapMirror", "bootstrap_mirror").ValueInput, "sections");
    const FileRows = @FieldType(Sections, "head");

    /// Publishes a generated tree while preserving unchanged files and their timestamps.
    pub fn write(io: std.Io, allocator: std.mem.Allocator, output: []const u8, files: Sections) !void {
        const cwd = std.Io.Dir.cwd();

        try cwd.createDirPath(io, output);

        var directory = try cwd.openDir(io, output, .{ .iterate = true });

        defer directory.close(io);

        const text = try recorded(io, allocator, directory);
        var it = directory.iterate();

        const frame: Frame = .{
            .io = io,
            .directory = directory,
            .files = files,
            .initially_empty = text == null and (try it.next(io)) == null,
        };

        return frame.publish(text);
    }

    const Frame = struct {
        io: std.Io,
        directory: std.Io.Dir,
        files: Sections,
        initially_empty: bool,
        fn publish(self: *const Frame, previous: ?[]const u8) !void {
            var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

            defer scratch.deinit();

            const allocator = scratch.allocator();
            const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "BootstrapMirror", "bootstrap_mirror");
            var input: entry.ValueInput = .{ .sections = self.files, .previous = previous, .manifest_path = manifest_name, .scanned_files = null };
            const plan = entry.executeCanonical(allocator, input) catch |err| return generationFailure(err);

            try remove(self.io, self.directory, manifest_name);

            if (plan.files.len != 0) {
                for (plan.folders) |folder| try self.directory.createDirPath(self.io, folder);

                if (plan.files.len == 1) {
                    try self.directory.writeFile(self.io, .{ .sub_path = plan.files[0].path, .data = plan.files[0].source });
                } else {
                    const Writing = struct {
                        files: @TypeOf(plan.files),
                        io: std.Io,
                        directory: std.Io.Dir,
                        fn step(w: *const @This(), row: usize) !void {
                            try w.directory.writeFile(w.io, .{ .sub_path = w.files[row].path, .data = w.files[row].source });
                        }
                    };

                    try Workers.eachIo(self.io, plan.files.len, &Writing{ .files = plan.files, .io = self.io, .directory = self.directory });
                }
            }

            const remove_paths = if (plan.needs_scan and !self.initially_empty) blk: {
                input.scanned_files = try self.listFiles(allocator);

                break :blk (entry.executeCanonical(allocator, input) catch |err| return generationFailure(err)).remove_paths;
            } else plan.remove_paths;

            for (remove_paths) |path| try remove(self.io, self.directory, path);
            try self.directory.writeFile(self.io, .{ .sub_path = plan.manifest.path, .data = plan.manifest.source });
        }
        fn listFiles(self: *const Frame, allocator: std.mem.Allocator) ![]const []const u8 {
            var walker = try self.directory.walk(allocator);

            defer {
                while (walker.inner.stack.items.len != 0) walker.leave(self.io);

                walker.deinit();
            }

            var files: std.ArrayList([]const u8) = .empty;

            while (try walker.next(self.io)) |entry| {
                if (entry.kind != .file) continue;
                try files.append(allocator, try allocator.dupe(u8, entry.path));
            }

            return files.items;
        }
    };

    fn generationFailure(err: anyerror) anyerror {
        return switch (err) {
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => err,
        };
    }
    fn recorded(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir) !?[]const u8 {
        return directory.readFileAlloc(io, manifest_name, allocator, .unlimited) catch |err| if (err == error.FileNotFound) null else return err;
    }
    fn remove(io: std.Io, directory: std.Io.Dir, path: []const u8) !void {
        directory.deleteFile(io, path) catch |err| if (err != error.FileNotFound) return err;
    }
};

pub const Workers = struct {
    /// One arena per worker, so steps running at once never share an allocator; the workers are `io`'s pooled threads.
    pub const Arenas = struct {
        io: std.Io,
        items: []std.heap.ArenaAllocator,
        /// Workers for `jobs` steps: at most one per core, and at least one.
        pub fn init(io: std.Io, allocator: std.mem.Allocator, jobs: usize) std.mem.Allocator.Error!Arenas {
            const items = try allocator.alloc(std.heap.ArenaAllocator, @max(@min(std.Thread.getCpuCount() catch 1, jobs), 1));

            for (items) |*arena| arena.* = .init(default_backing);

            return .{ .io = io, .items = items };
        }
        pub fn deinit(self: Arenas) void {
            for (self.items) |*arena| arena.deinit();
        }
    };
    pub fn eachIo(io: std.Io, count: usize, context: anytype) !void {
        const Context = @TypeOf(context);
        const workers = @max(@min(std.Thread.getCpuCount() catch 1, count), 1);

        const Runner = struct {
            context: Context,
            count: usize,
            next: std.atomic.Value(usize) = .init(0),
            failure: std.atomic.Value(u16) = .init(0),
            fn run(work: *@This()) void {
                while (work.failure.load(.monotonic) == 0) {
                    const index = work.next.fetchAdd(1, .monotonic);

                    if (index >= work.count) return;

                    work.context.step(index) catch |err| {
                        _ = work.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                        return;
                    };
                }
            }
        };

        var work = Runner{ .context = context, .count = count };
        var group: std.Io.Group = .init;

        for (1..workers) |_| group.async(io, Runner.run, .{&work});

        Runner.run(&work);
        group.await(io) catch {};

        const code = work.failure.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }
    pub fn each(arenas: Arenas, count: usize, context: anytype) !void {
        const Context = @TypeOf(context);

        const JobsRunner = struct {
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

        var work = JobsRunner{ .context = context, .count = count };

        return spread(arenas, &work, JobsRunner.run);
    }
    fn spread(arenas: Arenas, work: anytype, comptime run: anytype) !void {
        var group: std.Io.Group = .init;

        for (arenas.items[1..]) |*arena| group.async(arenas.io, run, .{ work, arena });

        run(work, &arenas.items[0]);
        group.await(arenas.io) catch {};

        const code = work.failure.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }
};

pub const Partition = struct {
    const genz = @import("genz");
    pub const groups = genz.zx.partition;
    pub const File = struct { path: []const u8, source: []const u8 };
    pub const Export = struct { file: []const u8, variant: []const u8 };

    pub const Module = struct {
        file: []const u8,
        name: []const u8,
        pub fn jsonStringify(self: @This(), writer: anytype) !void {
            try writer.write(.{ .name = self.name, .file = self.file });
        }
    };
};

test "DX-144: Mirror.generationFailure preserves non-OOM internal errors" {
    try std.testing.expectEqual(@as(anyerror, error.IndexOutOfBounds), Mirror.generationFailure(error.IndexOutOfBounds));
    try std.testing.expectEqual(@as(anyerror, error.InternalOverflow), Mirror.generationFailure(error.TableFull));
    try std.testing.expectEqual(@as(anyerror, error.InternalOverflow), Mirror.generationFailure(error.IntegerOverflow));
    try std.testing.expectEqual(@as(anyerror, error.InternalOverflow), Mirror.generationFailure(error.Overflow));
    try std.testing.expectEqual(@as(anyerror, error.OutOfMemory), Mirror.generationFailure(error.OutOfMemory));
}
