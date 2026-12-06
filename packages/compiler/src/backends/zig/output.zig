const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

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
        const TreeInput = entry.ValueInput;
        const AssemblyInput = zx.facade.DerefOne(@FieldType(TreeInput, "assembly"));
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

        const TypeDeclsField = @typeInfo(@FieldType(TreeInput, "type_declarations")).optional.child;
        const SigDeclsField = @typeInfo(@FieldType(TreeInput, "signature_declarations")).optional.child;
        const Raw = zx.facade.DerefOne(TypeDeclsField);
        const type_decls: ?Raw = if (bundle.type_declarations) |td| .{ .names = td.names, .sources = td.sources, .exported = td.exported, .dep_targets = td.dep_targets, .dep_starts = td.dep_starts, .dep_counts = td.dep_counts } else null;
        const sig_decls: ?Raw = if (bundle.signature_declarations) |sd| .{ .names = sd.names, .sources = sd.sources, .exported = sd.exported, .dep_targets = sd.dep_targets, .dep_starts = sd.dep_starts, .dep_counts = sd.dep_counts } else null;
        const inventory_val = modules.bind(zx.facade.DerefOne(@FieldType(AssemblyInput, "inventory")));

        const assembly_val: AssemblyInput = .{
            .inventory = ptrOrVal(@FieldType(AssemblyInput, "inventory"), &inventory_val),
            .types = bundle.types,
            .separator = std.fs.path.sep_str,
        };

        const public_val = public.bind(zx.facade.DerefOne(@FieldType(TreeInput, "public")));

        const input: TreeInput = .{
            .partitions = partitions,
            .assembly = ptrOrVal(@FieldType(TreeInput, "assembly"), &assembly_val),
            .paths = zx.columns.pointer(@FieldType(TreeInput, "paths"), &paths),
            .bodies = zx.columns.pointer(@FieldType(TreeInput, "bodies"), &bodies),
            .companions = zx.columns.pointer(@FieldType(TreeInput, "companions"), &companions),
            .public_imports = zx.columns.pointer(@FieldType(TreeInput, "public_imports"), &public_imports),
            .signatures = bundle.signatures,
            .public = ptrOrVal(@FieldType(TreeInput, "public"), &public_val),
            .type_declarations = if (type_decls) |*value| ptrOrVal(TypeDeclsField, value) else null,
            .signature_declarations = if (sig_decls) |*value| ptrOrVal(SigDeclsField, value) else null,
        };

        const published = (entry.executeCanonical(scratch, input) catch |err| return Mirror.generationFailure(err)) orelse return error.OutOfMemory;

        try Partition.Scanning.valid(published.status);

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

    pub fn extractRawSource(owned: std.mem.Allocator, ast_bundle: *const @import("genz").zx.modules.AstBundle) std.mem.Allocator.Error!RawSource {
        const prepare = zx.facade.OperationWith(facade, "TypeShardsPrepare", "type_shards_prepare", .{ .wrap_out = true });
        const AstField = @typeInfo(@FieldType(prepare.ValueInput, "ast")).optional.child;
        const AstSource = zx.facade.DerefOne(AstField);
        const borrowed = ast_bundle.borrow(zx.facade.DerefOne(@FieldType(AstSource, "ast")));
        const ast = borrowed.bind();
        const source: AstSource = .{ .ast = ptrOrVal(@FieldType(AstSource, "ast"), &ast), .range_starts = ast_bundle.range_starts, .range_lens = ast_bundle.range_lens };
        var arena = std.heap.ArenaAllocator.init(default_backing);

        defer arena.deinit();

        const res = (prepare.executeCanonical(arena.allocator(), .{ .types = null, .ast = ptrOrVal(AstField, &source) }) catch return error.OutOfMemory) orelse return error.OutOfMemory;
        const names = try owned.alloc([]const u8, res.types.names.len);
        const sources = try owned.alloc([]const u8, res.types.sources.len);

        for (res.types.names, names) |n, *dst| dst.* = try owned.dupe(u8, n);
        for (res.types.sources, sources) |s, *dst| dst.* = try owned.dupe(u8, s);

        return .{ .names = names, .sources = sources, .exported = try owned.dupe(bool, res.types.exported), .dep_targets = try owned.dupe(u64, res.types.dep_targets), .dep_starts = try owned.dupe(u64, res.types.dep_starts), .dep_counts = try owned.dupe(u64, res.types.dep_counts) };
    }
};

const Mirror = struct {
    const manifest_name = ".zxc-files";
    const Sections = zx.facade.DerefOne(@FieldType(zx.facade.Operation(@import("generated_execution_compiler_facade"), "BootstrapMirror", "bootstrap_mirror").ValueInput, "sections"));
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
            var input: entry.ValueInput = .{ .sections = ptrOrVal(@FieldType(entry.ValueInput, "sections"), &self.files), .previous = previous, .manifest_path = manifest_name, .scanned_files = null };
            const plan = entry.executeCanonical(allocator, input) catch |err| return generationFailure(err);

            try remove(self.io, self.directory, manifest_name);

            if (plan.files.len != 0) {
                for (plan.folders) |folder| try self.directory.createDirPath(self.io, folder);

                if (plan.files.len == 1) {
                    try self.directory.writeFile(self.io, .{ .sub_path = plan.files[0].path, .data = plan.files[0].source });
                } else {
                    const arenas = try Workers.Arenas.init(self.io, allocator, plan.files.len);

                    defer arenas.deinit();

                    const Writing = struct {
                        files: @TypeOf(plan.files),
                        io: std.Io,
                        directory: std.Io.Dir,
                        fn step(w: *const @This(), _: std.mem.Allocator, row: usize) !void {
                            try w.directory.writeFile(w.io, .{ .sub_path = w.files[row].path, .data = w.files[row].source });
                        }
                    };

                    try Workers.each(arenas, plan.files.len, &Writing{ .files = plan.files, .io = self.io, .directory = self.directory });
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
            error.IntegerOverflow, error.Overflow => error.OutOfMemory,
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
