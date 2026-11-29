const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const Graph = @import("../inference/types.zig");
const Prepared = @import("prepare.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Source = PortSource;
const generated = @import("rx_options").generated_graph;

pub const Ports = struct {
    owners: []const u64 = &.{},
    types: []const zx.ir.TypeId = &.{},
    pub const Pair = struct {
        owner: usize,
        input: zx.ir.TypeId,
        output: zx.ir.TypeId,
        next: usize,
    };

    pub fn seedAt(self: Ports, start: usize) ?Pair {
        if (start == self.owners.len) return null;

        const owner = self.owners[start];
        var end = start + 2;

        while (end < self.owners.len and self.owners[end] == owner) : (end += 2) {}

        return .{ .owner = @intCast(owner), .input = self.types[end - 2], .output = self.types[end - 1], .next = end };
    }
};

pub fn resolve(temporary: std.mem.Allocator, graph: *Graph, modules: []const Prepared.Module, source_map: SourceMap) zx.Error!Ports {
    var source = Source{ .allocator = temporary };

    try source.collect(modules);

    const owners = source.entries.items(.module);

    if (owners.len == 0) return .{};

    var parsed = try frontend.parseModule(temporary, source.text, modules[@intCast(owners[0])].source.path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return fail(graph, source, source_map, issue);

    switch (parsed) {
        .native => |native| {
            const program = native.value.parsed.ast;
            const view = frontend.type_views.Native{ .items = program.declarations };

            if (!validSeed(source, view, program.imports.len, program.constants.len, program.contracts.len, program.body != null, program.has_store)) return invalid(graph, source, source_map);

            return resolveDeclarations(graph, modules, source, source_map, view);
        },
        .indexed => |indexed| if (comptime @TypeOf(indexed) != void) {
            const output = indexed.output;

            if (comptime generated) {
                if (!validIndexed(source, indexed.source, output)) return invalid(graph, source, source_map);

                return resolveIndexed(graph, modules, &source, source_map, indexed.source, output);
            }

            const view = frontend.type_views.Indexed(@TypeOf(output)){ .source = indexed.source, .storage = output };

            if (!validSeed(source, view, output.imports.len, output.constants.len, output.contracts.len, output.body != null, output.has_store)) return invalid(graph, source, source_map);

            return resolveDeclarations(graph, modules, source, source_map, view);
        } else unreachable,
    }
}

fn validIndexed(source: Source, text: []const u8, output: anytype) bool {
    const admission = validateIndexed(text, output, source.names, null);

    return admission.valid and admission.mismatch == null;
}

fn validSeed(source: Source, view: anytype, imports: usize, constants: usize, contracts: usize, body: bool, store: bool) bool {
    if (imports != 0 or constants != 0 or contracts != 0 or body or store) return false;

    const declarations = view.declarations();

    if (declarations.count() != source.names.len) return false;

    var iterator = declarations.iterator();

    for (source.names) |name| {
        if (!std.mem.eql(u8, iterator.next().?.name.text, name)) return false;
    }

    return true;
}

fn resolveIndexed(graph: *Graph, modules: []const Prepared.Module, source: *const Source, source_map: SourceMap, text: []const u8, output: anytype) zx.Error!Ports {
    const owners = source.entries.items(.module);
    const types = try source.allocator.alloc(zx.ir.TypeId, owners.len);
    comptime _ = zx.memory.borrowNamedRows("type_id", @as([]const zx.ir.Export, &.{}));
    const imports = zx.memory.borrowReadColumn([]const zx.ir.Export, "type_imports", modules);
    var scratch = std.heap.ArenaAllocator.init(graph.scratch);

    defer scratch.deinit();

    const request: frontend.type_batch.Request = .{
        .allocator = graph.types.allocator,
        .target = &graph.types.items,
        .ids = types,
        .resolved = &graph.types.resolved,
        .grouping = .{ .owners = owners, .imports = &imports },
    };

    if (try frontend.type_batch.resolve(&scratch, request, text, output)) |issue| return fail(graph, source.*, source_map, issue);

    return .{ .owners = owners, .types = types };
}

fn resolveDeclarations(graph: *Graph, modules: []const Prepared.Module, source: Source, source_map: SourceMap, view: anytype) zx.Error!Ports {
    const storage = if (comptime @hasField(@TypeOf(view), "storage")) .{ .types = view.storage.types, .type_order = view.storage.type_order } else .{};

    const resolving = if (comptime @hasField(@TypeOf(view), "storage"))
        frontend.type_views.Indexed(@TypeOf(storage)){ .source = view.source, .storage = storage }

    else
        frontend.type_views.Native{ .items = &.{} };

    const previous_reporter = graph.types.reporter;
    const previous_aliases = graph.types.aliases;
    var reporter: zx.Reporter = .{};
    graph.types.reporter = &reporter;

    defer {
        graph.types.reporter = previous_reporter;
        graph.types.aliases = previous_aliases;
    }

    const owners = source.entries.items(.module);
    const types = try source.allocator.alloc(zx.ir.TypeId, owners.len);
    var declarations = view.declarations().iterator();
    var start: usize = 0;

    while (start < owners.len) {
        const group = ownerGroup(owners, start);

        graph.types.aliases = modules[group.owner].type_imports;

        for (types[start..group.end]) |*type_id| {
            const declaration = declarations.next().?;

            type_id.* = graph.types.resolveView(resolving, declaration.value) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return fail(graph, source, source_map, reporter.diagnostic.?);
            };
        }

        start = group.end;
    }

    return .{ .owners = owners, .types = types };
}

fn ownerGroup(owners: []const u64, start: usize) struct { owner: usize, end: usize } {
    const owner: usize = @intCast(owners[start]);
    var end = start + 1;

    while (end < owners.len and owners[end] == owner) : (end += 1) {}

    return .{ .owner = owner, .end = end };
}

fn invalid(graph: *Graph, source: Source, source_map: SourceMap) zx.Error {
    return graph.reporter.fail(.syntax, source.span(source_map, 0), "Args declarations must contain only ZX types");
}

fn fail(graph: *Graph, source: Source, source_map: SourceMap, issue: zx.Diagnostic) zx.Error {
    return graph.reporter.fail(issue.code, source.span(source_map, issue.span.start), try graph.allocator.dupe(u8, issue.message));
}

const validation = @import("generated_rx_args_validate");
const ValidationInput = std.meta.Child(validation.Input);
const Names = std.meta.Child(@FieldType(ValidationInput, "names"));

pub const Admission = struct { valid: bool, mismatch: ?usize };

pub fn validateIndexed(text: []const u8, output: anytype, expected: []const []const u8, ends: ?[]const u64) Admission {
    const names: Names = .{
        .text = text,
        .expected = expected,
        .declarations = zx.columns.slice(@FieldType(Names, "declarations"), output.declarations),
        .ends = ends,
    };

    const input: ValidationInput = .{
        .has_imports = output.imports.len != 0,
        .has_constants = output.constants.len != 0,
        .has_contracts = output.contracts.len != 0,
        .has_body = output.body != null,
        .has_store = output.has_store,
        .names = &names,
    };

    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const result = zx.columns.invoke(validation.executeValue, empty.allocator(), &input) catch unreachable;

    return .{ .valid = result.valid, .mismatch = if (result.mismatch) |row| @intCast(row) else null };
}

const PortSource = struct {
    const rx = @import("rx");
    const Declarations = @import("declarations.zig");
    const enabled = @import("rx_options").generated_graph;
    const Self = @This();
    const Entry = struct { module: u64, location: @FieldType(rx.ast.Node, "location"), attribute: *const rx.ast.Attribute, expression: []const u8 };

    allocator: std.mem.Allocator,
    text: []const u8 = &.{},
    entries: std.MultiArrayList(Entry) = .empty,
    names: []const []const u8 = &.{},
    ends: []const u64 = &.{},
    pub fn collect(self: *Self, modules: []const Prepared.Module) std.mem.Allocator.Error!void {
        for (modules, 0..) |module, index| {
            var work: Entries = .{ .source = self, .module = index };

            Declarations.walk(module.source.node, .Arguments, &work) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidFlow => unreachable,
            };
        }

        if (self.entries.len == 0) return;
        if (!enabled) return self.seed();

        const entries = self.entries.slice();
        const assemble = @import("generated_rx_args_source");
        const expressions = entries.items(.expression);

        const input: std.meta.Child(assemble.Input) = .{
            .owners = entries.items(.module),
            .expressions = expressions,
            .resource = @ptrCast(&self.allocator),
        };

        const result = zx.columns.invoke(assemble.executeValue, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.text = result.text;
        self.names = result.names;
        self.ends = result.ends;
    }

    const Entries = struct {
        source: *Self,
        module: usize,
        pub fn append(self: *Entries, node: *const rx.ast.Node, ports: Declarations.Attributes) std.mem.Allocator.Error!void {
            const source = self.source;

            for ([_]*const rx.ast.Attribute{ ports.first, ports.second.? }) |attribute| {
                try source.entries.append(source.allocator, .{ .module = self.module, .location = node.location, .attribute = attribute, .expression = attribute.value });
            }
        }
    };
    fn seed(self: *Self) std.mem.Allocator.Error!void {
        const entries = self.entries.slice();
        const names = try self.allocator.alloc([]const u8, entries.len);
        const ends = try self.allocator.alloc(u64, entries.len);
        var text: std.ArrayList(u8) = .empty;

        for (entries.items(.module), entries.items(.expression), 0..) |owner, expression, index| {
            const name = try std.fmt.allocPrint(self.allocator, "Rx{s}{d}", .{ if (index % 2 == 0) "Input" else "Output", owner });

            try text.appendSlice(self.allocator, "export type ");
            try text.appendSlice(self.allocator, name);
            try text.appendSlice(self.allocator, " = ");
            try text.appendSlice(self.allocator, expression);
            try text.append(self.allocator, '\n');

            ends[index] = text.items.len;
            names[index] = name;
        }

        self.text = text.items;
        self.names = names;
        self.ends = ends;
    }
    pub fn span(self: Self, source_map: SourceMap, offset: usize) zx.Span {
        const selected = self.locate(offset);
        const entry = self.entries.slice().get(selected.index);

        const location = if (selected.relative) |relative|
            rx.attributeLocation(entry.attribute.*, relative) orelse entry.attribute.value_location
        else
            entry.location;

        const start = source_map.base(@intCast(entry.module)) + location.offset;

        return .{ .start = start, .end = start };
    }

    const Location = struct { index: usize, relative: ?usize };

    fn locate(self: Self, offset: usize) Location {
        const expressions = self.entries.items(.expression);

        if (!enabled) {
            for (expressions, self.ends, 0..) |expression, end, index| {
                if (offset >= end) continue;

                const start = end - 1 - expression.len;

                return .{ .index = index, .relative = if (offset >= start) @intCast(offset - start) else null };
            }

            return .{ .index = self.ends.len - 1, .relative = null };
        }

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const result = @import("generated_rx_args_location").executeValue(empty.allocator(), &.{
            .expressions = expressions,
            .ends = self.ends,
            .offset = offset,
        }) catch unreachable;

        return .{ .index = @intCast(result.entry), .relative = if (result.relative) |relative| @intCast(relative) else null };
    }
};

pub const ConstraintPorts = struct {
    const Nodes = @import("../inference/nodes.zig");

    const Row = struct {
        input: Graph.Id,
        output: Graph.Id,
        input_fixed: bool,
        binding_end: u64 = 0,
        task_end: u64 = 0,
    };

    const Storage = std.MultiArrayList(Row);
    pub const Slice = Storage.Slice;

    pub fn reserve(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Slice {
        var storage: Storage = .empty;

        try storage.setCapacity(allocator, count);

        storage.len = count;

        return storage.slice();
    }
    pub fn initializeSeed(graph: *Graph, modules: []const Prepared.Module, source_map: SourceMap) zx.Error!Slice {
        const rows = try reserve(graph.types.allocator, modules.len);
        var declarations = zx.Arena.init(graph.scratch);

        defer declarations.deinit();

        const declared = try resolve(declarations.allocator(), graph, modules, source_map);

        try seed(graph, rows, modules, source_map, declared);

        return rows;
    }
    fn seed(graph: *Graph, destination: Slice, modules: []const Prepared.Module, source_map: SourceMap, declared: Ports) zx.Error!void {
        var rows = destination;
        var next = declared.seedAt(0);
        var position: usize = 0;

        while (position < modules.len) {
            const end = if (next) |pair| pair.owner else modules.len;

            if (position < end) {
                for (position..end) |index| {
                    const span = origin(modules[index], source_map, index);

                    rows.set(index, .{
                        .input = try graph.add(.unknown, span),
                        .output = try graph.add(.unknown, span),
                        .input_fixed = false,
                    });
                }

                position = end;

                continue;
            }

            const pair = next.?;

            try publishDeclared(graph, &rows, modules, source_map, position, pair.input, pair.output);

            next = declared.seedAt(pair.next);
            position += 1;
        }
    }
    fn publishDeclared(graph: *Graph, rows: *Slice, modules: []const Prepared.Module, source_map: SourceMap, index: usize, input: zx.ir.TypeId, output: zx.ir.TypeId) zx.Error!void {
        const span = origin(modules[index], source_map, index);

        rows.set(index, .{
            .input = try graph.known(input, span),
            .output = try graph.known(output, span),
            .input_fixed = true,
        });
    }

    fn origin(module: Prepared.Module, map: SourceMap, index: usize) zx.Span {
        const offset = map.base(index) + module.source.node.location.offset;

        return .{ .start = offset, .end = offset };
    }
    pub fn publishBatch(graph: *Graph, rows: Slice, batch: anytype) zx.Error!void {
        if (batch.offsets.len != 0) try inferred(graph, rows, @intCast(batch.first), batch.offsets);
        if (batch.declared) |port| try installDeclared(graph, rows, port);
    }
    fn inferred(graph: *Graph, destination: Slice, first: usize, offsets: []const u64) std.mem.Allocator.Error!void {
        var rows = destination;
        const count = offsets.len;
        const reservation = try Nodes.reserve(graph, std.math.mul(usize, count, 2) catch return error.OutOfMemory);
        const node_parents = reservation.rows.items(.parent);
        const kinds = reservation.rows.items(.kind);
        const arguments = reservation.rows.items(.argument);
        const members = reservation.rows.items(.members);
        const spans = reservation.rows.items(.span);
        const alloweds = reservation.rows.items(.allowed);
        const fallbacks = reservation.rows.items(.fallback);

        for (offsets, 0..) |offset, index| {
            const node: usize = reservation.first + index * 2;
            const pos: usize = @intCast(offset);
            const span: zx.Span = .{ .start = pos, .end = pos };
            const input_id: u32 = @intCast(node);
            const output_id: u32 = @intCast(node + 1);
            node_parents[node] = input_id;
            node_parents[node + 1] = output_id;
            kinds[node] = .Unknown;
            kinds[node + 1] = .Unknown;
            arguments[node] = 0;
            arguments[node + 1] = 0;
            members[node] = &.{};
            members[node + 1] = &.{};
            spans[node] = span;
            spans[node + 1] = span;
            alloweds[node] = null;
            alloweds[node + 1] = null;
            fallbacks[node] = null;
            fallbacks[node + 1] = null;

            rows.set(first + index, .{
                .input = @fromBackingInt(input_id),
                .output = @fromBackingInt(output_id),
                .input_fixed = false,
            });
        }

        graph.nodes.len = reservation.rows.len;
    }

    fn installDeclared(graph: *Graph, destination: Slice, port: anytype) zx.Error!void {
        var rows = destination;
        const pos: usize = @intCast(port.offset);
        const span: zx.Span = .{ .start = pos, .end = pos };

        rows.set(@intCast(port.row), .{
            .input = try graph.known(@fromBackingInt(port.input), span),
            .output = try graph.known(@fromBackingInt(port.output), span),
            .input_fixed = true,
        });
    }
};
