const std = @import("std");
const zx = @import("zx");
const ast = @import("rx_ast");
const rx_schema = @import("schema.zig");
const flow = @import("steps.zig").flow;
const ModuleSyntax = @This();
const references = @import("frontend").xml_references;
pub const IndexedFlow = references.Flow;
pub const ValidatedSchema = opaque {};

pub const Source = struct {
    path: []const u8,
    alias_root: []const u8 = "",
    node: ast.Node,
    packages: []const @import("frontend").project.Package = &.{},
    package_prefixes: []const []const u8 = &.{},
    path_prefixes: []const @import("frontend").project.PathPrefix = &.{},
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
        const node: *const ast.Node = @ptrCast(@alignCast(schema));

        return ast.sameStorage(&self.node, node);
    }
};

pub fn markIndexedSchema(source: *Source) void {
    const index = source.references orelse return;

    markSchema(source, references.root(index));
}

// The witness borrows the immutable root of a successfully decoded Module.
pub fn markSchema(source: *Source, node: *const ast.Node) void {
    if (ast.sameStorage(&source.node, node)) source.schema = @ptrCast(node);
}

pub const Module = struct {
    path: []const u8,
    data: flow.Module.Data,
};

pub const Diagnostic = struct {
    source_index: usize,
    issue: ast.Diagnostic,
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

const HostError = std.mem.Allocator.Error || error{InternalOverflow};

pub fn validate(allocator: std.mem.Allocator, sources: []const Source) HostError!Result {
    return validateAs(Module, allocator, sources);
}

pub fn validatePaths(allocator: std.mem.Allocator, sources: []const Source) HostError!PathsResult {
    return validateAs([]const u8, allocator, sources);
}

fn validateAs(comptime Item: type, allocator: std.mem.Allocator, sources: []const Source) HostError!Outcome(Item) {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const modules: ?[]Module = if (Item == Module) try owned.alloc(Module, sources.len) else null;
    var schemas = std.heap.ArenaAllocator.init(allocator);

    defer schemas.deinit();

    var decode: Decode = .{ .allocator = owned, .schemas = schemas.allocator(), .modules = modules, .sources = sources };

    const order, const normalized = decode.run(allocator) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (err == error.InternalOverflow) return error.InternalOverflow;

        return .{ .arena = arena, .value = .{ .diagnostic = .{ .source_index = decode.row, .issue = decode.reporter.diagnostic.? } } };
    };

    return .{ .arena = arena, .dependency_order = order, .value = .{ .data = if (Item == Module) modules.? else normalized } };
}

