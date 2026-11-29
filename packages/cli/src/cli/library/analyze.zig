const std = @import("std");
const compiler = @import("compiler");
const store = @import("rx_analysis").store;
const Loaded = @import("../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const memory = @import("zx").memory;
const workflow = @import("cli_source").library_analyze;
const State = @import("analysis/rows.zig").State;
const rules = @import("cli_source");
const zx = @import("zx");
const LinkInput = std.meta.Child(rules.library_link.Input);
const LinkRow = std.meta.Child(std.meta.Elem(@FieldType(LinkInput, "modules")));

pub const Module = struct {
    name: []const u8,
    analysis: compiler.AnalysisResult,
    sources: []const compiler.project.Source,
    store_definitions: []const store.Definition = &.{},
};

pub const Result = struct {
    arena: *std.heap.ArenaAllocator,
    modules: []Module,
    parse_cache: ?*compiler.project.ParseCache = null,
    compiled: ?compiler.library.Result = null,
    legacy_single: bool = false,
    pub fn deinit(self: *Result) void {
        for (self.modules) |*module| module.analysis.deinit();
        if (self.compiled) |*library| library.deinit();
        if (self.parse_cache) |cache| cache.deinit();

        const allocator = self.arena.child_allocator;

        self.arena.deinit();
        allocator.destroy(self.arena);

        self.* = undefined;
    }

    pub fn link(self: *Result, allocator: std.mem.Allocator) !compiler.library.Result {
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const rows = if (self.compiled == null) try linkRows(temporary, self.modules) else &.{};

        const selection = rules.library_link.executeIn(temporary, &.{
            .has_compiled = self.compiled != null,
            .modules = rows,
        }) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return err,
        };

        switch (selection.status) {
            .Reuse => {
                const compiled = self.compiled.?;

                self.compiled = null;

                return compiled;
            },
            .Invalid => return error.InvalidAnalysis,
            .Ready => {},
        }

        const inputs = try temporary.alloc(compiler.library.Input, self.modules.len);

        for (self.modules, selection.initializers, inputs) |*module, selected, *input| {
            const Initializer = std.meta.Elem(@FieldType(compiler.library.Input, "borrowed_initializers"));
            const initializers = try temporary.alloc(Initializer, selected.len);

            for (selected, initializers) |item, *value| {
                const definition = &module.store_definitions[@intCast(item.definition)];
                const object = &definition.objects[@intCast(item.object)];
                value.* = .{ .identity = object.identity, .schema_version = definition.version, .program = &object.initial };
            }

            input.* = .{ .name = module.name, .analysis = &module.analysis, .borrowed_initializers = initializers };
        }

        return compiler.library.link(allocator, inputs);
    }
    pub fn collectSources(self: *const Result, allocator: std.mem.Allocator) !std.ArrayList(compiler.project.Source) {
        const modules = self.modules;
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const counts = try temporary.alloc(u64, modules.len);

        for (modules, counts) |module, *count| count.* = module.sources.len;

        const layout = rules.library_sources.executeValue(temporary, counts) catch |err| switch (@as(anyerror, err)) {
            error.Overflow => return error.OutOfMemory,
            else => return err,
        };

        const total = std.math.cast(usize, layout.total) orelse return error.OutOfMemory;
        const items = try allocator.alloc(compiler.project.Source, total);

        for (modules, layout.offsets) |module, offset| {
            @memcpy(items[@intCast(offset)..][0..module.sources.len], module.sources);
        }

        return .fromOwnedSlice(items);
    }
};

const BorrowedSelection = struct {
    const Selection = std.meta.Child(std.meta.Child(@FieldType(LinkRow, "stores")));
    const Members = std.meta.Child(@FieldType(Selection, "members"));
    const Bindings = std.meta.Child(@FieldType(Members, "bindings"));
    row: LinkRow,
    selection: Selection,
    members: Members,
    bindings: Bindings,
    exported: compiler.project.FunctionImport.Readable,
    identities: memory.ListColumn,
    fn init(self: *BorrowedSelection, module: *const Module) void {
        self.row = .{ .valid = module.analysis.value == .ir, .stores = null };

        if (!self.row.valid or module.store_definitions.len == 0) return;

        const program = &module.analysis.value.ir;
        const exports = module.analysis.public_functions;

        if (program.stores.count() == 0 and exports.len == 0) return;

        self.exported = .borrowRows(exports);
        self.identities = memory.borrowListPath([]const u8, &.{"objects"}, &.{"identity"}, module.store_definitions);
        self.bindings = self.exported.view(Bindings);

        self.members = .{
            .bindings = &self.bindings,
            .stores = zx.columns.slice(@FieldType(Members, "stores"), program.functions.stores),
        };

        self.selection = .{
            .entry = program.stores.paths,
            .members = &self.members,
            .identities = @ptrCast(&self.identities),
            .count = module.store_definitions.len,
        };

        self.row.stores = &self.selection;
    }
};

fn linkRows(allocator: std.mem.Allocator, modules: []const Module) !@FieldType(LinkInput, "modules") {
    const storage = try allocator.alloc(BorrowedSelection, modules.len);
    const rows = try allocator.alloc(*const LinkRow, modules.len);

    for (modules, storage, rows) |*module, *borrowed, *row| {
        borrowed.init(module);

        row.* = &borrowed.row;
    }

    return rows;
}

pub const Options = struct {
    io: std.Io,
    backing: std.mem.Allocator,
    loaded: Loaded,
    writer: *std.Io.Writer,
    inputs: ?*Inputs = null,
    parse_cache: ?*compiler.project.ParseCache = null,
    preserve_zig_entry: bool = false,
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    var analysis: State = .{ .allocator = allocator, .options = &options };
    const reference = &analysis;
    const exports = options.loaded.config.exports;
    const names = memory.borrowTextColumn("path", exports);
    const modules = memory.borrowReadColumn(?[]const u8, "module", exports);
    const sources = memory.borrowTextColumn("source", exports);
    var invocation = std.heap.ArenaAllocator.init(options.backing);

    defer invocation.deinit();
    defer analysis.deinit();

    const result = try workflow.executeIn(invocation.allocator(), &.{
        .analysis = @ptrCast(&reference),
        .export_count = exports.len,
        .exports = &.{
            .root = options.loaded.project.root_dir,
            .names = @ptrCast(&names),
            .sources = @ptrCast(&sources),
        },
        .compiled = if (options.loaded.config.library != null) &.{
            .source = &.{ .count = exports.len, .names = @ptrCast(&names), .modules = @ptrCast(&modules) },
            .preserve_legacy = options.preserve_zig_entry,
        } else null,
    });

    if (result.issue) |issue| {
        try options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.line, issue.column, issue.code, issue.message });
    }

    return switch (result.outcome) {
        .Ready => analysis.take(),
        .Invalid => null,
        .MissingExports => error.MissingPublicModules,
    };
}
