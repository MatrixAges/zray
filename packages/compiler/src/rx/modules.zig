const std = @import("std");
const dsl = @import("dsl");
const flow = @import("steps.zig").flow;
const ModuleSyntax = @This();
const paths = @import("root.zig").Paths;
const references = @import("frontend").xml_references;
const generated_graph = @import("rx_options").generated_graph;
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

    const owned = arena.allocator();
    const modules: ?[]Module = if (Item == Module) try owned.alloc(Module, sources.len) else null;
    var schemas = std.heap.ArenaAllocator.init(allocator);

    defer schemas.deinit();

    var decode: Decode = .{ .allocator = owned, .schemas = schemas.allocator(), .modules = modules, .sources = sources };

    const order, const normalized = decode.run(allocator, selection) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = .{ .source_index = decode.row, .issue = decode.reporter.diagnostic.? } } };
    };

    return .{ .arena = arena, .dependency_order = order, .value = .{ .data = if (Item == Module) modules.? else normalized } };
}

const Decode = struct {
    const rule = if (generated_graph) @import("generated_rx_register_graph_modules") else void;
    const Slot = if (generated_graph) std.meta.Child(@FieldType(rule.zx_pending, "store_0")) else void;

    allocator: std.mem.Allocator,
    schemas: std.mem.Allocator,
    modules: ?[]Module,
    sources: []const Source,
    row: usize = 0,
    reporter: dsl.Reporter = .{},
    store_0: if (generated_graph) *Slot else void = undefined,
    fn run(self: *Decode, backing: std.mem.Allocator, selection: ?*Selection) dsl.Error!struct { []const usize, []const []const u8 } {
        if (comptime !generated_graph) return .{ &.{}, try self.seed() };

        const zx = @import("zx");
        const source_paths = zx.memory.borrowTextColumn("path", self.sources);
        const Registry = @import("frontend").project.source_index.Map;
        var buffer: [512]u8 align(@alignOf(u64)) = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, backing);
        const buckets = try Registry.bucketsFor(scratch.allocator(), self.sources.len);

        defer scratch.allocator().free(buckets);

        const first: std.meta.Child(Slot) = .{ .row = 0, .path = null, .message = null };
        var slot: Slot = &first;
        self.store_0 = &slot;

        const input: std.meta.Child(rule.Input) = .{
            .source = @ptrCast(&source_paths),
            .count = self.sources.len,
            .buckets = buckets,
        };

        const registered = rule.executeIn(self.allocator, &input, self) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            error.InvalidDsl => return error.InvalidDsl,
            else => unreachable,
        };

        const order = try DependencyGraph.validateGraph(self, backing, registered, selection);

        return .{ order, registered.keys };
    }

    pub fn commit(self: *Decode, pending: if (generated_graph) rule.zx_pending else void) dsl.Error!void {
        const effect = pending.store_0 orelse return;

        self.row = @intCast(effect.row);

        if (effect.message) |message| return self.fail(message);
        try self.module(effect.path.?);
    }
    fn seed(self: *Decode) dsl.Error![]const []const u8 {
        const normalized = try self.allocator.alloc([]const u8, self.sources.len);

        for (self.sources, normalized, 0..) |source, *slot, row| {
            self.row = row;

            const path = paths.normalize(self.allocator, source.path) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return self.fail("Module registration requires a project relative .rx file path inside the project root");
            };

            for (normalized[0..row]) |previous| {
                if (std.mem.eql(u8, previous, path)) return self.fail("Module file path is already registered");
            }

            slot.* = path;

            try self.module(path);
        }

        return normalized;
    }
    fn module(self: *Decode, path: []const u8) dsl.Error!void {
        const source = &self.sources[self.row];

        if (self.modules) |items| {
            items[self.row] = .{ .path = path, .data = try flow.Module.decode(self.allocator, source.node, &self.reporter, source.callSequence()) };
        } else if (!source.hasSchema()) {
            _ = try flow.Module.decode(self.schemas, source.node, &self.reporter, source.callSequence());
        }
    }
    fn fail(self: *Decode, message: []const u8) dsl.Error {
        const node = self.sources[self.row].node;

        return self.reporter.fail(.{ .code = .context, .location = node.location, .element = node.name, .message = message });
    }
};