const Decode = struct {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRegisterGraphModules", "rx_register_graph_modules");
    const LocalPrefix = @import("frontend").project.LocalPrefix;

    allocator: std.mem.Allocator,
    schemas: std.mem.Allocator,
    modules: ?[]Module,
    sources: []const Source,
    local_prefixes: [][]const LocalPrefix = &.{},
    row: usize = 0,
    reporter: ast.Reporter = .{},
    fn run(self: *Decode, backing: std.mem.Allocator) (ast.Error || error{InternalOverflow})!struct { []const usize, []const []const u8 } {
        self.local_prefixes = try self.schemas.alloc([]const LocalPrefix, self.sources.len);

        @memset(self.local_prefixes, &.{});

        const source_paths = zx.memory.borrowTextColumn("path", self.sources);
        const Registry = @import("frontend").project.source_index.Map;
        var buffer: [512]u8 align(@alignOf(u64)) = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, backing);
        const buckets = try Registry.bucketsFor(scratch.allocator(), self.sources.len);

        defer scratch.allocator().free(buckets);

        const input: rule.ValueInput = .{
            .source = zx.columns.pointer(@FieldType(rule.ValueInput, "source"), &source_paths),
            .count = self.sources.len,
            .buckets = buckets,
        };

        const registered = rule.executeCanonical(self.allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            error.InvalidDsl => return error.InvalidDsl,
            else => unreachable,
        };

        for (registered.keys, 0..) |path, row| {
            self.row = row;

            try self.module(path);
        }

        if (registered.issue) |message| {
            self.row = registered.keys.len;

            return self.fail(message);
        }

        const order = try DependencyGraph.validateGraph(self, backing, registered);

        return .{ order, registered.keys };
    }
    fn module(self: *Decode, path: []const u8) ast.Error!void {
        const source = &self.sources[self.row];
        const seq = source.callSequence();

        if (self.modules != null or !source.hasSchema()) {
            try rx_schema.validateTree(self.schemas, self.allocator, source.node, &self.reporter, false, seq == null or seq.?.missing != null, true);
        }

        const extracted = try extractLocalPrefixes(self.schemas, source.node);

        self.local_prefixes[self.row] = extracted.items;

        if (extracted.items.len != 0) {
            const project = @import("frontend").project;

            if (try project.findLocalPrefixIssue(self.allocator, extracted.items, source.path_prefixes)) |issue| {
                return self.reporter.fail(.{
                    .code = .context,
                    .location = extracted.locations[issue.bad_index],
                    .element = "Prefix",
                    .attribute = "from",
                    .message = issue.message,
                });
            }
        }

        if (self.modules) |items| {
            items[self.row] = .{ .path = path, .data = try flow.Module.decode(self.allocator, source.node, &self.reporter, seq) };
        }
    }
    fn extractLocalPrefixes(allocator: std.mem.Allocator, node: ast.Node) std.mem.Allocator.Error!struct { items: []const LocalPrefix, locations: []const ast.Location } {
        var count: usize = 0;

        for (node.children) |child| {
            if (std.mem.eql(u8, child.name, "Prefix")) count += 1;
        }

        if (count == 0) return .{ .items = &.{}, .locations = &.{} };

        const items = try allocator.alloc(LocalPrefix, count);
        const locations = try allocator.alloc(ast.Location, count);
        var idx: usize = 0;

        for (node.children) |child| {
            if (!std.mem.eql(u8, child.name, "Prefix")) continue;

            var name: []const u8 = "";
            var target: []const u8 = "";

            for (child.attributes) |attr| {
                if (std.mem.eql(u8, attr.name, "as")) {
                    name = attr.value;
                } else if (std.mem.eql(u8, attr.name, "from")) {
                    target = attr.value;
                }
            }

            items[idx] = .{ .name = name, .target = target };
            locations[idx] = child.location;
            idx += 1;
        }

        return .{ .items = items, .locations = locations };
    }
    fn fail(self: *Decode, message: []const u8) ast.Error {
        const node = self.sources[self.row].node;

        return self.reporter.fail(.{ .code = .context, .location = node.location, .element = node.name, .message = message });
    }
};

