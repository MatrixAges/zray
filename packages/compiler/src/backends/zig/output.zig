const std = @import("std");
const zx = @import("zx");
const Ledger = @This();
pub const available = @import("parser_options").generated_parser;
pub const manifest_read = if (available) @import("generated_output_manifest_read") else null;
pub const manifest_write = if (available) @import("generated_output_manifest_write") else null;
pub const inventory = assembly.Inventory;

pub const Input = struct {
    paths: []const []const u8,
    hashes: []const u64,
    previous_paths: []const []const u8,
    previous_hashes: []const u64,
    present: bool,
};

pub const Selection = struct { changed: []const u32, aligned: bool };

pub const Changes = struct {
    arena: std.heap.ArenaAllocator,
    value: Selection,
    pub fn deinit(self: *@This()) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn changes(workspace: std.mem.Allocator, input: Input) std.mem.Allocator.Error!Changes {
    var arena = std.heap.ArenaAllocator.init(workspace);

    errdefer arena.deinit();

    const allocator = arena.allocator();

    if (comptime !available) return .{ .arena = arena, .value = try @import("output_seed.zig").changes(allocator, input) };

    const entry = @import("generated_output_changes");
    const Fields = std.meta.Child(entry.Input);

    const fields: Fields = .{
        .paths = input.paths,
        .hashes = input.hashes,
        .previous_paths = input.previous_paths,
        .previous_hashes = input.previous_hashes,
        .present = input.present,
    };

    const result = zx.columns.invoke(entry.executeValue, allocator, &fields) catch |err| return failure(err);

    return .{ .arena = arena, .value = .{ .changed = result.changed, .aligned = result.aligned } };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid generated file ledger"),
    };
}

pub const tree = struct {
    const genz = @import("genz");
    const partition = @import("partition.zig");
    const planning = @import("partition/build.zig");
    const Bundle = @import("library.zig").Bundle;
    const File = partition.File;

    pub fn write(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, output: []const u8, bundle: Bundle, partitions: u32) !void {
        const groups = try inventory.group(allocator, bundle.modules);
        const prepared = try assembly.prepare(allocator, &bundle, groups, partitions != 0);
        var scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();

        const functions = functions: {
            var frame: Frame = .{
                .io = io,
                .allocator = allocator,
                .workspace = workspace,
                .scratch = scratch.allocator(),
                .bundle = &bundle,
                .tree = prepared,
                .functions = groups.functions,
                .partitions = partitions,
            };

            if (comptime available) {
                try Execution.run(&frame);
            } else {
                for (0..bundle.public_modules.len) |index| try frame.adapter(index);
                if (partitions != 0) try frame.originals();
                try frame.root(partitions != 0);
                if (partitions != 0) try frame.place();
            }

            break :functions frame.functions;
        };

        try Mirror.write(io, allocator, workspace, output, .{ .head = prepared.files, .functions = functions });
    }

    const Execution = struct {
        const entry = @import("generated_bootstrap_tree");
        const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

        const Host = struct {
            frame: *Frame,
            store_0: *Store,
            pub fn commit(self: *Host, pending: anytype) anyerror!void {
                const operation = pending.store_0 orelse return;
                const frame = self.frame;

                switch (operation.step) {
                    .Adapter => try frame.adapter(@intCast(operation.row.?)),
                    .Originals => try frame.originals(),
                    .Root => try frame.root(frame.partitions != 0),
                    .Place => try frame.place(),
                }

                self.store_0.* = operation;
            }
        };
        fn run(frame: *Frame) !void {
            var operation: Store = &.{ .step = .Root, .row = null };
            var host: Host = .{ .frame = frame, .store_0 = &operation };

            const input: std.meta.Child(entry.Input) = .{
                .partitioned = frame.partitions != 0,
                .public_count = frame.bundle.public_modules.len,
            };

            try entry.executeIn(frame.scratch, &input, &host);
        }
    };

    const Frame = struct {
        io: std.Io,
        allocator: std.mem.Allocator,
        workspace: std.mem.Allocator,
        scratch: std.mem.Allocator,
        bundle: *const Bundle,
        tree: assembly.Assembly,
        functions: []const File,
        partitions: u32,
        original: partition.layout.FunctionFiles = undefined,
        fn adapter(self: *const Frame, index: usize) !void {
            const module = &self.bundle.public_modules[index];

            self.tree.files[self.tree.sections.adapters + index].source = try genz.host.bootstrapReexports(self.allocator, self.workspace, .{
                .member = module.name,
                .value_entry = module.value_entry,
                .state_entry = module.state_entry,
                .allocator_entry = module.allocator_entry,
                .pending_entry = module.pending_entry,
                .constant_only = module.constant_only,
            });
        }
        fn originals(self: *Frame) !void {
            const slots = self.tree.sections;
            self.original = try inventory.originals(self.allocator, self.scratch, self.functions, self.tree.files[slots.originals..slots.original_root]);
            self.tree.files[slots.original_root].source = try partition.indexedRoot(self.allocator, self.workspace, self.original, null);
        }

        fn root(self: *const Frame, partitioned: bool) !void {
            self.tree.files[self.tree.sections.root].source = try partition.rootBacked(self.allocator, self.workspace, self.tree.modules, partitioned);
        }
        fn place(self: *Frame) !void {
            const slots = self.tree.sections;
            self.functions = try planning.plan(self.io, self.allocator, self.workspace, self.scratch, self.functions, self.original, self.tree.files[slots.support..slots.signatures], self.partitions);
        }
    };
};

