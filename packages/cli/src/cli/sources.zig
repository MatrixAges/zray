const std = @import("std");
const compiler = @import("compiler");
const rx_analysis = @import("rx_analysis");
const Inputs = @import("watch_inputs").Inputs;
const Libraries = @import("library/inputs.zig");
const rx = @import("rx");
const rules = @import("cli_source");
const zx = @import("zx");

pub const Detected = struct { sources: []const compiler.project.Source, has_rx: bool };

pub fn readDetectingRx(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: ?*Libraries) !Detected {
    return readDetectingRxCached(io, allocator, source, project, cache, inputs, libraries, null);
}

pub fn readDetectingRxCached(io: std.Io, allocator: std.mem.Allocator, source: []const u8, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: ?*Libraries, texts: ?*RetainedTexts) !Detected {
    var traversal: Traversal = .{ .io = io, .allocator = allocator, .project = project, .cache = cache, .inputs = inputs, .libraries = libraries, .texts = texts };

    return readInternal(&traversal, source, false);
}

pub fn readLibrary(io: std.Io, allocator: std.mem.Allocator, project: compiler.project.Options, cache: *compiler.project.ParseCache, inputs: ?*Inputs, libraries: *Libraries, texts: *RetainedTexts) !Detected {
    const source = try readText(io, allocator, project.entry, texts);
    var traversal: Traversal = .{ .io = io, .allocator = allocator, .project = project, .cache = cache, .inputs = inputs, .libraries = libraries, .texts = texts };

    return readInternal(&traversal, source.source, !source.fresh);
}

const cached_source = rules.read_cached_source;
const Read = cached_source.Output;

pub const RetainedTexts = struct {
    store: rules.@"read_cached_source.State",
    documents: std.ArrayList(?*const rx.IndexedXml) = .empty,
    pub fn parse(self: *RetainedTexts, row: usize, source: []const u8) !rx.IndexedXml {
        const allocator = self.store.arena.allocator();

        if (row >= self.documents.items.len) {
            const slots = try self.documents.addManyAsSlice(allocator, row + 1 - self.documents.items.len);

            @memset(slots, null);
        }

        const slot = &self.documents.items[row];

        if (slot.*) |document| return document.*;

        const document = try allocator.create(rx.IndexedXml);
        document.* = try rx.parseBorrowedIndexedXml(allocator, source);
        slot.* = document;

        return document.*;
    }
};

pub fn readText(io: std.Io, allocator: std.mem.Allocator, path: []const u8, cache: ?*RetainedTexts) anyerror!Read {
    if (cache) |texts| {
        const owned = texts.store.arena.allocator();

        const result = cached_source.executeIn(owned, .{ .path = path, .bytes = null }, &texts.store, io) catch |err| fallback: {
            if (err != error.InvalidUtf8) return err;

            break :fallback try cached_source.executeIn(owned, .{ .path = path, .bytes = (try readText(io, owned, path, null)).source }, &texts.store, io);
        };

        return result;
    }

    const limit = rules.cli_constants.@"zx.constants".source_maximum_bytes;

    const source = rules.cli_exports.read_source_text(allocator, path, io) catch |err| switch (err) {
        error.InvalidUtf8 => try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited64(limit)),
        else => return err,
    };

    return .{ .source = source, .fresh = true, .cache_row = null };
}