const DependencyGraph = struct {
    fn validateGraph(decode: *Decode, backing: std.mem.Allocator, registry: anytype) (ast.Error || error{InternalOverflow})![]const usize {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const temporary = arena.allocator();
        const sources = decode.sources;
        const rule = zx.facade.Operation(@import("generated_rx_facade"), "GraphSelection", "graph_selection");
        const Request = rule.ValueInput;
        const SourcesField = @FieldType(Request, "sources");
        const Input = zx.facade.DerefOne(SourcesField);
        const AliasRootsField = @FieldType(Input, "alias_roots");
        const AliasRootsInput = zx.facade.DerefOne(AliasRootsField);
        const RefLayoutField = @FieldType(Input, "reference_layout");
        const RegistryField = @FieldType(Input, "registry");
        const RegistryInput = zx.facade.DerefOne(RegistryField);
        const BucketsField = @FieldType(RegistryInput, "buckets");
        const memory = zx.memory;
        const layout = comptime @import("root.zig").astLayout(zx.facade.DerefOne(@FieldType(Input, "layout")));
        const nodes = memory.borrowReadColumn(ast.Node, "node", sources);
        const alias_roots = memory.borrowTextColumn("alias_root", sources);
        const prefix_slice: []const []const u8 = if (sources.len != 0) sources[0].package_prefixes else &.{};
        const package_prefixes = memory.borrowTextSlice(prefix_slice);
        const packages = memory.borrowListPath([]const u8, &.{"packages"}, &.{"specifier"}, sources);
        const indices = try temporary.alloc(?[]const u8, sources.len);

        for (sources, indices) |*source, *index| {
            index.* = if (source.indexedGraphReferences()) |indexed|
                std.mem.sliceAsBytes(if (indexed.count == 0) indexed.entries[0..0] else indexed.entries)

            else
                null;
        }

        const Reference = References.Entry;

        const ref_layout: zx.facade.DerefOne(RefLayoutField) = .{
            .width = @sizeOf(Reference),
            .node = @offsetOf(Reference, "node"),
            .attribute = @offsetOf(Reference, "attribute"),
            .value_width = @sizeOf([]const u8),
            .graph = @offsetOf(Reference, "graph"),
            .packages = @offsetOf(Reference, "package_allowed"),
        };

        const buckets_val: zx.facade.DerefOne(BucketsField) = .{ .values = registry.buckets };
        const registry_val: RegistryInput = .{ .keys = registry.keys, .buckets = buckets_val, .capacity = registry.buckets.len };
        const alias_roots_val: AliasRootsInput = .{ .items = zx.columns.pointer(@FieldType(AliasRootsInput, "items"), &alias_roots), .length = alias_roots.count };
        const package_prefixes_val: AliasRootsInput = .{ .items = zx.columns.pointer(@FieldType(AliasRootsInput, "items"), &package_prefixes), .length = package_prefixes.count };
        const PathPrefixesField = @FieldType(Input, "path_prefixes");
        const PathPrefixSlice = std.meta.Elem(@typeInfo(PathPrefixesField).optional.child);
        const path_prefixes = try temporary.alloc(PathPrefixSlice, sources.len);

        for (sources, path_prefixes) |source, *dst| {
            dst.* = zx.columns.view(PathPrefixSlice, source.path_prefixes);
        }

        const LocalPrefixesField = @FieldType(Input, "local_prefixes");
        const LocalPrefixSlice = std.meta.Elem(@typeInfo(LocalPrefixesField).optional.child);
        const local_prefixes = try temporary.alloc(LocalPrefixSlice, sources.len);

        for (decode.local_prefixes, local_prefixes) |items, *dst| {
            dst.* = zx.columns.view(LocalPrefixSlice, items);
        }

        const sources_val: Input = .{
            .nodes = zx.columns.pointer(@FieldType(Input, "nodes"), &nodes),
            .alias_roots = alias_roots_val,
            .package_prefixes = package_prefixes_val,
            .path_prefixes = path_prefixes,
            .local_prefixes = local_prefixes,
            .packages = zx.columns.pointer(@FieldType(Input, "packages"), &packages),
            .indices = indices,
            .reference_layout = ref_layout,
            .registry = registry_val,
            .layout = layout,
        };

        const result = rule.executeCanonical(temporary, .{
            .sources = sources_val,
            .selection = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (result.diagnostic) |issue| {
            decode.row = @intCast(issue.owner);
            const site = issue.site.?;

            return decode.reporter.fail(.{
                .code = .context,
                .location = std.mem.bytesToValue(ast.Location, site.location),
                .element = site.element,
                .attribute = site.attribute,
                .message = issue.message,
            });
        }

        std.debug.assert(result.count == sources.len and result.order.len == sources.len);

        const native_width = @sizeOf(usize) == @sizeOf(u64) and @alignOf(u64) >= @alignOf(usize);

        if (comptime native_width) return decode.allocator.dupe(usize, @ptrCast(result.order));

        const order = try decode.allocator.alloc(usize, result.order.len);

        for (order, result.order) |*target, value| target.* = @intCast(value);

        return order;
    }
};

pub const Text = struct {
    const SourceRow = ModuleSyntax.Source;
    const Validation = ModuleSyntax.Result;
    pub const TextSource = struct { path: []const u8, source: []const u8, alias_root: []const u8 = "", packages: []const @import("frontend").project.Package = &.{}, package_prefixes: []const []const u8 = &.{}, path_prefixes: []const @import("frontend").project.PathPrefix = &.{} };

    pub const TextResult = struct {
        arena: std.heap.ArenaAllocator,
        dependency_order: []const usize = &.{},
        parsed: []ast.XmlResult,
        inputs: []const SourceRow = &.{},
        validated: ?Validation = null,
        value: union(enum) { data: []const Module, diagnostic: Diagnostic },
        pub fn deinit(self: *TextResult) void {
            if (self.validated) |*validated| validated.deinit();
            for (self.parsed) |*parsed| parsed.deinit();

            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub fn parseModules(allocator: std.mem.Allocator, sources: []const TextSource) HostError!TextResult {
        var arena = std.heap.ArenaAllocator.init(allocator);
        var parsed: std.ArrayList(ast.XmlResult) = .empty;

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
                .node => |node| inputs[index] = .{ .path = source.path, .node = node, .alias_root = source.alias_root, .packages = source.packages, .package_prefixes = source.package_prefixes, .path_prefixes = source.path_prefixes, .references = item.references },
            }
        }

        const validated = try validate(allocator, inputs);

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
    pub const Entry = @import("frontend").xml_references.Entry;
};