pub const assembly = struct {
    const memory = zx.memory;
    const File = @import("partition.zig").File;
    const Module = @import("partition.zig").Module;
    const Bundle = @import("library.zig").Bundle;
    const seed = @import("output/assembly_seed.zig");
    const settings = if (available) @import("generated_output_assembly_constants").@"zx.constants" else seed;
    pub const hash_batch = settings.hash_batch;
    pub const Counts = struct { public_count: usize, support_count: usize, function_count: usize, partitioned: bool };

    pub const Sections = struct {
        adapters: usize,
        support: usize,
        public_files: usize,
        signatures: usize,
        originals: usize,
        original_root: usize,
        root: usize,
        length: usize,
    };
    pub const Assembly = struct {
        files: []File,
        modules: []Module,
        sections: Sections,
    };
    pub fn prepare(allocator: std.mem.Allocator, bundle: *const Bundle, groups: Inventory.Groups, partitioned: bool) !Assembly {
        const public_count = bundle.public_modules.len;

        if (comptime !available) {
            const counts: Counts = .{ .public_count = public_count, .support_count = groups.support.len, .function_count = groups.functions.len, .partitioned = partitioned };
            const sections = seed.positions(counts);

            const prepared: Assembly = .{
                .files = try allocator.alloc(File, sections.length),
                .modules = try allocator.alloc(Module, public_count),
                .sections = sections,
            };

            try seed.fill(allocator, bundle, groups.support, prepared, partitioned);

            return prepared;
        }

        const entry = @import("generated_output_assembly");
        const Request = std.meta.Child(entry.Input);
        const support = memory.borrowReadFields(.{ .paths = "path", .bodies = "source" }, groups.support);
        const public_paths = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const public_bodies = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, bundle.public_modules);
        const public_names = memory.borrowTextColumn("name", bundle.public_modules);

        const input: Request = .{
            .partitioned = partitioned,
            .function_count = groups.functions.len,
            .public = &.{
                .paths = @ptrCast(&public_paths),
                .bodies = @ptrCast(&public_bodies),
                .count = public_count,
                .names = @ptrCast(&public_names),
            },
            .support = &support.bind(std.meta.Child(@FieldType(Request, "support"))),
            .types = bundle.types,
            .signatures = bundle.signatures orelse "",
        };

        const output = try entry.executeIn(allocator, &input);
        const sections = sectionFields(Sections, output.sections);
        const files = try allocator.alloc(File, sections.length);
        const modules = try allocator.alloc(Module, public_count);

        files[0] = .{ .path = output.types_file.path, .source = output.types_file.source };
        files[sections.root].path = output.root_path;

        for (output.adapters, files[sections.adapters..][0..output.adapters.len]) |path, *slot| {
            slot.path = path;
        }

        for (output.public_files, files[sections.public_files..][0..output.public_files.len]) |item, *slot| {
            slot.* = .{ .path = item.path, .source = item.source };
        }

        for (output.modules, modules) |item, *slot| {
            slot.* = .{ .name = item.name, .file = item.file };
        }

        for (output.support, files[sections.support..][0..output.support.len]) |item, *slot| {
            slot.* = .{ .path = item.path, .source = item.source };
        }

        if (partitioned) {
            const signatures_file = output.signatures_file.?;

            files[sections.signatures] = .{ .path = signatures_file.path, .source = signatures_file.source };
            files[sections.original_root].path = output.original_root_path.?;
        }

        return .{ .files = files, .modules = modules, .sections = sections };
    }
    fn sectionFields(comptime Target: type, source: anytype) Target {
        var result: Target = undefined;

        inline for (@typeInfo(Target).@"struct".field_names) |name| @field(result, name) = @intCast(@field(source, name));

        return result;
    }
    pub const Inventory = struct {
        const ModuleFile = @import("modules.zig").File;
        const FunctionFiles = @import("partition.zig").layout.FunctionFiles;
        pub const Groups = struct { functions: []File, support: []File };

        pub fn group(allocator: std.mem.Allocator, modules: []const ModuleFile) !Groups {
            const files = try allocator.alloc(File, modules.len);

            errdefer allocator.free(files);

            const count = if (comptime available) try split(allocator, modules, files) else seedSplit(modules, files);

            return .{ .functions = files[0..count], .support = files[count..] };
        }
        fn split(allocator: std.mem.Allocator, modules: []const ModuleFile, files: []File) !usize {
            const entry = @import("generated_output_inventory");
            const source = memory.borrowReadFields(.{ .names = "name", .bodies = "source" }, modules);
            const Request = std.meta.Child(entry.Input);
            var input: Request = undefined;

            source.fill(&input);

            input.length = modules.len;

            const grouped = try entry.executeIn(allocator, &input);

            for (grouped.functions, files[0..grouped.functions.len]) |item, *slot| {
                slot.* = .{ .path = item.path, .source = item.source };
            }

            for (grouped.support, files[grouped.functions.len..]) |item, *slot| {
                slot.* = .{ .path = item.path, .source = item.source };
            }

            return grouped.functions.len;
        }
        fn seedSplit(modules: []const ModuleFile, files: []File) usize {
            const prefix = "zxc_module_";
            var count: usize = 0;

            for (modules) |module| count += @intFromBool(std.mem.startsWith(u8, module.name, prefix));

            var function: usize = 0;
            var support = count;

            for (modules) |module| {
                const file: File = .{ .path = module.name, .source = module.source };

                if (std.mem.startsWith(u8, module.name, prefix)) {
                    files[function] = file;

                    function += 1;
                } else {
                    files[support] = file;
                    support += 1;
                }
            }

            return count;
        }
        pub fn originals(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: []const File, files: []File) !FunctionFiles {
            if (comptime !available) {
                const function_paths = try workspace.alloc([]const u8, functions.len);
                const function_names = try workspace.alloc([]const u8, functions.len);
                const function_sizes = try workspace.alloc(u64, functions.len);

                for (functions, files, function_paths, function_names, function_sizes) |function, *file, *path, *name, *size| {
                    path.* = function.path;
                    name.* = std.fs.path.stem(function.path);
                    size.* = function.source.len;
                    file.* = .{ .path = try std.fs.path.join(allocator, &.{ "original", function.path }), .source = function.source };
                }

                return .{ .paths = function_paths, .names = function_names, .sizes = function_sizes };
            }

            const entry = @import("generated_output_originals");
            const source = memory.borrowReadFields(.{ .names = "path", .bodies = "source" }, functions);
            const Request = std.meta.Child(entry.Input);
            var input: Request = undefined;

            source.fill(&input);

            input.length = functions.len;
            input.separator = std.fs.path.sep_str;

            const result = try entry.executeIn(allocator, &input);

            for (result.files, files) |item, *slot| {
                slot.* = .{ .path = item.path, .source = item.source };
            }

            return .{
                .paths = try workspace.dupe([]const u8, result.paths),
                .names = try workspace.dupe([]const u8, result.names),
                .sizes = try workspace.dupe(u64, result.sizes),
            };
        }
    };
};