pub const Traversal = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    project: compiler.project.Options,
    cache: *compiler.project.ParseCache,
    inputs: ?*Inputs,
    libraries: ?*Libraries,
    texts: ?*RetainedTexts = null,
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

        if (traversal.seen_arena == null) traversal.seen_arena = .init(traversal.allocator);

        const arena = &traversal.seen_arena.?;
        const admission = rules.admit_discovery_root;
        const execution = Inputs.executionAllocator(traversal.inputs, arena.allocator());
        const roots = zx.memory.borrowTextColumn("root", project.package_scopes);
        const registration = if (traversal.inputs) |inputs| inputs.context() else undefined;
        const windows = @import("builtin").os.tag == .windows;
        var observed = try Inputs.StoreHost(admission, null).init(execution, traversal.inputs);

        switch (try admission.executeIn(execution, .{
            .path = path,
            .source = source,
            .recorded = recorded,
            .scope_roots = zx.columns.columns(@FieldType(admission.Input, "scope_roots"), roots),
            .windows = windows,
            .registration = if (traversal.inputs != null) registration else null,
        }, &observed, traversal.io)) {
            .Valid => {},
            .Missing => unreachable,
            inline else => |reason| return @field(anyerror, @tagName(reason)),
        }

        const row = traversal.sources.items.len;

        try traversal.sources.append(traversal.allocator, .{ .path = path, .source = source });

        var host = try Inputs.StoreHost(rule, emptyDiscovery).init(arena.allocator(), null);
        const DiscoveryInput = std.meta.Child(@typeInfo(@TypeOf(rules.cli_exports.initial_source_discovery)).@"fn".param_types[1].?);

        var exchange = try rules.cli_exports.initial_source_discovery(arena.allocator(), &.{
            .root = project.root_dir,
            .root_path = path,
            .scope_roots = zx.columns.columns(@FieldType(DiscoveryInput, "scope_roots"), roots),
            .windows = windows,
            .row = row,
            .known = known,
            .prior_paths = traversal.seen_paths,
        });

        while (true) {
            const step = try rule.execute(arena, exchange, &host);

            exchange = step;
            exchange.waiting = false;

            switch (exchange.phase) {
                .PrepareSource => exchange.owner = try prepareSource(&load, exchange.row),
                .OpenHeader => exchange.import_count = try openHeader(&load, exchange.row, exchange.owner),
                .ResolveImport => exchange.resolved = try resolveImport(&load, exchange.index, exchange.owner),
                .AdmitCompiled => try admitCompiledImport(&load, exchange.resolved.?.compiled.?),
                .SelectFile => exchange.path = try modulePath(traversal.io, traversal.allocator, exchange.path.?, false, null, traversal.inputs),
                .ReadText => exchange.valid = try loadImportText(&load, exchange.path.?, exchange.bytes),
                .Done => {
                    const result = exchange.result.?;

                    traversal.seen_paths = result.paths;

                    return result.has_rx;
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

const rule = @import("cli_source").discover_sources;
const Exchange = rule.Input;
pub const KnownSources = std.meta.Child(@FieldType(Exchange, "known"));
const ResolvedImport = std.meta.Child(@FieldType(Exchange, "resolved"));
const CompiledImport = std.meta.Child(@FieldType(ResolvedImport, "compiled"));

fn emptyDiscovery(comptime State: type) State {
    return .{ .paths = &.{}, .has_rx = false };
}

const Discovery = struct {
    traversal: *Traversal,
    project: compiler.project.Options,
    header: *const compiler.project.ParseCache.ModuleResult = undefined,
    app_state_imports: ?[]const rx_analysis.project.source_graph.references.AppStateImport = null,
};

fn prepareSource(self: *Discovery, row: u64) ![]const u8 {
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];

    item.* = try prepareTemplate(traversal.io, traversal.allocator, item.*, self.project, traversal.inputs);

    return item.path;
}

fn openHeader(self: *Discovery, row: u64, owner: []const u8) !u64 {
    const traversal = self.traversal;
    const item = &traversal.sources.items[@intCast(row)];

    self.app_state_imports = null;

    if (std.mem.endsWith(u8, owner, ".state.zx") or std.mem.endsWith(u8, owner, ".listener.zx")) {
        const imports = try rx_analysis.project.source_graph.references.scanAppStateImports(traversal.allocator, item.source);

        self.app_state_imports = imports;

        return imports.len;
    }

    const parsed = try traversal.cache.getModule(item.source, owner);

    self.header = parsed;

    if (parsed.diagnostic() != null) return 0;

    return switch (parsed.*) {
        .native => |*result| result.value.parsed.ast.imports.len,
        .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled) result.header().importCount() else unreachable,
    };
}

fn resolveImport(self: *Discovery, row: u64, owner: []const u8) !ResolvedImport {
    const index: usize = @intCast(row);

    const imp_path, const imp_span = if (self.app_state_imports) |imports| blk: {
        const imported = imports[index];

        break :blk .{ imported.path, imported.span };
    } else blk: {
        const imported = switch (self.header.*) {
            .native => |*result| result.value.parsed.header().importAt(index),
            .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled) result.header().importAt(index) else unreachable,
        };

        break :blk .{ imported.path, imported.span };
    };

    var local_prefixes: []const compiler.project.LocalPrefix = &.{};

    defer if (local_prefixes.len != 0) self.traversal.allocator.free(local_prefixes);

    if (self.app_state_imports == null) {
        const prefix_count: usize = switch (self.header.*) {
            .native => |*result| result.value.parsed.header().prefixCount(),
            .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled) result.header().prefixCount() else unreachable,
        };

        if (prefix_count != 0) {
            const items = try self.traversal.allocator.alloc(compiler.project.LocalPrefix, prefix_count);

            for (0..prefix_count) |i| {
                const prefix = switch (self.header.*) {
                    .native => |*result| result.value.parsed.header().prefixAt(i),
                    .indexed => |*result| if (compiler.project.ParseCache.indexed_enabled) result.header().prefixAt(i) else unreachable,
                };

                items[i] = .{ .name = prefix.name.text, .target = prefix.path };
            }

            local_prefixes = items;
        }
    }

    var reporter: zx.Reporter = .{};

    defer if (reporter.diagnostic) |d| d.deinit();

    const reference = compiler.project.resolveModuleReferenceWithPrefixes(self.traversal.allocator, owner, imp_path, self.project, local_prefixes, &reporter, imp_span) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        return .{ .target = .Deferred, .path = "", .file = false, .compiled = null };
    };

    return switch (reference.target) {
        .compiled => |target| .{ .target = .Compiled, .path = "", .file = false, .compiled = .{ .name = target.name, .instance = target.instance, .artifact = target.artifact } },
        .source => |path| .{ .target = .Source, .path = path, .file = reference.file, .compiled = null },
    };
}

