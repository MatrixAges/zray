const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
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

    if (parsed.diagnostic()) |issue| return graph.reporter.fail(issue.code, source.span(source_map, issue.span.start), try graph.allocator.dupe(u8, issue.message));

    const indexed = parsed.indexed;
    const admission = validateIndexed(indexed.source, indexed.output, source.names, null);

    if (!admission.valid or admission.mismatch != null) return graph.reporter.fail(.syntax, source.span(source_map, 0), "Args declarations must contain only ZX types");

    return resolveIndexed(graph, modules, &source, source_map, indexed.source, indexed.output);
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

    if (try frontend.type_batch.resolve(&scratch, request, text, output)) |issue| return graph.reporter.fail(issue.code, source.span(source_map, issue.span.start), try graph.allocator.dupe(u8, issue.message));

    return .{ .owners = owners, .types = types };
}

const validation = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsValidate", "rx_args_validate");
const ValidationInput = validation.ValueInput;
const NamesField = @FieldType(ValidationInput, "names");
const Names = zx.facade.DerefOne(NamesField);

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
        .names = rx.ptrOrVal(NamesField, &names),
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = zx.columns.invoke(validation.executeCanonical, scratch.allocator(), &input) catch unreachable;

    return .{ .valid = result.valid, .mismatch = if (result.mismatch) |row| @intCast(row) else null };
}

const PortSource = struct {
    const Flow = @import("flow.zig");
    const Self = @This();
    const assemble = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsSource", "rx_args_source");
    const Output = assemble.ValueOutput;

    allocator: std.mem.Allocator,
    text: []const u8 = &.{},
    owners: []const u64 = &.{},
    expressions: []const []const u8 = &.{},
    origins: @FieldType(Output, "origins") = &.{},
    names: []const []const u8 = &.{},
    ends: []const u64 = &.{},
    pub fn collect(self: *Self, modules: []const Prepared.Module) std.mem.Allocator.Error!void {
        const Input = assemble.ValueInput;
        const LayoutField = @FieldType(Input, "layout");
        const Layout = zx.facade.DerefOne(LayoutField);
        const layout_val = comptime rx.astLayout(Layout);
        const children = zx.memory.borrowSliceColumn(&.{ "source", "node", "children" }, modules);

        const input: Input = .{
            .children = zx.columns.pointer(@FieldType(Input, "children"), &children),
            .layout = rx.ptrOrVal(LayoutField, &layout_val),
        };

        const result = zx.columns.invoke(assemble.executeCanonical, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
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
    pub fn span(self: Self, source_map: SourceMap, offset: usize) zx.Span {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const selected = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxArgsLocation", "rx_args_location").executeCanonical(scratch.allocator(), .{
            .expressions = self.expressions,
            .ends = self.ends,
            .offset = offset,
        }) catch unreachable;

        const index: usize = @intCast(selected.entry);
        const origin = self.origins[index];
        const attribute = Flow.borrow(rx.ast.Attribute, origin.attribute);

        const location = if (selected.relative) |relative|
            rx.attributeLocation(attribute.*, @intCast(relative)) orelse attribute.value_location
        else
            Flow.borrow(rx.ast.Location, origin.location).*;

        const start = source_map.base(@intCast(self.owners[index])) + location.offset;

        return .{ .start = start, .end = start };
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
    pub fn publishBatch(graph: *Graph, rows: Slice, batch: anytype) zx.Error!void {
        if (batch.offsets.len != 0) try inferred(graph, rows, @intCast(batch.first), batch.offsets);

        if (batch.declared) |port| {
            var destination = rows;
            const pos: usize = @intCast(port.offset);
            const span: zx.Span = .{ .start = pos, .end = pos };

            destination.set(@intCast(port.row), .{
                .input = try graph.known(@fromBackingInt(port.input), span),
                .output = try graph.known(@fromBackingInt(port.output), span),
                .input_fixed = true,
            });
        }
    }
    fn inferred(graph: *Graph, destination: Slice, first: usize, offsets: []const u64) std.mem.Allocator.Error!void {
        var rows = destination;
        const reservation = try Nodes.reserve(graph, std.math.mul(usize, offsets.len, 2) catch return error.OutOfMemory);
        const base = reservation.first;
        const node_parents = reservation.rows.items(.parent);
        const spans = reservation.rows.items(.span);

        @memset(reservation.rows.items(.kind)[base..], .Unknown);
        @memset(reservation.rows.items(.argument)[base..], 0);
        @memset(reservation.rows.items(.members)[base..], &.{});
        @memset(reservation.rows.items(.allowed)[base..], null);
        @memset(reservation.rows.items(.fallback)[base..], null);

        for (offsets, 0..) |offset, index| {
            const node: usize = base + index * 2;
            const pos: usize = @intCast(offset);
            const span: zx.Span = .{ .start = pos, .end = pos };
            const input_id: u32 = @intCast(node);
            const output_id: u32 = @intCast(node + 1);
            node_parents[node], node_parents[node + 1] = .{ input_id, output_id };
            spans[node], spans[node + 1] = .{ span, span };

            rows.set(first + index, .{ .input = @fromBackingInt(input_id), .output = @fromBackingInt(output_id), .input_fixed = false });
        }

        graph.nodes.len = reservation.rows.len;
    }
};
