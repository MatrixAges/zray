const std = @import("std");
const compiler = @import("compiler");
const Inputs = @import("watch_inputs").Inputs;
const Libraries = @import("library/inputs.zig");
const Text = @import("sources/text.zig");
const zx = @import("zx");

pub fn read(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache) ![]const compiler.project.Source {
    return readWithInputs(io, allocator, source, project, cache, null);
}

pub fn readWithInputs(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs) ![]const compiler.project.Source {
    return readWithLibraries(io, allocator, source, project, cache, inputs, null);
}

pub fn readWithLibraries(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: ?*Libraries) ![]const compiler.project.Source {
    var traversal: Traversal = .{ .io = io, .allocator = allocator, .project = project, .cache = cache, .inputs = inputs, .libraries = libraries };

    return (try readInternal(&traversal, source, false)).sources;
}

pub const Detected = struct { sources: []const compiler.project.Source, has_rx: bool };

pub fn readDetectingRx(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: ?*Libraries) !Detected {
    var traversal: Traversal = .{ .io = io, .allocator = allocator, .project = project, .cache = cache, .inputs = inputs, .libraries = libraries };

    return readInternal(&traversal, source, false);
}

pub fn readLibrary(io: std.Io, allocator: std.mem.Allocator, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: *Libraries, texts: *Text.Cache) !Detected {
    const source = try Text.read(io, allocator, project.entry, texts);
    var traversal: Traversal = .{ .io = io, .allocator = allocator, .project = project, .cache = cache, .inputs = inputs, .libraries = libraries, .texts = texts };

    return readInternal(&traversal, source.bytes, !source.fresh);
}

pub const Traversal = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    project: compiler.project.Options,
    cache: *compiler.project.ParseCache,
    inputs: ?*Inputs,
    libraries: ?*Libraries,
    texts: ?*Text.Cache = null,
    sources: std.ArrayList(compiler.project.Source) = .empty,
    seen_arena: ?std.heap.ArenaAllocator = null,
    seen_paths: []const []const u8 = &.{},
    pub fn deinit(self: *Traversal) void {
        if (self.seen_arena) |*arena| arena.deinit();

        self.sources.deinit(self.allocator);
    }
    pub fn readEntry(traversal: *Traversal, path: []const u8, source: []const u8, recorded: bool, known: ?KnownSources) !bool {
        var project = traversal.project;
        project.entry = path;

        var load: Discovery = .{ .traversal = traversal, .project = project };

        if (traversal.seen_arena == null) traversal.seen_arena = std.heap.ArenaAllocator.init(traversal.allocator);

        var state_value: std.meta.Child(StoreState) = .{ .paths = traversal.seen_paths, .has_rx = false };
        var state_ptr: StoreState = &state_value;
        var host: StoreHost = .{ .store_0 = &state_ptr };
        const arena = &traversal.seen_arena.?;

        var exchange: std.meta.Child(rule.Input) = .{
            .phase = .Start,
            .waiting = false,
            .root = project.root_dir,
            .root_path = path,
            .known = known,
            .row = 0,
            .index = 0,
            .owner = "",
            .imports = &.{},
            .resolved = null,
            .path = null,
            .bytes = null,
            .valid = false,
        };

        while (true) {
            const step = try rule.execute(arena, &exchange, &host);

            exchange = step.*;
            exchange.waiting = false;

            switch (exchange.phase) {
                .RegisterRoot => exchange.row = try registerRoot(&load, exchange.root_path, source, recorded),
                .PrepareSource => exchange.owner = try prepareSource(&load, exchange.row),
                .OpenHeader => exchange.imports = try openHeader(arena.allocator(), &load, exchange.row, exchange.owner),
                .ResolveImport => exchange.resolved = try resolveImport(&load, exchange.imports[@intCast(exchange.index)], exchange.owner),
                .AdmitCompiled => try admitCompiledImport(&load, exchange.resolved.?.compiled.?),
                .SelectFile => exchange.path = try selectImportFile(&load, exchange.owner, exchange.path.?, exchange.imports[@intCast(exchange.index)]),
                .ReadText => exchange.valid = try loadImportText(&load, exchange.path.?, exchange.bytes),
                .Done => {
                    traversal.seen_paths = state_ptr.paths;

                    return state_ptr.has_rx;
                },
                .Start, .WalkSource, .AdvanceImport => unreachable,
            }
        }
    }
};

fn readInternal(traversal: *Traversal, source: []const u8, recorded: bool) !Detected {
    defer traversal.deinit();

    const has_rx = try traversal.readEntry(traversal.project.entry, source, recorded, null);

    return .{ .sources = try traversal.sources.toOwnedSlice(traversal.allocator), .has_rx = has_rx };
}

const abi = @import("cli_abi").layouts.@"zig:source_loader_host";
const rule = @import("cli_source").discover_sources;
pub const KnownSources = *const abi.KnownSources;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

