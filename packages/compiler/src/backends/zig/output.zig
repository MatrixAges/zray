const std = @import("std");
const zx = @import("zx");
const Ledger = @This();
pub const available = @import("parser_options").generated_parser;
pub const manifest_read = if (available) @import("generated_output_manifest_read") else null;
pub const inventory = assembly.Inventory;
pub const ManifestEntries = struct { paths: []const []const u8, hashes: []const u64 };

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
    const result = zx.columns.invoke(entry.executeValue, allocator, &input) catch |err| return failure(err);

    return .{ .arena = arena, .value = .{ .changed = result.changed, .aligned = result.aligned } };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid generated file ledger"),
    };
}

pub fn renderModule(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime Module: type, output: anytype) std.mem.Allocator.Error![]u8 {
    const genz = @import("genz");

    if (comptime genz.render_module.available) return genz.render_module.render(allocator, workspace, Module, output);

    const builder = try genz.Builder.init(workspace);

    genz.import_module.appendBorrowed(workspace, builder.nodes, Module, output) catch |err| return renderFailure(err);

    const first: usize = if (@hasField(Module, "first")) output.first else 0;
    const end = builder.nodes.declaration_rows.tags.items.len;
    const declarations = try workspace.alloc(genz.node.Declaration, end - first);

    for (declarations, first..end) |*declaration, row| declaration.* = try builder.nodes.materializeDeclaration(workspace, @intCast(row));

    return genz.render(allocator, builder.nodes, declarations);
}

fn renderFailure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid generated module AST"),
    };
}

pub const tree = struct {
    const genz = @import("genz");
    const partition = Partition;
    const Bundle = @import("library.zig").Bundle;
    const File = partition.File;

    pub fn write(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, output: []const u8, bundle: Bundle, partitions: u32) !void {
        const prepared = try assembly.prepare(allocator, &bundle, partitions != 0);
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
                .functions = prepared.functions,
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
                    .Render => frame.tree.files[operation.row.?].source = try std.mem.concat(frame.allocator, u8, operation.chunks orelse return error.OutOfMemory),
                    .Place => try frame.place(),
                }

                self.store_0.* = operation;
            }
        };
        fn run(frame: *Frame) !void {
            var operation: Store = &.{ .step = .Render, .row = null, .chunks = null };
            var host: Host = .{ .frame = frame, .store_0 = &operation };

            const modules = zx.memory.borrowReadFields(.{
                .member = "name",
                .value_entry = "value_entry",
                .state_entry = "state_entry",
                .allocator_entry = "allocator_entry",
                .pending_entry = "pending_entry",
                .constant_only = "constant_only",
            }, frame.bundle.public_modules);

            const input: std.meta.Child(entry.Input) = .{
                .partitioned = frame.partitions != 0,
                .public = &modules.bind(std.meta.Child(@FieldType(std.meta.Child(entry.Input), "public"))),
                .adapter_first = frame.tree.sections.adapters,
                .modules = try zx.columns.pointers(@FieldType(std.meta.Child(entry.Input), "modules"), frame.scratch, frame.tree.modules),
                .original = if (frame.tree.original) |original| &.{ .paths = original.paths, .names = original.names, .callees = null } else null,
                .root = frame.tree.sections.root,
                .original_root = frame.tree.sections.original_root,
            };

            entry.executeIn(frame.scratch, &input, &host) catch |err| return Mirror.generationFailure(err);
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
            const modules = try inventory.originals(self.allocator, self.scratch, self.functions, self.tree.files[slots.originals..slots.original_root]);
            self.tree.files[slots.original_root].source = try @import("partition_seed.zig").root(self.allocator, modules, false);
        }

        fn root(self: *const Frame, partitioned: bool) !void {
            self.tree.files[self.tree.sections.root].source = try @import("partition_seed.zig").root(self.allocator, self.tree.modules, partitioned);
        }
        fn place(self: *Frame) !void {
            const slots = self.tree.sections;

            self.functions = try partition.planFiles(self.io, self.allocator, self.workspace, self.scratch, self.functions, if (comptime available) self.tree.original.? else .{ .paths = &.{}, .names = &.{}, .sizes = &.{} }, self.tree.files[slots.support..slots.signatures], self.partitions);
        }
    };
};

