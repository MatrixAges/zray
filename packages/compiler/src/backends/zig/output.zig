const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");

pub const tree = struct {
    const Bundle = @import("library.zig").Bundle;
    const facade = @import("generated_execution_compiler_facade");

    pub fn write(io: std.Io, allocator: std.mem.Allocator, output: []const u8, bundle: Bundle, partitions: u32) !void {
        var tree_scratch = std.heap.ArenaAllocator.init(default_backing);

        defer tree_scratch.deinit();

        const files = try generated(tree_scratch.allocator(), &bundle, partitions);

        try Mirror.write(io, allocator, output, files);
    }

    fn generated(scratch: std.mem.Allocator, bundle: *const Bundle, partitions: u32) !Mirror.Sections {
        const entry = zx.facade.OperationWith(facade, "BootstrapTree", "bootstrap_tree", .{ .wrap_out = true });
        const TreeInput = std.meta.Child(entry.Input);
        const AssemblyInput = std.meta.Child(@FieldType(TreeInput, "assembly"));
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

        const input: TreeInput = .{
            .partitions = partitions,
            .assembly = &.{
                .inventory = &modules.bind(std.meta.Child(@FieldType(AssemblyInput, "inventory"))),
                .types = bundle.types,
                .separator = std.fs.path.sep_str,
            },
            .paths = zx.columns.pointer(@FieldType(TreeInput, "paths"), &paths),
            .bodies = zx.columns.pointer(@FieldType(TreeInput, "bodies"), &bodies),
            .companions = zx.columns.pointer(@FieldType(TreeInput, "companions"), &companions),
            .public_imports = zx.columns.pointer(@FieldType(TreeInput, "public_imports"), &public_imports),
            .signatures = bundle.signatures,
            .public = &public.bind(std.meta.Child(@FieldType(TreeInput, "public"))),
        };

        const published = (entry.executeIn(scratch, &input) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;

        try Partition.Scanning.valid(published.status);

        return shards(scratch, bundle, .{
            .head = zx.columns.slice(Mirror.FileRows, published.head),
            .functions = zx.columns.slice(Mirror.FileRows, published.functions),
        }, partitions);
    }
    pub const RawSource = struct {
        names: []const []const u8,
        sources: []const []const u8,
        exported: []const bool,
        dep_targets: []const u64,
        dep_starts: []const u64,
        dep_counts: []const u64,
    };

    pub fn extractRawSource(owned: std.mem.Allocator, ast_bundle: *const @import("genz").zx.modules.AstBundle) std.mem.Allocator.Error!RawSource {
        const prepare = zx.facade.OperationWith(facade, "TypeShardsPrepare", "type_shards_prepare", .{ .wrap_out = true });
        const AstSource = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(prepare.Input), "ast")).optional.child);
        const borrowed = ast_bundle.borrow(std.meta.Child(@FieldType(AstSource, "ast")));
        const ast = borrowed.bind();
        const source: AstSource = .{ .ast = &ast, .range_starts = ast_bundle.range_starts, .range_lens = ast_bundle.range_lens };
        var arena = std.heap.ArenaAllocator.init(default_backing);

        defer arena.deinit();

        const res = (prepare.execute(&arena, &.{ .types = null, .ast = &source }) catch return error.OutOfMemory) orelse return error.OutOfMemory;
        const names = try owned.alloc([]const u8, res.types.names.len);
        const sources = try owned.alloc([]const u8, res.types.sources.len);

        for (res.types.names, names) |n, *dst| dst.* = try owned.dupe(u8, n);
        for (res.types.sources, sources) |s, *dst| dst.* = try owned.dupe(u8, s);

        return .{ .names = names, .sources = sources, .exported = try owned.dupe(bool, res.types.exported), .dep_targets = try owned.dupe(u64, res.types.dep_targets), .dep_starts = try owned.dupe(u64, res.types.dep_starts), .dep_counts = try owned.dupe(u64, res.types.dep_counts) };
    }
    fn shards(scratch: std.mem.Allocator, bundle: *const Bundle, sections: Mirror.Sections, partitions: u32) !Mirror.Sections {
        const prepare = zx.facade.OperationWith(facade, "TypeShardsPrepare", "type_shards_prepare", .{ .wrap_out = true });
        const batch = zx.facade.OperationWith(facade, "TypeShardsBatch", "type_shards_batch", .{ .wrap_out = true });
        const finish = zx.facade.OperationWith(facade, "TypeShardsFinish", "type_shards_finish", .{ .wrap_out = true });
        const TargetRaw = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(prepare.Input), "types")).optional.child);
        const td = bundle.type_declarations orelse return error.OutOfMemory;
        const type_source: TargetRaw = .{ .names = td.names, .sources = td.sources, .exported = td.exported, .dep_targets = td.dep_targets, .dep_starts = td.dep_starts, .dep_counts = td.dep_counts };
        var prep_arena = std.heap.ArenaAllocator.init(default_backing);

        defer prep_arena.deinit();

        const prepared = (prepare.execute(&prep_arena, &.{ .types = &type_source, .ast = null }) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;
        const Row = std.meta.Child(std.meta.Elem(Mirror.FileRows));
        const shard_files = try scratch.alloc(Row, prepared.buckets.ids.len);

        {
            var batch_arena = std.heap.ArenaAllocator.init(default_backing);

            defer batch_arena.deinit();

            const batch_size = 16;
            var start: usize = 0;

            while (start < shard_files.len) {
                const end = start + @min(batch_size, shard_files.len - start);

                const rendered = (batch.execute(&batch_arena, &.{
                    .types = prepared.types,
                    .buckets = prepared.buckets,
                    .start = start,
                    .end = end,
                }) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;

                for (rendered.files, shard_files[start..end]) |file, *row| {
                    row.* = .{ .path = try scratch.dupe(u8, file.path), .source = try scratch.dupe(u8, file.source) };
                }

                start = end;

                if (start < shard_files.len) _ = batch_arena.reset(.{ .retain_with_limit = 2 << 20 });
            }
        }

        const shard_rows = try zx.columns.pointers(Mirror.FileRows, scratch, shard_files);
        var finish_arena = std.heap.ArenaAllocator.init(default_backing);

        defer finish_arena.deinit();

        const sig_source: ?TargetRaw = if (bundle.signature_declarations) |sd| .{ .names = sd.names, .sources = sd.sources, .exported = sd.exported, .dep_targets = sd.dep_targets, .dep_starts = sd.dep_starts, .dep_counts = sd.dep_counts } else null;

        const finished = (finish.execute(&finish_arena, &.{
            .types = prepared.types,
            .index = prepared.index,
            .buckets = prepared.buckets,
            .shards = zx.columns.slice(@FieldType(std.meta.Child(finish.Input), "shards"), shard_rows),
            .head = sections.head,
            .functions = sections.functions,
            .partitions = partitions,
            .signatures = if (sig_source) |*value| value else null,
            .signatures_ast = null,
        }) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;

        const head = try scratch.alloc(std.meta.Elem(Mirror.FileRows), finished.len + shard_rows.len);

        for (finished, head[0..finished.len], 0..) |file, *slot, index| {
            const prior = if (index < sections.head.len) sections.head[index] else null;
            const path_unchanged = if (prior) |row| sameStorage(file.path, row.path) else false;
            const source_unchanged = if (prior) |row| sameStorage(file.source, row.source) else false;

            if (path_unchanged and source_unchanged) {
                slot.* = prior.?;
            } else {
                const row = try scratch.create(Row);

                row.* = .{
                    .path = if (path_unchanged) prior.?.path else try scratch.dupe(u8, file.path),
                    .source = if (source_unchanged) prior.?.source else try scratch.dupe(u8, file.source),
                };

                slot.* = row;
            }
        }

        @memcpy(head[finished.len..], shard_rows);

        return .{ .head = head, .functions = sections.functions };
    }
    fn sameStorage(a: []const u8, b: []const u8) bool {
        return a.ptr == b.ptr and a.len == b.len;
    }
};

const Mirror = struct {
    const manifest_name = ".zxc-files";
    const Sections = std.meta.Child(@FieldType(std.meta.Child(zx.facade.Operation(@import("generated_execution_compiler_facade"), "BootstrapMirror", "bootstrap_mirror").Input), "sections"));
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
            var scratch = std.heap.ArenaAllocator.init(default_backing);

            defer scratch.deinit();

            const allocator = scratch.allocator();
            const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "BootstrapMirror", "bootstrap_mirror");

            const input: std.meta.Child(entry.Input) = .{
                .sections = &self.files,
                .previous = previous,
                .manifest_path = manifest_name,
                .scanned_files = null,
            };

            const plan = entry.executeIn(allocator, &input) catch |err| return generationFailure(err);

            try remove(self.io, self.directory, manifest_name);

            const output: Writer = .{ .io = self.io, .directory = self.directory };

            if (plan.files.len != 0) {
                for (plan.folders) |folder| try self.directory.createDirPath(self.io, folder);

                if (plan.files.len == 1) {
                    try output.write(plan.files[0].path, plan.files[0].source);
                } else {
                    const arenas = try Workers.Arenas.init(self.io, allocator, plan.files.len);

                    defer arenas.deinit();

                    try Workers.each(arenas, plan.files.len, &Writing{ .files = plan.files, .output = output });
                }
            }

            const remove_paths = if (plan.needs_scan and !self.initially_empty) blk: {
                var scan_input = input;
                scan_input.scanned_files = try self.listFiles(allocator);

                const trimmed = entry.executeIn(allocator, &scan_input) catch |err| return generationFailure(err);

                break :blk trimmed.remove_paths;
            } else plan.remove_paths;

            for (remove_paths) |path| try remove(self.io, self.directory, path);
            try output.write(plan.manifest.path, plan.manifest.source);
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
            error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => err,
        };
    }

    const Writer = struct {
        io: std.Io,
        directory: std.Io.Dir,
        fn write(self: *const Writer, path: []const u8, body: []const u8) !void {
            try self.directory.writeFile(self.io, .{ .sub_path = path, .data = body });
        }
    };
    const Writing = struct {
        files: @FieldType(std.meta.Child(zx.facade.Operation(@import("generated_execution_compiler_facade"), "BootstrapMirror", "bootstrap_mirror").Output), "files"),
        output: Writer,
        fn step(self: *const Writing, _: std.mem.Allocator, row: usize) !void {
            const file = self.files[row];

            try self.output.write(file.path, file.source);
        }
    };
    fn recorded(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir) !?[]const u8 {
        return directory.readFileAlloc(io, manifest_name, allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
    }

    fn remove(io: std.Io, directory: std.Io.Dir, path: []const u8) !void {
        directory.deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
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
    pub const Scanning = struct {
        pub const Error = std.mem.Allocator.Error || error{ UnterminatedImport, UnsupportedFunctionReference, MissingFunctionFile };

        pub fn valid(status: anytype) Error!void {
            return switch (status) {
                .Valid => {},
                .UnterminatedImport => error.UnterminatedImport,
                .UnsupportedFunctionReference => error.UnsupportedFunctionReference,
                .MissingFunctionFile => error.MissingFunctionFile,
            };
        }
    };

    pub const Export = struct { file: []const u8, variant: []const u8 };

    pub const Module = struct {
        file: []const u8,
        name: []const u8,
        pub fn jsonStringify(self: @This(), writer: anytype) !void {
            try writer.write(.{ .name = self.name, .file = self.file });
        }
    };
};