const DependencyGraph = struct {
    pub const SelectedModules = struct {
        path: []const u8,
        rows: ?[]const usize = null,
    };
    fn validateGraph(decode: *Decode, backing: std.mem.Allocator, registry: anytype, selection: ?*SelectedModules) dsl.Error![]const usize {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const temporary = arena.allocator();
        const sources = decode.sources;
        const rule = @import("generated_graph_selection");
        const Request = std.meta.Child(rule.Input);
        const Input = std.meta.Child(@FieldType(Request, "sources"));
        const zx = @import("zx");
        const memory = zx.memory;
        const layout = comptime @import("root.zig").astLayout(std.meta.Child(@FieldType(Input, "layout")));
        const nodes = memory.borrowReadColumn(dsl.ast.Node, "node", sources);
        const packages = memory.borrowListPath([]const u8, &.{"packages"}, &.{"specifier"}, sources);
        const indices = try temporary.alloc(?[]const u8, sources.len);

        for (sources, indices) |*source, *index| {
            index.* = if (source.indexedGraphReferences()) |indexed|
                std.mem.sliceAsBytes(if (indexed.count == 0) indexed.entries[0..0] else indexed.entries)

            else
                null;
        }

        const Reference = References.Entry;
        const Entry = std.meta.Child(@typeInfo(@FieldType(Request, "selection")).optional.child);
        const spellings = zx.columns.view(std.meta.Child(@FieldType(Entry, "spellings")), memory.borrowTextColumn("path", sources));

        const result = rule.executeValue(temporary, &.{
            .sources = &.{
                .nodes = @ptrCast(&nodes),
                .packages = @ptrCast(&packages),
                .indices = indices,
                .reference_layout = &.{
                    .width = @sizeOf(Reference),
                    .attribute = @offsetOf(Reference, "attribute"),
                    .value_width = @sizeOf([]const u8),
                    .graph = @offsetOf(Reference, "graph"),
                    .packages = @offsetOf(Reference, "package_allowed"),
                },
                .registry = &.{ .keys = registry.keys, .buckets = &.{ .values = registry.buckets }, .capacity = registry.buckets.len },
                .layout = &layout,
            },
            .selection = if (selection) |request| &.{ .path = request.path, .spellings = &spellings } else null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.diagnostic) |issue| {
            decode.row = @intCast(issue.owner);

            const link = if (issue.indexed) |row|
                sources[decode.row].indexedGraphReferences().?.entries[@intCast(row)]
            else
                References.Tree.fromWire(issue.raw.?);

            const attribute = link.attribute.?;

            return decode.reporter.fail(.{
                .code = .context,
                .location = attribute.value_location,
                .element = link.node.name,
                .attribute = attribute.name,
                .message = issue.message,
            });
        }

        std.debug.assert(result.count == sources.len and result.order.len == sources.len);

        const native_width = @sizeOf(usize) == @sizeOf(u64) and @alignOf(u64) >= @alignOf(usize);
        const order = try copyOrder(decode.allocator, result.order, native_width);

        if (result.selected) |rows| selection.?.rows = try copyOrder(decode.allocator, rows, native_width);

        return order;
    }
    fn copyOrder(allocator: std.mem.Allocator, rows: []const u64, comptime native_width: bool) std.mem.Allocator.Error![]const usize {
        if (comptime native_width) return allocator.dupe(usize, @ptrCast(rows));

        const order = try allocator.alloc(usize, rows.len);

        for (order, rows) |*target, value| target.* = @intCast(value);

        return order;
    }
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
            const rows = selection.rows orelse return error.MissingParserEntry;
            const selected = try owned.alloc(SourceRow, rows.len);

            for (selected, rows) |*source, row| source.* = result.inputs[row];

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