fn admitCompiledImport(self: *Discovery, target: CompiledImport) !void {
    const traversal = self.traversal;
    const libraries = traversal.libraries orelse return error.CompiledLibraryLoaderRequired;

    _ = try libraries.add(traversal.io, .{ .name = target.name, .instance = target.instance, .artifact = target.artifact }, self.project, traversal.inputs);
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

    const text: Read = if (known) |bytes|
        .{ .source = bytes, .fresh = false, .cache_row = null }

    else
        readText(io, allocator, path, traversal.texts) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };

    if (text.fresh) if (inputs) |observed| try observed.record(io, path, text.source);
    try traversal.sources.append(traversal.allocator, .{ .path = path, .source = text.source });

    return true;
}

const resources = compiler.project.resources;
const template_rule = @import("cli_source").prepare_source_template;

fn emptyTemplate(comptime State: type) State {
    return .{ .paths = &.{}, .files = &.{} };
}

fn prepareTemplate(io: std.Io, allocator: std.mem.Allocator, source: compiler.project.Source, project: compiler.project.Options, inputs: ?*Inputs) !compiler.project.Source {
    var reporter: zx.Reporter = .{};

    defer if (reporter.diagnostic) |d| d.deinit();

    const references = resources.references(allocator, source.source, &reporter) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        return source;
    };

    if (references.len == 0) return source;

    const memory = zx.memory;
    const roots = memory.borrowTextColumn("root", project.package_scopes);
    const paths = memory.borrowTextColumn("path", references);
    const starts = memory.borrowNestedColumn(usize, &.{ "span", "start" }, references);
    const ends = memory.borrowNestedColumn(usize, &.{ "span", "end" }, references);
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(template_rule, emptyTemplate).init(execution, inputs);
    const Request = @FieldType(template_rule.Input, "request");
    const References = @FieldType(Request, "references");

    const outcome = try template_rule.executeIn(execution, .{
        .request = .{
            .source = source.source,
            .root = project.root_dir,
            .path = source.path,
            .roots = .{ .items = zx.columns.columns(@FieldType(@FieldType(Request, "roots"), "items"), roots), .length = roots.count },
            .references = .{
                .paths = zx.columns.columns(@FieldType(References, "paths"), paths),
                .starts = zx.columns.columns(@FieldType(References, "starts"), starts),
                .ends = zx.columns.columns(@FieldType(References, "ends"), ends),
                .count = references.len,
                .wide_spans = @sizeOf(usize) == @sizeOf(u64),
            },
        },
        .registration = if (inputs != null) observation else null,
    }, &host, io);

    if (outcome.failure) |failure| return switch (failure) {
        inline else => |value| @field(anyerror, @tagName(value)),
    };

    if (outcome.original) |original| {
        const origins = try allocator.alloc(resources.Origin, outcome.origins.len);

        for (outcome.origins, origins) |origin, *row| {
            row.* = .{
                .path = origin.path,
                .source = origin.source,
                .expanded = .{ .start = @intCast(origin.expanded.start), .end = @intCast(origin.expanded.end) },
                .reference = .{ .start = @intCast(origin.reference.start), .end = @intCast(origin.reference.end) },
            };
        }

        return .{ .path = source.path, .source = outcome.source, .original = original, .template_origins = origins };
    }

    var original = source;
    original.templates = try zx.columns.bridge([]const compiler.project.Resource, allocator, outcome.templates);

    return original;
}

pub fn modulePath(io: std.Io, allocator: std.mem.Allocator, path: []const u8, entry: bool, member: ?[]const u8, inputs: ?*Inputs) ![]const u8 {
    const selection = @import("cli_source").select_source_path;
    const context = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(selection, null).init(execution, inputs);

    return selection.executeIn(execution, .{
        .path = path,
        .entry = entry,
        .member = member,
        .registration = if (inputs != null) context else null,
    }, &host, io);
}