const Discovery = struct {
    traversal: *Traversal,
    project: compiler.project.Options,
    resolved_view: abi.ResolvedImport = undefined,
    compiled_view: abi.CompiledImport = undefined,
};

fn registerRoot(self: *Discovery, path: []const u8, source: []const u8, recorded: bool) !u64 {
    const traversal = self.traversal;

    if (traversal.inputs) |inputs| try inputs.add(traversal.io, path);
    try @import("../package/project.zig").validateWithInputs(traversal.io, traversal.allocator, path, self.project.package_scopes, traversal.inputs);
    if (!recorded) if (traversal.inputs) |inputs| try inputs.record(traversal.io, path, source);

    const first = traversal.sources.items.len;

    try traversal.sources.append(traversal.allocator, .{ .path = path, .source = source });

    return first;
}

fn prepareSource(self: *Discovery, row: u64) ![]const u8 {
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];
    item.* = try @import("sources/templates.zig").prepare(traversal.io, traversal.allocator, item.*, self.project, traversal.inputs);

    return item.path;
}

fn openHeader(allocator: std.mem.Allocator, self: *Discovery, row: u64, owner: []const u8) ![]const *const abi.HeaderImport {
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];
    const parsed = try traversal.cache.getModule(item.source, owner);

    if (parsed.diagnostic() != null) return &.{};

    return switch (parsed.*) {
        .native => |*result| borrowImports(allocator, zx.syntax.header.Native{ .program = result.value.parsed.ast }),
        .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled)
            borrowImports(allocator, result.header())
        else
            unreachable,
    };
}

fn borrowImports(allocator: std.mem.Allocator, header: anytype) std.mem.Allocator.Error![]const *const abi.HeaderImport {
    const values = try allocator.alloc(abi.HeaderImport, header.importCount());
    const refs = try allocator.alloc(*const abi.HeaderImport, values.len);

    for (values, refs, 0..) |*value, *ref, index| {
        const item = header.importAt(index);
        value.* = .{ .path = item.path, .start = item.span.start, .end = item.span.end };
        ref.* = value;
    }

    return refs;
}

fn resolveImport(self: *Discovery, imported: *const abi.HeaderImport, owner: []const u8) !*const abi.ResolvedImport {
    var reporter: zx.Reporter = .{};
    const span: zx.Span = .{ .start = @intCast(imported.start), .end = @intCast(imported.end) };

    const reference = compiler.project.resolveModuleReference(self.traversal.allocator, owner, imported.path, self.project, &reporter, span) catch |err| {
        if (err == error.OutOfMemory) return err;

        self.resolved_view = .{ .target = .Deferred, .path = "", .file = false, .compiled = null };

        return &self.resolved_view;
    };

    self.resolved_view = switch (reference.target) {
        .compiled => |target| compiled: {
            self.compiled_view = .{ .name = target.name, .instance = target.instance, .artifact = target.artifact };

            break :compiled .{ .target = .Compiled, .path = "", .file = false, .compiled = &self.compiled_view };
        },
        .source => |path| .{ .target = .Source, .path = path, .file = reference.file, .compiled = null },
    };

    return &self.resolved_view;
}

fn admitCompiledImport(self: *Discovery, target: *const abi.CompiledImport) !void {
    const traversal = self.traversal;
    const libraries = traversal.libraries orelse return error.CompiledLibraryLoaderRequired;

    _ = try libraries.add(traversal.io, .{ .name = target.name, .instance = target.instance, .artifact = target.artifact }, self.project, traversal.inputs);
}

fn selectImportFile(self: *Discovery, owner: []const u8, source: []const u8, reference: *const abi.HeaderImport) !?[]const u8 {
    const traversal = self.traversal;
    const path = try @import("sources/module_path.zig").select(traversal.io, traversal.allocator, source, traversal.inputs);
    const span: zx.Span = .{ .start = @intCast(reference.start), .end = @intCast(reference.end) };
    var reporter: zx.Reporter = .{};

    compiler.project.checkFileTarget(owner, path, self.project, &reporter, span) catch |err| {
        if (err == error.OutOfMemory) return err;

        return null;
    };

    return path;
}

fn loadImportText(self: *Discovery, path: []const u8, known: ?[]const u8) !bool {
    const traversal = self.traversal;
    const io = traversal.io;
    const allocator = traversal.allocator;
    const inputs = traversal.inputs;

    if (inputs) |observed| try observed.add(io, path);

    @import("../package/project.zig").validateWithInputs(io, allocator, path, self.project.package_scopes, inputs) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    const text: Text.Read = if (known) |bytes|
        .{ .bytes = bytes, .fresh = false }

    else
        Text.read(io, allocator, path, traversal.texts) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };

    if (text.fresh) if (inputs) |observed| try observed.record(io, path, text.bytes);
    try traversal.sources.append(traversal.allocator, .{ .path = path, .source = text.bytes });

    return true;
}
