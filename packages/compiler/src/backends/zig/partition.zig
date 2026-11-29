const std = @import("std");
const genz = @import("genz");
const node = genz.node;
pub const groups = genz.zx.partition;

pub const layout = struct {
    pub const available = @import("parser_options").generated_parser;
    const entry = if (available) @import("generated_partition_layout") else void;

    pub const FunctionFiles = struct {
        paths: []const []const u8,
        names: []const []const u8,
        sizes: []const u64,
    };

    pub const Plan = if (available)
        @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload
    else
        void;
};

pub const File = struct { path: []const u8, source: []const u8 };
pub const demand = @import("partition/demand_seed.zig");

pub const Scanning = struct {
    const zx = @import("zx");
    const generated = @import("parser_options").generated_parser;
    const index_entry = if (generated) @import("generated_zig_path_index") else void;
    pub const batch_size = if (generated) @import("generated_partition_scan_constants").@"zx.constants".batch_size else 8;
    const Index = if (generated) std.meta.Child(index_entry.Output) else zx.bytes.Map(u32);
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

        pub fn publish(self: Columns, rows: anytype) void {
            for (rows, self.callees, self.variants, 0..) |row, *callees, *variants, index| {
                callees.* = row.callees;
                variants.* = row.variants;

                if (self.inline_names) |names| names[index] = row.inline_names;
            }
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

        const output = index_entry.executeIn(allocator, paths) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => @panic("invalid path index input"),
        };

        return .{ .index = zx.columns.view(Index, output) };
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

pub fn root(allocator: std.mem.Allocator, modules: []const Module, panic_handler: bool) ![]const u8 {
    return rootBacked(allocator, allocator, modules, panic_handler);
}

pub fn rootBacked(allocator: std.mem.Allocator, workspace: std.mem.Allocator, modules: []const Module, panic_handler: bool) ![]const u8 {
    if (comptime !@import("parser_options").generated_parser) return @import("partition_seed.zig").root(allocator, modules, panic_handler);

    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const entry = @import("generated_partition_root");
    const zx = @import("zx");
    const Input = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;

    const input: Input = .{
        .modules = zx.columns.slice(@FieldType(Input, "modules"), modules),
        .panic_handler = panic_handler,
    };

    const output = entry.executeValue(arena.allocator(), input) catch |err| return failure(err);

    if (!output.valid) return error.OutOfMemory;

    return render(allocator, arena.allocator(), std.meta.Child(entry.Output), output);
}

pub fn indexedRoot(allocator: std.mem.Allocator, workspace: std.mem.Allocator, files: layout.FunctionFiles, callees: ?[]const u32) ![]const u8 {
    if (comptime !layout.available) {
        const modules = try workspace.alloc(Module, if (callees) |rows| rows.len else files.paths.len);

        defer workspace.free(modules);

        for (modules, 0..) |*module, index| {
            const row = if (callees) |rows| rows[index] else index;

            module.* = .{ .name = files.names[row], .file = files.paths[row] };
        }

        return rootBacked(allocator, workspace, modules, false);
    }

    const entry = @import("generated_partition_indexed_root");
    const input: std.meta.Child(entry.Input) = .{ .paths = files.paths, .names = files.names, .callees = callees };

    return renderEntry(allocator, workspace, entry, &input);
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid partition root AST"),
    };
}

pub fn exports(allocator: std.mem.Allocator, entries: []const Export) ![]const u8 {
    return exportsBacked(allocator, allocator, entries);
}

pub fn exportsBacked(allocator: std.mem.Allocator, workspace: std.mem.Allocator, entries: []const Export) ![]const u8 {
    if (comptime !@import("parser_options").generated_parser) return @import("partition_seed.zig").exports(allocator, entries);

    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const entry = @import("generated_partition_exports");
    const Input = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
    const Row = std.meta.Child(std.meta.Child(Input));
    const rows = try arena.allocator().alloc(Row, entries.len);

    for (rows, entries) |*row, item| row.* = .{
        .function_name = std.fs.path.stem(item.file),
        .variant = item.variant,
    };

    const input = try @import("zx").columns.pointers(Input, arena.allocator(), @as([]const Row, rows));
    const output = entry.executeValue(arena.allocator(), input) catch |err| return failure(err);

    if (!output.valid) return error.OutOfMemory;

    return render(allocator, arena.allocator(), std.meta.Child(entry.Output), output);
}