pub const assembly = struct {
    const memory = zx.memory;
    const File = Partition.File;
    const Module = Partition.Module;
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
        functions: []File,
        sections: Sections,
        original: ?Partition.layout.FunctionFiles = null,
    };
    pub fn prepare(allocator: std.mem.Allocator, bundle: *const Bundle, partitioned: bool) !Assembly {
        const public_count = bundle.public_modules.len;

        if (comptime !available) {
            const groups = try Inventory.seedGroup(allocator, bundle.modules);
            const counts: Counts = .{ .public_count = public_count, .support_count = groups.support.len, .function_count = groups.functions.len, .partitioned = partitioned };
            const sections = seed.positions(counts);

            const prepared: Assembly = .{
                .files = try allocator.alloc(File, sections.length),
                .modules = try allocator.alloc(Module, public_count),
                .functions = groups.functions,
                .sections = sections,
            };

            try seed.fill(allocator, bundle, groups.support, prepared, partitioned);

            return prepared;
        }

        const entry = @import("generated_output_assembly");
        const Request = std.meta.Child(entry.Input);
        const modules = memory.borrowReadFields(.{ .names = "name", .bodies = "source" }, bundle.modules);
        const public_paths = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const public_bodies = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, bundle.public_modules);
        const public_names = memory.borrowTextColumn("name", bundle.public_modules);
        const companions = memory.borrowTextColumn("state_companion", bundle.public_modules);

        const input: Request = .{
            .partitioned = partitioned,
            .public = &.{
                .paths = @ptrCast(&public_paths),
                .bodies = @ptrCast(&public_bodies),
                .count = public_count,
                .names = @ptrCast(&public_names),
                .companions = @ptrCast(&companions),
            },
            .inventory = &modules.bind(std.meta.Child(@FieldType(Request, "inventory"))),
            .types = bundle.types,
            .signatures = bundle.signatures orelse "",
            .separator = std.fs.path.sep_str,
        };

        const output = try entry.executeIn(allocator, &input);

        return .{
            .files = try zx.columns.bridge([]File, allocator, output.files),
            .modules = try zx.columns.bridge([]Module, allocator, output.modules),
            .functions = try zx.columns.bridge([]File, allocator, output.functions),
            .sections = sectionFields(Sections, output.sections),
            .original = if (output.original) |columns| zx.columns.view(Partition.layout.FunctionFiles, columns) else null,
        };
    }
    fn sectionFields(comptime Target: type, source: anytype) Target {
        var result: Target = undefined;

        inline for (@typeInfo(Target).@"struct".field_names) |name| @field(result, name) = @intCast(@field(source, name));

        return result;
    }
    pub const Inventory = struct {
        const ModuleFile = @import("modules.zig").File;
        const Groups = struct { functions: []File, support: []File };

        fn seedGroup(allocator: std.mem.Allocator, modules: []const ModuleFile) !Groups {
            const files = try allocator.alloc(File, modules.len);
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

            return .{ .functions = files[0..count], .support = files[count..] };
        }
        fn originals(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: []const File, files: []File) ![]Module {
            const modules = try workspace.alloc(Module, functions.len);

            for (functions, files, modules) |function, *file, *module| {
                module.* = .{ .name = std.fs.path.stem(function.path), .file = function.path };
                file.* = .{ .path = try std.fs.path.join(allocator, &.{ "original", function.path }), .source = function.source };
            }

            return modules;
        }
    };
};

