const std = @import("std");
const dsl = @import("dsl");
const flow = @import("steps.zig").flow;
const ModuleSyntax = @This();
const paths = @import("root.zig").Paths;
const ModuleSet = @This();
const references = @import("frontend").xml_references;
const generated_graph = @import("rx_options").generated_graph;
pub const Registry = if (generated_graph) @import("frontend").project.source_index.Map else void;
pub const Selection = DependencyGraph.SelectedModules;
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

    return DependencyGraph.validateGraph(allocator, temporary, registry, sources, normalized, selection, source_index, reporter);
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

const DependencyGraph = struct {
    pub const SelectedModules = struct {
        path: []const u8,
        marks: ?[]const u32 = null,
        count: usize = 0,
    };
    pub fn validateGraph(allocator: std.mem.Allocator, backing: std.mem.Allocator, registry: *const ModuleSet.Registry, sources: []const ModuleSet.Source, entries: []const []const u8, selection: ?*SelectedModules, source_index: *usize, reporter: *dsl.Reporter) dsl.Error![]const usize {
        if (!@import("rx_options").generated_graph) return @import("dependency_graph/seed.zig").validate(allocator, sources, entries, selection, source_index, reporter);

        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const temporary = arena.allocator();
        const prepared = try PreparedGraph.build(temporary, registry, sources, entries);
        const execute = @import("generated_graph").executeValue;
        const Parameter = @typeInfo(@TypeOf(execute)).@"fn".param_types[1].?;
        const native_width = @sizeOf(usize) == @sizeOf(u64) and @alignOf(u64) >= @alignOf(usize);

        const input: PreparedGraph.Input = .{
            .offsets = prepared.offsets,
            .targets = prepared.targets,
            .issues = prepared.issues,
        };

        const entry = if (selection) |request| requestedEntry(registry, sources, request.path) else null;

        if (entry) |root| {
            const result = @import("generated_graph_selection").executeValue(temporary, &.{
                .graph = &input,
                .selection = &.{ .root = root },
            }) catch |err| switch (err) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                error.IndexOutOfBounds => unreachable,
            };

            if (result.message) |message| return reportGraphFailure(temporary, &prepared, sources, source_index, reporter, result.owner, result.edge, message);

            std.debug.assert(result.count == sources.len and result.order.len == sources.len);

            const marks = try allocator.dupe(u32, result.marks);

            errdefer allocator.free(marks);

            const order = try copyOrder(allocator, result.order, native_width);

            selection.?.marks = marks;
            selection.?.count = @intCast(result.reachable_count);

            return order;
        }

        const result = execute(temporary, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            error.IndexOutOfBounds => unreachable,
        };

        if (result.message) |message| return reportGraphFailure(temporary, &prepared, sources, source_index, reporter, result.owner, result.edge, message);

        std.debug.assert(result.count == sources.len and result.order.len == sources.len);

        return copyOrder(allocator, result.order, native_width);
    }
    fn copyOrder(allocator: std.mem.Allocator, rows: []const u64, comptime native_width: bool) std.mem.Allocator.Error![]const usize {
        if (comptime native_width) return allocator.dupe(usize, @ptrCast(rows));

        const order = try allocator.alloc(usize, rows.len);

        for (order, rows) |*target, value| target.* = @intCast(value);

        return order;
    }
    fn reportGraphFailure(temporary: std.mem.Allocator, prepared: anytype, sources: []const ModuleSet.Source, source_index: *usize, reporter: *dsl.Reporter, owner: u64, edge: u64, message: []const u8) dsl.Error![]const usize {
        const owner_index: usize = @intCast(owner);
        const row = prepared.references[@intCast(edge)];
        const link = try PreparedGraph.link(temporary, &sources[owner_index], row);

        source_index.* = owner_index;

        return reporter.fail(.{
            .code = .context,
            .location = link.attribute.value_location,
            .element = link.node.name,
            .attribute = link.attribute.name,
            .message = message,
        });
    }
    fn requestedEntry(registry: *const ModuleSet.Registry, sources: []const ModuleSet.Source, path: []const u8) ?usize {
        const entry = registry.get(path) orelse return null;

        return if (std.mem.eql(u8, sources[entry].path, path)) entry else null;
    }
    const PreparedGraph = struct {
        const graph_rule = @import("generated_graph");
        const publish = @import("generated_graph_edges");
        const Tree = References.Tree;
        const memory = @import("zx").memory;
        const GraphParameter = @typeInfo(@TypeOf(graph_rule.executeValue)).@"fn".param_types[1].?;
        pub const Input = if (@typeInfo(GraphParameter) == .pointer) std.meta.Child(GraphParameter) else GraphParameter;
        const Issue = @typeInfo(@FieldType(Input, "issues")).pointer.child;
        const Edges = std.meta.Child(publish.Input);
        const RegistryView = std.meta.Child(@FieldType(Edges, "registry"));
        const batch_size = 16;
        const Link = struct { node: *const dsl.ast.Node, attribute: *const dsl.ast.Attribute };
        const Prepared = struct { offsets: []const u64, targets: []const u64, issues: []const Issue, references: []const u64 };

        comptime {
            std.debug.assert(@sizeOf(Issue) == @sizeOf(u8) and @alignOf(Issue) == @alignOf(u8));
            std.debug.assert(@backingInt(Issue.None) == 0 and @backingInt(Issue.InvalidPath) == 1 and @backingInt(Issue.Missing) == 2);
        }
        pub fn build(allocator: std.mem.Allocator, registered: *const ModuleSet.Registry, sources: []const ModuleSet.Source, entries: []const []const u8) std.mem.Allocator.Error!Prepared {
            var graph: Graph = .{ .offsets = try allocator.alloc(u64, sources.len + 1) };
            var cursor: Tree.Cursor = .{};
            var batch_values: [batch_size][]const u8 = undefined;
            var package_allowed: [batch_size]u8 = undefined;

            const registry: RegistryView = .{
                .keys = registered.keys,
                .buckets = @ptrCast(&registered.buckets),
                .capacity = registered.buckets.len,
            };

            defer cursor.deinit(allocator);

            for (sources, 0..) |*source, owner| {
                if (source.indexedGraphReferences()) |indexed| {
                    if (indexed.count == 0) continue;

                    const values = memory.borrowIndirectTextColumn("attribute", "value", indexed.entries);
                    const graph_column = memory.borrowReadColumn(bool, "graph", indexed.entries);
                    const package_column = memory.borrowReadColumn(bool, "package_allowed", indexed.entries);
                    const packages = memory.borrowTextColumn("specifier", source.packages);

                    try graph.append(allocator, owner, .{
                        .directory = std.fs.path.dirname(entries[owner]) orelse ".",
                        .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                        .registry = &registry,
                        .candidates = &.{
                            .references = &.{},
                            .package_allowed = &.{},
                            .first = 0,
                            .indexed = &.{
                                .values = @ptrCast(&values),
                                .graph = @ptrCast(&graph_column),
                                .packages = @ptrCast(&package_column),
                                .count = indexed.entries.len,
                            },
                        },
                    });

                    continue;
                }

                cursor.reset(&source.node);

                const directory = std.fs.path.dirname(entries[owner]) orelse ".";
                const packages = memory.borrowTextColumn("specifier", source.packages);
                var first: usize = 0;

                while (try cursor.batch(allocator, &batch_values, &package_allowed)) |count| {
                    try graph.append(allocator, owner, .{
                        .directory = directory,
                        .packages = &.{ .items = @ptrCast(&packages), .length = packages.count },
                        .registry = &registry,
                        .candidates = &.{ .references = batch_values[0..count], .package_allowed = package_allowed[0..count], .first = first, .indexed = null },
                    });

                    first += count;
                }
            }

            @memset(graph.offsets[graph.next_owner .. sources.len + 1], graph.targets.items.len);

            return .{
                .offsets = graph.offsets,
                .targets = graph.targets.items,
                .issues = @ptrCast(graph.issues.items),
                .references = graph.references.items,
            };
        }
        pub fn link(allocator: std.mem.Allocator, source: *const ModuleSet.Source, row: u64) std.mem.Allocator.Error!Link {
            if (source.indexedGraphReferences()) |indexed| {
                const selection = indexed.entries[@intCast(row)];

                return .{ .node = selection.node, .attribute = selection.attribute.? };
            }

            var cursor: Tree.Cursor = .{};

            defer cursor.deinit(allocator);
            cursor.reset(&source.node);

            const selection = (try cursor.seek(allocator, true, row)).?;

            return .{ .node = selection.node, .attribute = selection.attribute.? };
        }

        const Graph = struct {
            offsets: []u64,
            targets: std.ArrayList(u64) = .empty,
            issues: std.ArrayList(u8) = .empty,
            references: std.ArrayList(u64) = .empty,
            next_owner: usize = 0,
            fn append(self: *Graph, allocator: std.mem.Allocator, owner: usize, request: Edges) std.mem.Allocator.Error!void {
                @memset(self.offsets[self.next_owner .. owner + 1], self.targets.items.len);

                self.next_owner = owner + 1;
                var arena = std.heap.ArenaAllocator.init(allocator);

                defer arena.deinit();

                var buffer: [512]u8 = undefined;
                var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

                const result = publish.executeIn(scratch.allocator(), &request) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => unreachable,
                };

                try self.targets.appendSlice(allocator, result.targets);
                try self.issues.appendSlice(allocator, result.issues);
                try self.references.appendSlice(allocator, result.references);
            }
        };
    };
};