pub fn indexedExports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, names: []const []const u8, entries: []const u32, variants: []const []const u8) ![]const u8 {
    const entry = @import("generated_partition_indexed_exports");
    const input: std.meta.Child(entry.Input) = .{ .names = names, .entries = entries, .variants = variants };

    return renderEntry(allocator, workspace, entry, &input);
}

pub fn stub(allocator: std.mem.Allocator, file: []const u8, variants: []const []const u8, comptime_entry: bool) ![]const u8 {
    return stubBacked(allocator, allocator, file, variants, comptime_entry);
}

pub fn stubBacked(allocator: std.mem.Allocator, workspace: std.mem.Allocator, file: []const u8, variants: []const []const u8, comptime_entry: bool) ![]const u8 {
    if (comptime !@import("parser_options").generated_parser) return @import("partition_seed.zig").stub(allocator, file, variants, comptime_entry);

    return namedStub(allocator, workspace, std.fs.path.stem(file), variants, comptime_entry);
}

pub fn namedStub(allocator: std.mem.Allocator, workspace: std.mem.Allocator, name: []const u8, variants: []const []const u8, comptime_entry: bool) ![]const u8 {
    const entry = @import("generated_partition_stub");
    const input: std.meta.Child(entry.Input) = .{ .function_name = name, .variants = variants, .comptime_entry = comptime_entry };

    return renderEntry(allocator, workspace, entry, &input);
}

fn renderEntry(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime entry: type, input: entry.Input) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const output = @import("zx").columns.invoke(entry.executeValue, arena.allocator(), input) catch |err| return failure(err);

    if (!output.valid) return error.OutOfMemory;

    return render(allocator, arena.allocator(), std.meta.Child(entry.Output), output);
}

fn render(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime ModuleType: type, output: anytype) std.mem.Allocator.Error![]u8 {
    if (comptime genz.render_module.available) return genz.render_module.render(allocator, workspace, ModuleType, output);

    const builder = try genz.Builder.init(workspace);

    genz.import_module.appendBorrowed(workspace, builder.nodes, ModuleType, output) catch |err| return failure(err);

    const declarations = try workspace.alloc(node.Declaration, builder.nodes.declaration_rows.tags.items.len);

    for (declarations, 0..) |*declaration, index| declaration.* = try builder.nodes.materializeDeclaration(workspace, @intCast(index));

    return genz.render(allocator, builder.nodes, declarations);
}

/// Groups public entry closures into separately compiled units.
pub fn planFiles(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, temporary: std.mem.Allocator, functions: []const File, columns: layout.FunctionFiles, top: []const File, count: u32) ![]File {
    if (comptime !(groups.available and layout.available)) return @import("partition/build_seed.zig").plan(io, allocator, workspace, functions, top, count);

    const zx = @import("zx");
    const parallel = @import("output/parallel.zig");
    const scanner = try Scanning.init(temporary, columns.paths);
    const arenas = try parallel.Arenas.init(io, temporary, functions.len);

    defer arenas.deinit();

    const scanned = try Scanning.Columns.allocate(temporary, functions.len);

    parallel.eachScan(arenas, functions, &scanner, scanned) catch |err| return @as(Scanning.Error, @errorCast(err));

    const entry = @import("generated_bootstrap_partition");
    const Input = std.meta.Child(entry.Input);
    const Support = std.meta.Child(@FieldType(Input, "support"));
    const index = zx.columns.borrow(std.meta.Child(@FieldType(Support, "index")), &scanner.index);
    const bodies = zx.memory.borrowTextColumn("source", functions);
    const sources = zx.memory.borrowTextColumn("source", top);

    const input: Input = .{
        .callees = scanned.callees,
        .variants = scanned.variants,
        .inline_names = scanned.inline_names.?,
        .files = &.{ .paths = columns.paths, .names = columns.names, .bodies = @ptrCast(&bodies) },
        .support = &.{
            .sources = @ptrCast(&sources),
            .index = &index,
            .first = 0,
            .end = top.len,
            .need_inline_names = false,
        },
        .paths = columns.paths,
        .sizes = columns.sizes,
        .count = count,
    };

    const result = entry.executeIn(temporary, &input) catch |err| switch (@as(anyerror, err)) {
        error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return err,
    };

    try Scanning.valid(result.status);

    const publication = result.files.?;
    const files = try temporary.alloc(File, publication.files.len);

    for (publication.files, files) |item, *file| file.* = .{ .path = item.path, .source = item.source };

    if (publication.jobs.len != 0) try parallel.eachRender(arenas, .{
        .owner = allocator,
        .workspace = workspace,
        .columns = columns,
        .jobs = publication.jobs,
        .files = files,
    });

    return files;
}
