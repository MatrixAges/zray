const std = @import("std");
const dsl = @import("dsl");
const flow = @import("flow.zig");
const paths = @import("paths.zig");
const graph = @import("module_graph.zig");
const references = @import("frontend").xml_references;
const generated_graph = @import("rx_options").generated_graph;
pub const Registry = if (generated_graph) @import("frontend").project.source_index.Map else void;
pub const Selection = graph.Selection;
pub const IndexedFlow = references.Flow;
pub const ValidatedSchema = opaque {};

pub const Source = struct {
    path: []const u8,
    node: dsl.ast.Node,
    packages: []const @import("frontend").project.Package = &.{},
    references: ?*const references.Index = null,
    schema: ?*const ValidatedSchema = null,
    pub fn indexedReferences(self: *const Source) ?[]const references.Entry {
        const index = self.references orelse return null;

        return references.forNode(index, &self.node);
    }
    pub fn indexedGraphReferences(self: *const Source) ?references.GraphReferences {
        const index = self.references orelse return null;

        return references.graphForNode(index, &self.node);
    }
    pub fn callSequence(self: *const Source) ?references.Sequence {
        const index = self.references orelse return null;

        return references.sequenceForNode(index, &self.node);
    }
    pub fn indexedFlow(self: *const Source) ?IndexedFlow {
        const index = self.references orelse return null;

        return references.flowForNode(index, &self.node);
    }
    pub fn indexedExtent(self: *const Source) ?usize {
        const index = self.references orelse return null;

        return references.sourceExtent(index, &self.node);
    }
    pub fn indexedPositions(self: *const Source) ?references.Positions {
        const index = self.references orelse return null;

        return references.positionsForNode(index, &self.node);
    }

    pub fn hasSchema(self: *const Source) bool {
        const schema = self.schema orelse return false;
        const node: *const dsl.ast.Node = @ptrCast(@alignCast(schema));

        return dsl.ast.sameStorage(&self.node, node);
    }
};

pub fn markIndexedSchema(source: *Source) void {
    const index = source.references orelse return;

    markSchema(source, references.root(index));
}

// The witness borrows the immutable root of a successfully decoded Module.
pub fn markSchema(source: *Source, node: *const dsl.ast.Node) void {
    if (dsl.ast.sameStorage(&source.node, node)) source.schema = @ptrCast(node);
}

pub const Module = struct {
    path: []const u8,
    data: flow.Module.Data,
};

pub const Diagnostic = struct {
    source_index: usize,
    issue: dsl.Diagnostic,
};

pub const Result = Outcome(Module);
pub const PathsResult = Outcome([]const u8);

fn Outcome(comptime Item: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        dependency_order: []const usize = &.{},
        value: union(enum) {
            data: []const Item,
            diagnostic: Diagnostic,
        },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
}

pub fn validate(allocator: std.mem.Allocator, sources: []const Source) std.mem.Allocator.Error!Result {
    return validateSelection(allocator, sources, null);
}

pub fn validateSelection(allocator: std.mem.Allocator, sources: []const Source, selection: ?*Selection) std.mem.Allocator.Error!Result {
    return validateAs(Module, allocator, sources, selection);
}

pub fn validatePaths(allocator: std.mem.Allocator, sources: []const Source) std.mem.Allocator.Error!PathsResult {
    return validateAs([]const u8, allocator, sources, null);
}

fn validateAs(comptime Item: type, allocator: std.mem.Allocator, sources: []const Source, selection: ?*Selection) std.mem.Allocator.Error!Outcome(Item) {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var reporter: dsl.Reporter = .{};
    var source_index: usize = 0;
    var buffer: [512]u8 align(@alignOf(u64)) = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    const owned = arena.allocator();
    const normalized = try owned.alloc([]const u8, sources.len);
    var registry: Registry = if (comptime generated_graph) try Registry.borrowKeys(scratch.allocator(), normalized) else {};

    defer if (comptime generated_graph) registry.deinit(scratch.allocator());

    const data = if (Item == Module) try owned.alloc(Module, sources.len) else normalized;
    var schemas = std.heap.ArenaAllocator.init(allocator);

    defer schemas.deinit();

    const order = decode(Item, data, normalized, owned, allocator, schemas.allocator(), &registry, sources, selection, &source_index, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = .{ .source_index = source_index, .issue = reporter.diagnostic.? } } };
    };

    return .{ .arena = arena, .dependency_order = order, .value = .{ .data = data } };
}