const Mirror = struct {
    const memory = zx.memory;
    const parallel = @import("output/parallel.zig");
    const File = @import("partition.zig").File;
    const file_manifest = @import("output/manifest.zig");
    const manifest_name = file_manifest.name;
    const stamp_name = @import("../../inputs/generation.zig").stamp_name;

    /// Publishes a generated tree while preserving unchanged files and their timestamps.
    pub fn write(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, output: []const u8, files: Files) !void {
        const cwd = std.Io.Dir.cwd();

        try cwd.createDirPath(io, output);

        var directory = try cwd.openDir(io, output, .{ .iterate = true });

        defer directory.close(io);

        var frame: Frame = .{
            .io = io,
            .allocator = allocator,
            .workspace = workspace,
            .directory = directory,
            .files = files,
            .previous = try recorded(io, allocator, directory),
            .manifest = .init(allocator),
        };

        defer frame.deinit();

        try remove(io, directory, manifest_name);
        try frame.hash();
        if (comptime Ledger.available) return frame.publish();
        try frame.compare();

        const changed = frame.selected.?.value.changed;

        if (changed.len != 0) try frame.parentsSeed();
        try frame.writeChanged(changed);
        if (!frame.selected.?.value.aligned) try frame.trimSeed();
        try frame.commit();
    }

    const Frame = struct {
        io: std.Io,
        allocator: std.mem.Allocator,
        workspace: std.mem.Allocator,
        directory: std.Io.Dir,
        files: Files,
        previous: ?file_manifest.Listed,
        manifest: std.Io.Writer.Allocating,
        arenas: ?parallel.Arenas = null,
        hashing: Hashing = undefined,
        selected: ?Ledger.Changes = null,
        fn publish(self: *Frame) !void {
            try self.prepareManifest();

            var scratch = std.heap.ArenaAllocator.init(self.workspace);

            defer scratch.deinit();

            const allocator = scratch.allocator();
            const entry = @import("generated_bootstrap_mirror");
            const Request = std.meta.Child(entry.Input);
            const Trimming = std.meta.Child(@typeInfo(@FieldType(Request, "trimming")).optional.child);

            var input: Request = .{
                .paths = self.hashing.paths,
                .path_bytes = self.hashing.paths,
                .hashes = self.hashing.hashes,
                .previous_bytes = if (self.previous) |previous| previous.paths else &.{},
                .previous_hashes = if (self.previous) |previous| previous.hashes else &.{},
                .present = self.previous != null,
                .trimming = null,
            };

            const plan = entry.executeIn(allocator, &input) catch |err| return generationFailure(err);

            for (plan.folders) |folder| try self.directory.createDirPath(self.io, folder);
            if (plan.changed.len != 0) try self.writeChanged(plan.changed);

            if (plan.prune != .None) {
                const trimming: Trimming = .{
                    .files = switch (plan.prune) {
                        .None => unreachable,
                        .Manifest => self.previous.?.paths,
                        .Directory => try self.listFiles(allocator),
                    },
                    .prune = plan.prune,
                };

                input.trimming = &trimming;

                const cleanup = entry.executeIn(allocator, &input) catch |err| return generationFailure(err);

                for (cleanup.stale) |path| try remove(self.io, self.directory, path);
            }

            try self.commit();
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
        fn deinit(self: *Frame) void {
            if (self.selected) |*selected| selected.deinit();
            if (self.arenas) |arenas| arenas.deinit();
        }
        fn hash(self: *Frame) !void {
            const count = self.files.len();
            const arenas = try parallel.Arenas.init(self.io, self.allocator, count);

            self.arenas = arenas;

            self.hashing = .{
                .files = self.files,
                .paths = try self.allocator.alloc([]const u8, count),
                .hashes = try self.allocator.alloc(u64, count),
            };

            const head_blocks = blocks(self.files.head);
            const batch_count = head_blocks + blocks(self.files.functions);

            if (comptime Ledger.available) {
                try self.hashing.publish(arenas, head_blocks, batch_count);
            } else {
                try parallel.eachSeed(arenas, batch_count, &self.hashing);
            }

            try self.manifest.writer.ensureUnusedCapacity(count * 64);
        }
        fn compare(self: *Frame) !void {
            const paths = self.hashing.paths;
            const hashes = self.hashing.hashes;
            const previous = self.previous;

            self.selected = try Ledger.changes(self.workspace, .{
                .paths = paths,
                .hashes = hashes,
                .previous_paths = if (previous) |known| known.paths else &.{},
                .previous_hashes = if (previous) |known| known.hashes else &.{},
                .present = previous != null,
            });

            try self.prepareManifest();
        }
        fn prepareManifest(self: *Frame) !void {
            try file_manifest.write(Ledger.manifest_write, self.workspace, &self.manifest.writer, self.hashing.paths, self.hashing.hashes);
        }
        fn parentsSeed(self: *Frame) !void {
            var temporary = std.heap.ArenaAllocator.init(self.workspace);

            defer temporary.deinit();

            const folders = try @import("output_seed.zig").parents(temporary.allocator(), self.hashing.paths, self.selected.?.value.changed);

            for (folders) |folder| try self.directory.createDirPath(self.io, folder);
        }
        fn writeChanged(self: *Frame, changed: []const u32) !void {
            const output: Writer = .{ .io = self.io, .directory = self.directory };

            if (comptime !Ledger.available) return parallel.eachSeed(self.arenas.?, changed.len, &SeedWriting{ .output = output, .files = self.files, .changed = changed });

            var columns: FileColumns = undefined;
            const view = columns.bind(self.files);

            try parallel.eachWrite(self.arenas.?, .{
                .count = changed.len,
                .hash = null,
                .scan = null,
                .write = &.{ .sections = &view, .changed = changed },
            }, self.directory);
        }
        fn trimSeed(self: *Frame) !void {
            var scratch = std.heap.ArenaAllocator.init(self.workspace);

            defer scratch.deinit();

            const temporary = scratch.allocator();
            const wanted = try @import("output_seed.zig").wanted(temporary, self.hashing.paths);

            if (self.previous) |known| {
                var rows: std.ArrayList(u32) = .empty;

                for (known.paths, 0..) |path, row| {
                    if (!wanted.contains(path)) try rows.append(temporary, @intCast(row));
                }

                for (rows.items) |row| try remove(self.io, self.directory, known.paths[row]);

                return;
            }

            var walker = try self.directory.walk(self.allocator);
            var stale: std.ArrayList([]const u8) = .empty;

            defer walker.deinit();

            while (try walker.next(self.io)) |entry| {
                if (entry.kind != .file or std.mem.eql(u8, entry.path, stamp_name) or wanted.contains(entry.path)) continue;
                try stale.append(self.allocator, try self.allocator.dupe(u8, entry.path));
            }

            for (stale.items) |path| try remove(self.io, self.directory, path);
        }
        fn commit(self: *Frame) !void {
            try self.directory.writeFile(self.io, .{ .sub_path = manifest_name, .data = self.manifest.written() });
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
    const SeedWriting = struct {
        output: Writer,
        files: Files,
        changed: []const u32,
        pub fn step(self: *const SeedWriting, _: std.mem.Allocator, index: usize) !void {
            const file = self.files.at(self.changed[index]);

            try self.output.write(file.path, file.source);
        }
    };
    pub const Files = struct {
        head: []const File,
        functions: []const File,
        inline fn len(self: Files) usize {
            return self.head.len + self.functions.len;
        }
        inline fn at(self: Files, index: usize) File {
            return if (index < self.head.len) self.head[index] else self.functions[index - self.head.len];
        }
    };
    fn blocks(files: []const File) usize {
        return std.math.divCeil(usize, files.len, Ledger.assembly.hash_batch) catch unreachable;
    }

    /// Projects the paths and hashes from each section in batches, without merging the sections.
    const Hashing = struct {
        files: Files,
        paths: [][]const u8,
        hashes: []u64,
        fn publish(self: *Hashing, arenas: parallel.Arenas, head_blocks: usize, count: usize) !void {
            var columns: FileColumns = undefined;
            const view = columns.bind(self.files);

            try parallel.eachHash(arenas, .{
                .count = count,
                .scan = null,
                .write = null,
                .hash = &.{
                    .sections = &view,
                    .head_blocks = head_blocks,
                },
            }, .{
                .paths = self.paths,
                .hashes = self.hashes,
            });
        }
        pub fn step(self: *const Hashing, _: std.mem.Allocator, index: usize) !void {
            const head_blocks = blocks(self.files.head);

            if (index < head_blocks) {
                self.mark(self.files.head, 0, index);
            } else {
                self.mark(self.files.functions, self.files.head.len, index - head_blocks);
            }
        }

        fn mark(self: *const Hashing, files: []const File, output: usize, index: usize) void {
            const start = index * Ledger.assembly.hash_batch;
            const end = @min(start + Ledger.assembly.hash_batch, files.len);

            for (files[start..end], self.paths[output + start .. output + end], self.hashes[output + start .. output + end]) |file, *path, *hash| {
                path.* = file.path;
                hash.* = zx.bytes.hash(0, file.source);
            }
        }
    };
    const FileColumns = struct {
        const Hash = if (Ledger.available) std.meta.Child(@typeInfo(@FieldType(parallel.Request, "hash")).optional.child) else void;
        const View = if (Ledger.available) std.meta.Child(@FieldType(Hash, "sections")) else void;
        const Source = if (Ledger.available) std.meta.Child(@FieldType(View, "head")) else void;
        const fields = .{ .paths = "path", .bodies = "source" };
        const Columns = @TypeOf(memory.borrowReadFields(fields, @as([]const File, &.{})));
        head_columns: Columns,
        function_columns: Columns,
        head: Source,
        functions: Source,
        fn bind(self: *FileColumns, files: Files) View {
            self.head_columns = memory.borrowReadFields(fields, files.head);
            self.function_columns = memory.borrowReadFields(fields, files.functions);
            self.head = self.head_columns.bind(Source);
            self.functions = self.function_columns.bind(Source);

            return .{ .head = &self.head, .functions = &self.functions };
        }
    };
    fn recorded(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir) !?file_manifest.Listed {
        const text = directory.readFileAlloc(io, manifest_name, allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        return try file_manifest.list(Ledger.manifest_read, allocator, text);
    }
    fn remove(io: std.Io, directory: std.Io.Dir, path: []const u8) !void {
        directory.deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
};
