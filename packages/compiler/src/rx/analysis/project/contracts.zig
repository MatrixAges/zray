const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const Graph = @import("../inference/types.zig");
const Prepared = @import("prepare.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Source = PortSource;

pub const Ports = struct {
    owners: []const u64 = &.{},
    types: []const zx.ir.TypeId = &.{},
};

pub fn resolve(temporary: std.mem.Allocator, graph: *Graph, modules: []const Prepared.Module, source_map: SourceMap) zx.Error!Ports {
    var source = Source{ .allocator = temporary };

    try source.collect(modules);

    const owners = source.owners;

    if (owners.len == 0) return .{};

    var parsed = try frontend.parseModule(temporary, source.text, modules[@intCast(owners[0])].source.path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return fail(graph, source, source_map, issue);

    const indexed = parsed.indexed;

    if (!validIndexed(source, indexed.source, indexed.output)) return invalid(graph, source, source_map);

    return resolveIndexed(graph, modules, &source, source_map, indexed.source, indexed.output);
}

fn validIndexed(source: Source, text: []const u8, output: anytype) bool {
    const admission = validateIndexed(text, output, source.names, null);

    return admission.valid and admission.mismatch == null;
}

fn resolveIndexed(graph: *Graph, modules: []const Prepared.Module, source: *const Source, source_map: SourceMap, text: []const u8, output: anytype) zx.Error!Ports {
    const owners = source.owners;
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

fn invalid(graph: *Graph, source: Source, source_map: SourceMap) zx.Error {
    return graph.reporter.fail(.syntax, source.span(source_map, 0), "Args declarations must contain only ZX types");
}

fn fail(graph: *Graph, source: Source, source_map: SourceMap, issue: zx.Diagnostic) zx.Error {
    return graph.reporter.fail(issue.code, source.span(source_map, issue.span.start), try graph.allocator.dupe(u8, issue.message));
}

const validation = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsValidate", "rx_args_validate");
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

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = zx.columns.invoke(validation.executeIn, scratch.allocator(), &input) catch unreachable;

    return .{ .valid = result.valid, .mismatch = if (result.mismatch) |row| @intCast(row) else null };
}

const PortSource = struct {
    const rx = @import("rx");
    const Declarations = @import("prepare.zig").Declarations;
    const Flow = @import("flow.zig");
    const Self = @This();
    const Entry = struct { module: u64, location: @FieldType(rx.ast.Node, "location"), attribute: *const rx.ast.Attribute, expression: []const u8 };
    const assemble = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsSource", "rx_args_source");
    const Output = std.meta.Child(assemble.Output);

    allocator: std.mem.Allocator,
    text: []const u8 = &.{},
    owners: []const u64 = &.{},
    expressions: []const []const u8 = &.{},
    origins: @FieldType(Output, "origins") = &.{},
    entries: std.MultiArrayList(Entry) = .empty,
    names: []const []const u8 = &.{},
    ends: []const u64 = &.{},
    pub fn collect(self: *Self, modules: []const Prepared.Module) std.mem.Allocator.Error!void {
        const Input = std.meta.Child(assemble.Input);
        const Layout = std.meta.Child(@FieldType(Input, "layout"));
        const children = zx.memory.borrowSliceColumn(&.{ "source", "node", "children" }, modules);

        const input: Input = .{
            .children = @ptrCast(&children),
            .layout = &comptime rx.astLayout(Layout),
        };

        const result = zx.columns.invoke(assemble.executeIn, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.text = result.text;
        self.owners = result.owners;
        self.expressions = result.expressions;
        self.origins = result.origins;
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
    pub fn span(self: Self, source_map: SourceMap, offset: usize) zx.Span {
        const selected = self.locate(offset);
        const index = selected.index;
        const origin = self.origins[index];
        const attribute = Flow.borrow(rx.ast.Attribute, origin.attribute);

        const location = if (selected.relative) |relative|
            rx.attributeLocation(attribute.*, relative) orelse attribute.value_location
        else
            Flow.borrow(rx.ast.Location, origin.location).*;

        const start = source_map.base(@intCast(self.owners[index])) + location.offset;

        return .{ .start = start, .end = start };
    }

    const Location = struct { index: usize, relative: ?usize };

    fn locate(self: Self, offset: usize) Location {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const result = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsLocation", "rx_args_location").executeIn(scratch.allocator(), &.{
            .expressions = self.expressions,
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