pub const Text = struct {
    const SourceRow = ModuleSyntax.Source;
    const Validation = ModuleSyntax.Result;
    pub const TextSource = struct { path: []const u8, source: []const u8, packages: []const @import("frontend").project.Package = &.{} };

    pub const TextResult = struct {
        arena: std.heap.ArenaAllocator,
        dependency_order: []const usize = &.{},
        parsed: []dsl.XmlResult,
        inputs: []const SourceRow = &.{},
        selected: []const SourceRow = &.{},
        validated: ?Validation = null,
        value: union(enum) { data: []const Module, diagnostic: Diagnostic },
        pub fn deinit(self: *TextResult) void {
            if (self.validated) |*validated| validated.deinit();
            for (self.parsed) |*parsed| parsed.deinit();

            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub fn parseModules(allocator: std.mem.Allocator, sources: []const TextSource) std.mem.Allocator.Error!TextResult {
        return parse(allocator, sources, null);
    }
    /// Validates all inputs, then selects the entry and its dependencies in input order.
    pub fn parseReachableModules(allocator: std.mem.Allocator, sources: []const TextSource, entry: []const u8) !TextResult {
        var selection: Selection = .{ .path = entry };
        var result = try parse(allocator, sources, &selection);

        errdefer result.deinit();

        if (result.value == .data) {
            const owned = result.arena.allocator();
            const marks = selection.marks orelse return error.MissingParserEntry;
            const selected = try owned.alloc(SourceRow, selection.count);
            var count: usize = 0;

            for (result.inputs, marks) |*source, mark| {
                if (mark == 0) continue;

                selected[count] = source.*;
                count += 1;
            }

            result.selected = selected;
        }

        return result;
    }
    fn parse(allocator: std.mem.Allocator, sources: []const TextSource, selection: ?*Selection) std.mem.Allocator.Error!TextResult {
        var arena = std.heap.ArenaAllocator.init(allocator);
        var parsed: std.ArrayList(dsl.XmlResult) = .empty;

        errdefer {
            for (parsed.items) |*item| item.deinit();

            arena.deinit();
        }

        const temporary = arena.allocator();
        const inputs = try temporary.alloc(SourceRow, sources.len);

        try parsed.ensureTotalCapacity(temporary, sources.len);

        for (sources, 0..) |source, index| {
            const item = try @import("frontend").parseIndexedXml(allocator, source.source);

            parsed.appendAssumeCapacity(item.xml);

            switch (item.xml.value) {
                .diagnostic => |issue| return .{ .arena = arena, .parsed = parsed.items, .value = .{ .diagnostic = .{ .source_index = index, .issue = issue } } },
                .node => |node| inputs[index] = .{ .path = source.path, .node = node, .packages = source.packages, .references = item.references },
            }
        }

        const validated = try validateSelection(allocator, inputs, selection);

        if (validated.value == .data) {
            for (inputs, parsed.items) |*input, *item| markSchema(input, &item.value.node);
        }

        return .{ .arena = arena, .parsed = parsed.items, .inputs = inputs, .validated = validated, .dependency_order = validated.dependency_order, .value = switch (validated.value) {
            .data => |data| .{ .data = data },
            .diagnostic => |issue| .{ .diagnostic = issue },
        } };
    }
};

pub const References = struct {
    const ast = dsl.ast;
    const generated = @import("rx_options").generated_graph;
    const model = @import("frontend").xml_references;
    pub const Entry = model.Entry;
    const Seed = @import("dependency_graph/seed.zig").References;
    pub const Cursor = Seed.Cursor;
    pub const Iterator = struct {
        indexed: ?[]const Entry = null,
        fallback: if (generated) Tree.Cursor else Seed.Cursor = .{},
        pub fn reset(self: *Iterator, node: *const ast.Node, indexed: ?*const model.Index) void {
            self.indexed = if (indexed) |index| model.forNode(index, node) else null;

            if (self.indexed == null) self.fallback.reset(node);
        }

        pub fn deinit(self: *Iterator, allocator: std.mem.Allocator) void {
            self.fallback.deinit(allocator);
        }
        pub fn next(self: *Iterator, allocator: std.mem.Allocator, comptime graph_only: bool) std.mem.Allocator.Error!?Entry {
            if (self.indexed) |entries| {
                const selected = if (comptime generated)
                    try Tree.indexed(allocator, entries, graph_only)
                else
                    Seed.indexed(entries, graph_only);

                if (selected) |row| {
                    self.indexed = entries[0..row];

                    return entries[row];
                }

                self.indexed = &.{};

                return null;
            }

            if (comptime generated) return self.fallback.seek(allocator, graph_only, 0);

            while (try self.fallback.next(allocator)) |node| {
                switch (Seed.findSeed(node, graph_only)) {
                    .skip => continue,
                    .missing => return .{ .node = node },
                    .selected => |selection| return .{
                        .node = node,
                        .attribute = selection.attribute,
                        .target = selection.target,
                        .role = selection.role,
                        .package_allowed = selection.package_allowed,
                        .graph = selection.graph,
                    },
                }
            }

            return null;
        }
    };
    pub const Tree = struct {
        const zx = @import("zx");
        const layout = @import("root.zig").astLayout;
        const rule = @import("generated_rx_ast_reference_next");
        const SeekInput = std.meta.Child(rule.Input);

        pub const Cursor = struct {
            root: ?[1][]const u8 = null,
            pending: std.ArrayList([]const u8) = .empty,
            pub fn reset(self: *@This(), root: *const ast.Node) void {
                std.debug.assert(self.pending.items.len == 0);

                self.root = .{std.mem.asBytes(root)};
            }

            pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
                self.pending.deinit(allocator);
            }
            pub fn borrow(self: *const @This(), comptime Wire: type, _: *const std.mem.Allocator) Wire {
                const geometry = comptime layout(std.meta.Child(@FieldType(Wire, "layout")));

                return .{
                    .pending = if (self.root) |*root| root else self.pending.items,
                    .layout = &geometry,
                };
            }
            fn retainPending(self: *@This(), allocator: std.mem.Allocator, pending: []const []const u8) std.mem.Allocator.Error!void {
                if (pending.ptr == self.pending.items.ptr) {
                    self.pending.shrinkRetainingCapacity(pending.len);
                } else {
                    try self.pending.ensureTotalCapacity(allocator, pending.len);

                    self.pending.clearRetainingCapacity();
                    self.pending.appendSliceAssumeCapacity(pending);
                }

                self.root = null;
            }
            pub fn seek(self: *@This(), allocator: std.mem.Allocator, graph_only: bool, skip: u64) std.mem.Allocator.Error!?Entry {
                var buffer: [1024]u8 = undefined;
                var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
                var arena = std.heap.ArenaAllocator.init(first.allocator());

                defer arena.deinit();

                const request: SeekInput = .{
                    .cursor = &self.borrow(std.meta.Child(std.meta.Child(@FieldType(SeekInput, "cursor"))), &allocator),
                    .indexed = null,
                    .graph_only = graph_only,
                    .skip = skip,
                };

                const step = zx.columns.invoke(rule.executeValue, arena.allocator(), &request) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                    else => unreachable,
                };

                try self.retainPending(allocator, step.pending);

                return if (step.reference) |item| fromWire(item) else null;
            }
            pub fn batch(self: *@This(), allocator: std.mem.Allocator, references_arg: [][]const u8, packages_arg: []u8) std.mem.Allocator.Error!?usize {
                var buffer: [4096]u8 = undefined;
                var first = std.heap.BufferFirstAllocator.init(&buffer, allocator);
                var arena = std.heap.ArenaAllocator.init(first.allocator());

                defer arena.deinit();

                const entry = @import("generated_rx_ast_reference_batch");
                const Request = std.meta.Child(entry.Input);

                const result = entry.executeValue(arena.allocator(), &.{
                    .cursor = &self.borrow(std.meta.Child(@FieldType(Request, "cursor")), &allocator),
                    .capacity = references_arg.len,
                }) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                    else => unreachable,
                };

                try self.retainPending(allocator, result.pending);
                if (result.references.len == 0) return null;

                @memcpy(references_arg[0..result.references.len], result.references);
                @memcpy(packages_arg[0..result.packages.len], result.packages);

                return result.references.len;
            }
        };
        fn indexed(allocator: std.mem.Allocator, entries: []const Entry, graph_only: bool) std.mem.Allocator.Error!?usize {
            if (entries.len == 0) return null;

            if (!graph_only) {
                // The graph flag is irrelevant in the complete indexed sequence.
                return entries.len - 1;
            }

            const graph = zx.memory.borrowReadColumn(bool, "graph", entries);
            var bytes: [512]u8 = undefined;
            var local = std.heap.BufferFirstAllocator.init(&bytes, allocator);
            var arena = std.heap.ArenaAllocator.init(local.allocator());

            defer arena.deinit();

            const result = zx.columns.invoke(rule.executeValue, arena.allocator(), &SeekInput{
                .cursor = null,
                .indexed = &.{ .graph = @ptrCast(&graph), .count = entries.len },
                .graph_only = graph_only,
                .skip = 0,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            return if (result.index) |row| @intCast(row) else null;
        }
        pub fn fromWire(item: anytype) Entry {
            const node: *const ast.Node = @ptrCast(@alignCast(item.node.ptr));
            const raw = item.attribute orelse return .{ .node = node };

            return .{
                .node = node,
                .attribute = @ptrCast(@alignCast(raw.ptr)),
                .target = @fromBackingInt(@intCast(@backingInt(item.target))),
                .role = @fromBackingInt(@intCast(@backingInt(item.role))),
                .package_allowed = item.package_allowed,
                .graph = item.graph,
            };
        }
    };
};