const Mirror = struct {
    const memory = zx.memory;
    const parallel = Workers;
    const File = Partition.File;
    const seed = @import("output_seed.zig");
    const manifest_name = ".zxc-files";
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
        };

        defer frame.deinit();

        try remove(io, directory, manifest_name);
        try frame.hash();
        if (comptime Ledger.available) return frame.publish();
        try frame.compare();

        var manifest = std.Io.Writer.Allocating.init(allocator);

        defer manifest.deinit();

        try manifest.writer.ensureUnusedCapacity(frame.hashing.paths.len * 64);
        try seed.writeManifest(&manifest.writer, frame.hashing.paths, frame.hashing.hashes);

        const changed = frame.selected.?.value.changed;

        if (changed.len != 0) try frame.parentsSeed();
        try frame.writeChanged(changed);
        if (!frame.selected.?.value.aligned) try frame.trimSeed();
        try frame.commit(manifest.written());
    }

    const Frame = struct {
        io: std.Io,
        allocator: std.mem.Allocator,
        workspace: std.mem.Allocator,
        directory: std.Io.Dir,
        files: Files,
        previous: ?ManifestEntries,
        arenas: ?parallel.Arenas = null,
        hashing: Hashing = undefined,
        selected: ?Ledger.Changes = null,
        fn publish(self: *Frame) !void {
            var scratch = std.heap.ArenaAllocator.init(self.workspace);

            defer scratch.deinit();

            const allocator = scratch.allocator();
            const entry = Publication.entry;

            const input: std.meta.Child(entry.Input) = .{
                .paths = self.hashing.paths,
                .path_bytes = self.hashing.paths,
                .hashes = self.hashing.hashes,
                .previous = if (self.previous) |previous| &.{ .paths = previous.paths, .path_bytes = previous.paths, .hashes = previous.hashes } else null,
            };

            var operation: Publication.Store = &.{
                .step = .Write,
                .folders = null,
                .changed = null,
                .paths = &.{},
                .manifest = null,
            };

            var effects: Publication = .{ .frame = self, .allocator = allocator, .store_0 = &operation };

            entry.executeIn(allocator, &input, &effects) catch |err| return generationFailure(err);
        }
        const Publication = struct {
            const entry = @import("generated_bootstrap_mirror");
            const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
            const Operation = std.meta.Child(Store);
            frame: *Frame,
            allocator: std.mem.Allocator,
            store_0: *Store,
            listing: Operation = undefined,
            pub fn commit(self: *Publication, pending: entry.zx_pending) anyerror!void {
                const operation = pending.store_0 orelse return;
                const frame = self.frame;

                switch (operation.step) {
                    .Write => {
                        for (operation.folders.?) |folder| try frame.directory.createDirPath(frame.io, folder);
                        try frame.writeChanged(operation.changed.?);
                    },
                    .List => {
                        self.listing = operation.*;
                        self.listing.paths = try frame.listFiles(self.allocator);
                        self.store_0.* = &self.listing;

                        return;
                    },
                    .Remove => for (operation.paths) |path| try remove(frame.io, frame.directory, path),
                    .Commit => try frame.commit(operation.manifest.?),
                }

                self.store_0.* = operation;
            }
        };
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
                try parallel.each(arenas, batch_count, &self.hashing);
            }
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
        }
        fn parentsSeed(self: *Frame) !void {
            var temporary = std.heap.ArenaAllocator.init(self.workspace);

            defer temporary.deinit();

            const folders = try @import("output_seed.zig").parents(temporary.allocator(), self.hashing.paths, self.selected.?.value.changed);

            for (folders) |folder| try self.directory.createDirPath(self.io, folder);
        }
        fn writeChanged(self: *Frame, changed: []const u32) !void {
            const output: Writer = .{ .io = self.io, .directory = self.directory };

            if (comptime !Ledger.available) return parallel.each(self.arenas.?, changed.len, &SeedWriting{ .output = output, .files = self.files, .changed = changed });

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
        fn commit(self: *Frame, manifest: []const u8) !void {
            try self.directory.writeFile(self.io, .{ .sub_path = manifest_name, .data = manifest });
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
    fn recorded(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir) !?ManifestEntries {
        const text = directory.readFileAlloc(io, manifest_name, allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        if (comptime !Ledger.available) return try seed.readManifest(allocator, text);

        const listed = try Ledger.manifest_read.executeValue(allocator, &.{ .text = text });

        return .{ .paths = listed.paths, .hashes = listed.hashes };
    }
    fn remove(io: std.Io, directory: std.Io.Dir, path: []const u8) !void {
        directory.deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
};

pub const Workers = struct {
    const generation = Partition;
    const Scanning = generation.Scanning;
    const generated = @import("parser_options").generated_parser;
    const worker = if (generated) @import("generated_bootstrap_output_worker") else void;
    const WorkerInput = if (generated) std.meta.Child(worker.Input) else void;
    const Jobs = if (generated) @FieldType(Partition.Publication.Placement, "jobs") else void;
    const ScanBatch = if (generated) std.meta.Elem(@FieldType(Partition.Publication.Operation, "scan_result")) else void;
    pub const Request = if (generated) std.meta.Child(@FieldType(WorkerInput, "jobs")) else void;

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
        columns: generation.layout.FunctionFiles,
        jobs: Jobs,
        files: []generation.File,
        pub fn step(self: *const Rendering, _: std.mem.Allocator, row: usize) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

            defer arena.deinit();

            const outputs = (zx.columns.invoke(@import("generated_partition_render_job").executeValue, arena.allocator(), &.{
                .job = self.jobs[row],
                .paths = self.columns.paths,
                .names = self.columns.names,
            }) catch |err| return renderFailure(err)) orelse return error.OutOfMemory;

            for (outputs) |file| self.files[file.destination].source = try std.mem.concat(self.owner, u8, file.chunks);
        }
    };
    pub fn eachWrite(arenas: Arenas, request: Request, directory: std.Io.Dir) !void {
        var work: Work = .{ .request = request, .write = .{ .io = arenas.io, .directory = directory } };

        return each(arenas, @intCast(work.request.count), &work);
    }
    pub fn eachHash(arenas: Arenas, request: Request, hash_output: HashOutput) !void {
        var work: Work = .{ .request = request, .hash_output = hash_output };

        return each(arenas, @intCast(work.request.count), &work);
    }
    const Work = struct {
        request: Request,
        hash_output: ?HashOutput = null,
        scan_output: ?[]ScanBatch = null,
        write: ?struct { io: std.Io, directory: std.Io.Dir } = null,
        fn step(self: *const Work, allocator: std.mem.Allocator, row: usize) !void {
            const input: WorkerInput = .{
                .jobs = &self.request,
                .row = row,
            };

            const outcome = worker.executeIn(allocator, &input) catch |err| return Scanning.failure(err);

            if (outcome.file) |file| {
                const target = self.write.?;

                try target.directory.writeFile(target.io, .{ .sub_path = file.path, .data = file.body });
            }

            if (self.hash_output) |output| if (outcome.marked) |marked| {
                const start: usize = @intCast(marked.offset);

                @memcpy(output.paths[start..][0..marked.paths.len], marked.paths);
                @memcpy(output.hashes[start..][0..marked.hashes.len], marked.hashes);
            };

            if (outcome.scanned) |scanned| {
                try Scanning.valid(scanned.status);

                self.scan_output.?[row] = zx.columns.slice(ScanBatch, scanned.rows);
            }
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
    pub const layout = struct {
        pub const available = @import("parser_options").generated_parser;

        pub const FunctionFiles = struct {
            paths: []const []const u8,
            names: []const []const u8,
            sizes: []const u64,
        };
    };
    pub const File = struct { path: []const u8, source: []const u8 };
    pub const demand = @import("partition/demand_seed.zig");
    pub const Scanning = struct {
        const generated = @import("parser_options").generated_parser;
        pub const batch_size = 8;
        const Index = zx.bytes.Map(u32);
        const Self = @This();
        pub const References = struct { callees: []const u32, variants: []const []const u8 };
        pub const Error = std.mem.Allocator.Error || error{ UnterminatedImport, UnsupportedFunctionReference, MissingFunctionFile };
        pub const Columns = struct {
            callees: [][]const u32,
            variants: [][]const []const u8,
            inline_names: ?[][]const []const u8 = null,
            pub fn allocate(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Columns {
                const callees = try allocator.alloc([]const u32, count);

                errdefer allocator.free(callees);

                const variants = try allocator.alloc([]const []const u8, count);

                errdefer allocator.free(variants);

                return .{
                    .callees = callees,
                    .variants = variants,
                    .inline_names = try allocator.alloc([]const []const u8, count),
                };
            }
            pub fn range(self: Columns, first: usize, end: usize) Columns {
                return .{
                    .callees = self.callees[first..end],
                    .variants = self.variants[first..end],
                    .inline_names = if (self.inline_names) |names| names[first..end] else null,
                };
            }
        };
        index: Index,
        pub fn init(allocator: std.mem.Allocator, paths: []const []const u8) Error!Self {
            if (comptime !generated) {
                var index: Index = .empty;

                try index.ensureTotalCapacity(allocator, @intCast(paths.len));
                for (paths, 0..) |path, position| index.putAssumeCapacity(path, @intCast(position));

                return .{ .index = index };
            }

            @compileError("Native path indexing is only used by the seed compiler");
        }
        pub fn scanSeed(self: *const Self, allocator: std.mem.Allocator, files: anytype, output: Columns) Error!void {
            if (comptime generated) @compileError("Partition scan seed cannot run in a generated compiler");

            const seed = @import("partition/scanning_seed.zig");

            for (files, output.callees, output.variants, 0..) |file, *callees, *variants, row| {
                const reference = try seed.references(allocator, file.source, &self.index);

                callees.* = reference.callees;
                variants.* = reference.variants;

                if (output.inline_names) |names| names[row] = try seed.inlineNames(allocator, file.source);
            }
        }
        pub fn valid(status: anytype) Error!void {
            return switch (status) {
                .Valid => {},
                .UnterminatedImport => error.UnterminatedImport,
                .UnsupportedFunctionReference => error.UnsupportedFunctionReference,
                .MissingFunctionFile => error.MissingFunctionFile,
            };
        }

        pub fn failure(err: anyerror) Error {
            return switch (err) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
                else => @panic("invalid partition scan input"),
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
    /// Groups public entry closures into separately compiled units.
    pub fn planFiles(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, temporary: std.mem.Allocator, functions: []const File, columns: layout.FunctionFiles, top: []const File, count: u32) ![]File {
        if (comptime !layout.available) return @import("partition/build_seed.zig").plan(io, allocator, workspace, functions, top, count);

        const arenas = try Workers.Arenas.init(io, temporary, functions.len);

        defer arenas.deinit();

        const entry = Publication.entry;
        const PartitionInput = std.meta.Child(entry.Input);
        const bodies = zx.memory.borrowTextColumn("source", functions);
        const sources = zx.memory.borrowTextColumn("source", top);

        const input: PartitionInput = .{
            .files = &.{ .paths = columns.paths, .names = columns.names, .bodies = @ptrCast(&bodies) },
            .support = zx.columns.pointer(@FieldType(PartitionInput, "support"), &sources),
            .sizes = columns.sizes,
            .count = count,
        };

        var operation: Publication.Store = &.{
            .scan = null,
            .placement = null,
            .scan_result = &.{},
        };

        var publication: Publication = .{
            .temporary = temporary,
            .arenas = arenas,
            .owner = allocator,
            .columns = columns,
            .bodies = &bodies,
            .store_0 = &operation,
        };

        const status = entry.executeIn(temporary, &input, &publication) catch |err| switch (@as(anyerror, err)) {
            error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return err,
        };

        try Scanning.valid(status);

        return publication.files;
    }
    const Publication = struct {
        const entry = @import("generated_bootstrap_partition");
        const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
        const Operation = std.meta.Child(Store);
        const Placement = std.meta.Child(@typeInfo(@FieldType(Operation, "placement")).optional.child);

        temporary: std.mem.Allocator,
        arenas: Workers.Arenas,
        owner: std.mem.Allocator,
        columns: layout.FunctionFiles,
        bodies: *const zx.memory.TextColumn,
        store_0: *Store,
        files: []File = undefined,
        reply: Operation = undefined,
        pub fn commit(self: *Publication, pending: entry.zx_pending) anyerror!void {
            const operation = pending.store_0 orelse return;

            if (operation.placement) |placement| {
                const files = try zx.columns.bridge([]File, self.temporary, placement.files);

                if (placement.jobs.len != 0) try Workers.each(self.arenas, placement.jobs.len, &Workers.Rendering{
                    .owner = self.owner,
                    .columns = self.columns,
                    .jobs = placement.jobs,
                    .files = files,
                });

                self.files = files;
                self.store_0.* = operation;

                return;
            }

            const scan = operation.scan.?;
            const scanned = try self.temporary.alloc(Workers.ScanBatch, @intCast(scan.batches));

            Workers.each(self.arenas, @intCast(scan.batches), &Workers.Work{
                .request = .{ .count = scan.batches, .hash = null, .write = null, .scan = &.{ .sources = @ptrCast(self.bodies), .index = @ptrCast(scan.index), .length = scan.length } },
                .scan_output = scanned,
            }) catch |err| return @as(Scanning.Error, @errorCast(err));

            self.reply = .{ .scan = null, .placement = null, .scan_result = scanned };
            self.store_0.* = &self.reply;
        }
    };
};
