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

    item.* = try prepareTemplate(traversal.io, traversal.allocator, item.*, self.project, traversal.inputs);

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
    const path = try modulePath(traversal.io, traversal.allocator, source, false, null, traversal.inputs);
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

const resources = compiler.project.resources;
const template_abi = @import("cli_abi").layouts.@"zig:source_loader_host";
const TemplateFile = @import("cli_abi").native.@"zig:source_loader_host".TemplateFile;
const template_rule = @import("cli_source").load_source_template;

fn emptyTemplate(comptime State: type) std.meta.Child(State) {
    return .{ .paths = &.{}, .files = &.{} };
}

fn prepareTemplate(io: std.Io, allocator: std.mem.Allocator, source: compiler.project.Source, project: compiler.project.Options, inputs: ?*Inputs) !compiler.project.Source {
    var reporter: zx.Reporter = .{};

    const references = resources.references(allocator, source.source, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return source;
    };

    if (references.len == 0) return source;

    const roots = try allocator.alloc([]const u8, project.package_scopes.len);
    const values = try allocator.alloc(template_abi.TemplateReference, references.len);
    const spans = try allocator.alloc(template_abi.TemplateSpan, references.len);
    const views = try allocator.alloc(*const template_abi.TemplateReference, references.len);

    for (project.package_scopes, roots) |scope, *root| root.* = scope.root;

    for (references, values, spans, views) |ref, *value, *span, *view| {
        span.* = .{ .start = ref.span.start, .end = ref.span.end };
        value.* = .{ .span = span, .path = ref.path };
        view.* = value;
    }

    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(template_rule, emptyTemplate).init(execution, inputs);

    const outcome = try template_rule.executeIn(execution, &.{
        .request = &.{ .source = source.source, .root = project.root_dir, .path = source.path, .roots = roots, .references = views },
        .registration = if (inputs != null) &observation else null,
    }, &host, io);

    if (outcome.ownership) |ownership| return switch (ownership) {
        .Alias => error.PackageSourceMustUsePhysicalPath,
        .Outside => error.UndeclaredPackageSource,
        .Undeclared => error.SourceBelongsToUndeclaredPackage,
        .Valid, .Missing => unreachable,
    };

    if (outcome.expanded) |expanded| {
        const origins = try allocator.alloc(resources.Origin, expanded.origins.len);

        for (expanded.origins, origins) |origin, *row| {
            row.* = .{
                .path = origin.path,
                .source = origin.source,
                .expanded = .{ .start = @intCast(origin.expanded.start), .end = @intCast(origin.expanded.end) },
                .reference = .{ .start = @intCast(origin.reference.start), .end = @intCast(origin.reference.end) },
            };
        }

        return .{ .path = source.path, .source = expanded.source, .original = source.source, .template_origins = origins };
    }

    var original = source;
    original.templates = try templateFiles(allocator, outcome.files);

    return original;
}

fn templateFiles(allocator: std.mem.Allocator, files: []const TemplateFile) std.mem.Allocator.Error![]const compiler.project.Resource {
    const templates = try allocator.alloc(compiler.project.Resource, files.len);

    for (templates, files) |*target, file| {
        target.* = .{ .path = file.path, .source = file.source };
    }

    return templates;
}

pub fn readSourceFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8, limit: u64, mode: @import("cli_abi").native.@"zig:source_loader_host".FileReadMode) !*const template_abi.SourceFileRead {
    const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited64(limit)) catch |err| {
        if (mode == .Optional) {
            if (err == error.FileNotFound) return &.{ .content = null, .error_name = "" };

            return err;
        }

        if (err == error.OutOfMemory or (err == error.Canceled and mode == .ReportExceptCancel)) return err;

        const result = try allocator.create(template_abi.SourceFileRead);

        result.* = .{ .content = null, .error_name = @errorName(err) };

        return result;
    };

    const result = try allocator.create(template_abi.SourceFileRead);

    result.* = .{ .content = content, .error_name = "" };

    return result;
}

pub fn modulePath(io: std.Io, allocator: std.mem.Allocator, path: []const u8, entry: bool, member: ?[]const u8, inputs: ?*Inputs) ![]const u8 {
    const selection = @import("cli_source").select_source_path;
    const context = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(selection, null).init(execution, inputs);

    return selection.executeIn(execution, &.{
        .path = path,
        .entry = entry,
        .member = member,
        .registration = if (inputs != null) &context else null,
    }, &host, io);
}