fn decode(comptime Item: type, data: []Item, normalized: [][]const u8, allocator: std.mem.Allocator, temporary: std.mem.Allocator, schemas: std.mem.Allocator, registry: *Registry, sources: []const Source, selection: ?*Selection, source_index: *usize, reporter: *dsl.Reporter) dsl.Error![]const usize {
    if (comptime generated_graph) {
        try registerGenerated(allocator, schemas, if (Item == Module) data else null, sources, registry, source_index, reporter);
    } else {
        try registerSeed(Item, data, normalized, allocator, schemas, sources, source_index, reporter);
    }

    return graph.validate(allocator, temporary, registry, sources, normalized, selection, source_index, reporter);
}

fn registerSeed(comptime Item: type, data: []Item, normalized: [][]const u8, allocator: std.mem.Allocator, schemas: std.mem.Allocator, sources: []const Source, source_index: *usize, reporter: *dsl.Reporter) dsl.Error!void {
    for (sources, 0..) |source, index| {
        source_index.* = index;

        const path = paths.normalize(allocator, source.path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return fail(source.node, "Module registration requires a project relative .rx file path inside the project root", reporter);
        };

        for (normalized[0..index]) |previous| {
            if (std.mem.eql(u8, previous, path)) return fail(source.node, "Module file path is already registered", reporter);
        }

        normalized[index] = path;

        if (Item == Module) {
            data[index] = .{ .path = path, .data = try flow.Module.decode(allocator, source.node, reporter, source.callSequence()) };
        } else if (!source.hasSchema()) {
            _ = try flow.Module.decode(schemas, source.node, reporter, source.callSequence());
        }
    }
}

fn fail(node: dsl.ast.Node, message: []const u8, reporter: *dsl.Reporter) dsl.Error {
    return reporter.fail(.{ .code = .context, .location = node.location, .element = node.name, .message = message });
}

fn registerGenerated(allocator: std.mem.Allocator, schemas: std.mem.Allocator, data: ?[]Module, sources: []const Source, registry: *Registry, source_index: *usize, reporter: *dsl.Reporter) dsl.Error!void {
    const rule = @import("generated_rx_register_graph_modules");
    const zx = @import("zx");
    const paths_view = zx.memory.borrowTextColumn("path", sources);
    const Slot = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Host = struct {
        allocator: std.mem.Allocator,
        schemas: std.mem.Allocator,
        data: ?[]Module,
        sources: []const Source,
        registry: *Registry,
        source_index: *usize,
        reporter: *dsl.Reporter,
        store_0: *Slot,
        pub fn commit(self: *@This(), pending: rule.zx_pending) dsl.Error!void {
            const effect = pending.store_0 orelse return;
            const row: usize = @intCast(effect.row);
            const source = &self.sources[row];

            self.source_index.* = row;

            if (effect.message) |message| return fail(source.node, message, self.reporter);

            const path = effect.path.?;

            self.registry.keys[row] = path;

            if (self.data) |items| {
                items[row] = .{ .path = path, .data = try flow.Module.decode(self.allocator, source.node, self.reporter, source.callSequence()) };
            } else if (!source.hasSchema()) {
                _ = try flow.Module.decode(self.schemas, source.node, self.reporter, source.callSequence());
            }
        }
    };

    const initial: std.meta.Child(Slot) = .{ .row = 0, .path = null, .message = null };
    var slot: Slot = &initial;
    var host: Host = .{ .allocator = allocator, .schemas = schemas, .data = data, .sources = sources, .registry = registry, .source_index = source_index, .reporter = reporter, .store_0 = &slot };

    const input: std.meta.Child(rule.Input) = .{
        .source = @ptrCast(&paths_view),
        .count = sources.len,
        .buckets = registry.buckets,
    };

    const registered = rule.executeIn(allocator, &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        error.InvalidDsl => return error.InvalidDsl,
        else => unreachable,
    };

    if (registered.buckets.ptr != registry.buckets.ptr) @memcpy(registry.buckets, registered.buckets);
}
