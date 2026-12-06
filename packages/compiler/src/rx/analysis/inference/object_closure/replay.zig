const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Fields = Graph.FieldAccess;
const Solve = @import("../../project/constraints.zig").Solver.Solve;
const Self = @This();
const View = zx.facade.DerefOne(@FieldType(Solve, "objects"));
const GraphViewField = @FieldType(View, "graph");
const GraphView = zx.facade.DerefOne(GraphViewField);
const ColumnsField = @FieldType(GraphView, "columns");
const Columns = zx.facade.DerefOne(ColumnsField);
const ConstructionsField = @FieldType(View, "constructions");
const Constructions = zx.facade.DerefOne(ConstructionsField);
const ConstructionRowsField = @FieldType(View, "construction");
const ConstructionRows = zx.facade.DerefOne(ConstructionRowsField);
const SelectionRowsField = @FieldType(View, "selection");
const SelectionRows = zx.facade.DerefOne(SelectionRowsField);
const SelectionsField = @FieldType(View, "selections");
const Selections = zx.facade.DerefOne(SelectionsField);
const ContextField = @FieldType(View, "readiness");
const Context = zx.facade.DerefOne(ContextField);
const CacheField = @FieldType(Context, "cache");
const Cache = zx.facade.DerefOne(CacheField);
const SequenceProjection = @import("../sequences.zig").Projection;
pub const StorageSlot = std.meta.Elem(@FieldType(Columns, "fields"));
pub const Storage = zx.facade.DerefOne(@typeInfo(StorageSlot).optional.child);

const empty_cache: Cache = .{
    .revision = 0,
    .topology = std.math.maxInt(u64),
    .construction_count = 0,
    .index = &.{ &.{}, &.{} },
    .edges = &.{ &.{}, &.{}, &.{}, &.{} },
    .marks = &.{ &.{}, &.{} },
};

graph: *Graph = undefined,
view: View = undefined,
graph_view: GraphView = undefined,
columns: Columns = undefined,
type_rows: zx.facade.DerefOne(@FieldType(Columns, "types")) = undefined,
known: zx.facade.DerefOne(@FieldType(GraphView, "known")) = undefined,
assignments: zx.facade.DerefOne(@FieldType(GraphView, "assignments")) = undefined,
constructions: Constructions = undefined,
construction_rows: ConstructionRows = undefined,
selections: Selections = undefined,
selection_rows: SelectionRows = undefined,
closure: *zx.Arena = undefined,
mark_buffers: [2][]bool = undefined,
marks: [2][]const bool = undefined,
cache: Cache = empty_cache,
context: Context = undefined,
pub fn bind(self: *Self, graph: *Graph, closure: *zx.Arena, workspace: std.mem.Allocator) std.mem.Allocator.Error!void {
    self.graph = graph;
    self.closure = closure;

    const objects = graph.pending.constructions.slice();
    const parts = graph.pending.construction_parts.slice();
    const selections = graph.pending.selections.slice();

    for (objects.items(.result)) |node| graph.watchObject(node, .result);

    for (parts.items(.name), parts.items(.value)) |name, node| {
        if (name == null) graph.watchObject(node, .source);
    }

    for (selections.items(.source), selections.items(.result)) |source, result| {
        graph.watchObject(source, .source);
        graph.watchObject(result, .result);
    }

    const names = try workspace.alloc([]const ?[]const u8, objects.len);
    const values = try workspace.alloc([]const u32, objects.len);

    for (names, values, objects.items(.first), objects.items(.count)) |*row_names, *row_values, first, count| {
        row_names.* = parts.items(.name)[@intCast(first)..][0..@intCast(count)];
        row_values.* = @ptrCast(parts.items(.value)[@intCast(first)..][0..@intCast(count)]);
    }

    self.construction_rows = .{ .names = names, .values = values };

    self.constructions = .{
        .columns = rx.ptrOrVal(@FieldType(Constructions, "columns"), &self.columns),
        .parents = undefined,
        .results = @ptrCast(objects.items(.result)),
        .parts = objects.items(.count),
    };

    self.selections = .{
        .parents = undefined,
        .kinds = undefined,
        .sources = @ptrCast(selections.items(.source)),
        .readiness_keys = undefined,
        .topology = undefined,
        .revision = undefined,
        .spans = .Selection,
    };

    self.selection_rows = .{
        .results = @ptrCast(selections.items(.result)),
        .keys = selections.items(.keys),
        .omit = selections.items(.omit),
    };

    self.syncView();
}

fn syncView(self: *Self) void {
    self.view = .{
        .graph = rx.ptrOrVal(GraphViewField, &self.graph_view),
        .constructions = rx.ptrOrVal(ConstructionsField, &self.constructions),
        .construction = rx.ptrOrVal(ConstructionRowsField, &self.construction_rows),
        .selections = rx.ptrOrVal(SelectionsField, &self.selections),
        .selection = rx.ptrOrVal(SelectionRowsField, &self.selection_rows),
        .readiness = rx.ptrOrVal(ContextField, &self.context),
    };
}

pub fn refresh(self: *Self) void {
    const rows = self.graph.nodes.slice();
    const kinds: []const @import("../nodes.zig").Kind = rows.items(.kind);

    self.type_rows = zx.columns.view(@TypeOf(self.type_rows), self.graph.types.items.view());
    self.known = self.graph.knownView(@TypeOf(self.known));

    self.columns = .{
        .kinds = zx.columns.slice(@FieldType(Columns, "kinds"), kinds),
        .arguments = rows.items(.argument),
        .members = rows.items(.members),
        .types = rx.ptrOrVal(@FieldType(Columns, "types"), &self.type_rows),
        .fields = rows.items(.field_storage),
        .allowed = rows.items(.allowed),
    };

    self.assignments = .{
        .parents = rows.items(.parent),
        .keys = self.graph.pending.assignments.items(.key),
        .buckets = self.graph.pending.assignment_keys,
    };

    self.graph_view = .{
        .columns = rx.ptrOrVal(ColumnsField, &self.columns),
        .parents = self.assignments.parents,
        .known = rx.ptrOrVal(@FieldType(GraphView, "known"), &self.known),
        .assignments = rx.ptrOrVal(@FieldType(GraphView, "assignments"), &self.assignments),
    };

    self.constructions.columns = rx.ptrOrVal(@FieldType(Constructions, "columns"), &self.columns);
    self.constructions.parents = self.graph_view.parents;
    self.selections.parents = self.graph_view.parents;
    self.selections.kinds = self.columns.kinds;
    self.selections.readiness_keys = rows.items(.readiness_key);

    self.context = .{
        .kinds = self.columns.kinds,
        .revision = undefined,
        .readiness_keys = self.selections.readiness_keys,
        .topology = undefined,
        .cache = rx.ptrOrVal(CacheField, &self.cache),
    };

    self.syncRevision();
}

pub fn syncRevision(self: *Self) void {
    self.selections.revision = self.graph.object_revision;
    self.context.revision = self.graph.object_revision;
    self.selections.topology = self.graph.object_topology;
    self.context.topology = self.graph.object_topology;
    self.context.cache = rx.ptrOrVal(CacheField, &self.cache);

    self.syncView();
}

pub const OutcomeReply = struct { ready: ?bool = null, id: ?u32 = null };

pub fn applyOutcome(self: *Self, outcome: anytype, cursor: anytype) zx.Error!OutcomeReply {
    const graph = self.graph;

    if (outcome.action == .UpdateReadiness) return .{ .ready = try self.updateReadiness(outcome.update.?) };
    if (outcome.action == .RejectSelection) return SequenceProjection.rejectDiagnostic(graph, outcome.diagnostic.?);

    const object = if (cursor.construction) |state| graph.pending.constructions.get(@intCast(state.first)) else null;
    const selection = if (cursor.selection) |state| graph.pending.selections.get(@intCast(state.row)) else null;
    const result = if (object) |row| row.result else selection.?.result;
    const span = if (object) |row| row.span else selection.?.span;
    const changes_shape = outcome.action == .InferField or outcome.action == .UnifyFields or outcome.action == .ApplyFieldAccess;
    const before = if (changes_shape) nodeExtent(graph, result) else null;
    var reply: OutcomeReply = .{};

    if (outcome.expectations) |batch| try graph.expectFields(batch.sources, batch.targets, span);

    switch (outcome.action) {
        .RegisterSource => {
            const part = object.?.part(graph, @intCast(outcome.row.?));

            reply.id = @backingInt(try graph.known(@fromBackingInt(outcome.type_id), part.span));
        },
        .ExpectFields => {},
        .InferField => {
            const part = object.?.part(graph, @intCast(outcome.row.?));
            const value = try graph.field(part.value, outcome.name, span);

            try graph.expect(value, @fromBackingInt(outcome.target), span);
        },
        .RegisterFields => _ = try graph.registerKnown(outcome.members, null, span),
        .UnifyFields => try graph.unify(@fromBackingInt(outcome.target), @fromBackingInt(outcome.source), span),
        .ApplyFieldAccess => {
            var field: Fields.Frame = .{ .graph = graph, .target = result, .root_id = graph.root(result), .span = span };

            reply.id = @backingInt(try Fields.applyOutcome(&field, outcome.field_access.?));
        },
        .RejectConstruction => {
            const site = if (outcome.row) |row| object.?.part(graph, @intCast(row)).span else span;

            return graph.reporter.fail(.type_mismatch, site, outcome.message);
        },
        .RejectField => return graph.reporter.fail(if (outcome.name_error) .name else .type_mismatch, span, outcome.message),
        .UpdateReadiness, .RejectSelection => unreachable,
    }

    if (before) |shape| {
        const after = nodeExtent(graph, result);

        if (after.kind != shape.kind or after.count != shape.count) graph.revision += 1;
    }

    return reply;
}

fn nodeExtent(graph: *const Graph, id: Graph.Id) struct { kind: @import("../nodes.zig").Kind, count: usize } {
    const index = @backingInt(graph.root(id));
    const rows = graph.nodes.slice();
    const kind = rows.items(.kind)[index];

    const count = switch (kind) {
        .Object => rows.items(.members)[index].len,
        .Known => blk: {
            const arg = rows.items(.argument)[index];

            break :blk if (graph.types.items.kinds.items[arg] == @intFromEnum(zx.ir.TypeTable.Rows.Kind.object)) graph.types.items.second.items[arg] else 0;
        },
        else => 0,
    };

    return .{ .kind = kind, .count = count };
}

fn updateReadiness(self: *Self, request: anytype) std.mem.Allocator.Error!bool {
    const update = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxUpdateObjectReadiness", "rx_update_object_readiness");
    const Update = update.ValueInput;
    const LayoutField = @FieldType(Update, "layout");
    const Layout = zx.facade.DerefOne(LayoutField);
    const UpdateColsField = @FieldType(Layout, "columns");
    const graph = self.graph;
    const rebuild = self.cache.topology != graph.object_topology;

    if (rebuild) {
        self.cache = empty_cache;

        self.closure.reset(512 << 10);
    }

    const kinds: []const @import("../nodes.zig").Kind = graph.nodes.items(.kind);
    const constructions = graph.pending.constructions.slice();
    const parts = graph.pending.construction_parts.slice();
    const selections = graph.pending.selections.slice();
    var rebuilding = zx.Arena.init(self.closure.child);

    defer rebuilding.deinit();

    const scratch = self.closure.checkpoint();

    defer if (!rebuild) self.closure.rewindRetainingCapacity(scratch);

    const cols_val: zx.facade.DerefOne(UpdateColsField) = .{
        .construction_results = @ptrCast(constructions.items(.result)),
        .part_first = constructions.items(.first),
        .part_count = constructions.items(.count),
        .part_names = parts.items(.name),
        .part_values = @ptrCast(parts.items(.value)),
        .selection_results = @ptrCast(selections.items(.result)),
        .selection_sources = @ptrCast(selections.items(.source)),
    };

    const layout_val: Layout = .{
        .kinds = zx.columns.slice(@FieldType(Layout, "kinds"), kinds),
        .columns = rx.ptrOrVal(UpdateColsField, &cols_val),
        .parents = graph.parents(),
        .readiness_keys = graph.nodes.items(.readiness_key),
    };

    const input: Update = .{
        .cache = rx.ptrOrVal(@FieldType(Update, "cache"), &self.cache),
        .layout = rx.ptrOrVal(LayoutField, &layout_val),
        .revision = graph.object_revision,
        .topology = graph.object_topology,
        .rebuild = rebuild,
        .spread = request.spread,
        .key = request.key,
    };

    const temporary = if (rebuild) &rebuilding else self.closure;

    const outcome = update.executeCanonical(temporary.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const cache = outcome.cache;

    if (rebuild) {
        const persistent = self.closure.allocator();

        self.cache.topology = cache.topology;
        self.cache.construction_count = cache.construction_count;
        self.cache.index = try saveColumns(persistent, u32, cache.index);
        self.cache.edges = try saveColumns(persistent, u64, cache.edges);

        for (&self.mark_buffers) |*buffer| buffer.* = try persistent.alloc(bool, cache.index[0].len);
    }

    for (&self.marks, self.mark_buffers, cache.marks) |*saved, buffer, incoming| {
        const destination = buffer[0..incoming.len];

        if (destination.ptr != incoming.ptr) @memcpy(destination, incoming);

        saved.* = destination;
    }

    self.cache.marks = &self.marks;
    self.cache.revision = cache.revision;
    self.context.cache = rx.ptrOrVal(CacheField, &self.cache);

    self.syncView();

    return outcome.ready;
}

fn saveColumns(allocator: std.mem.Allocator, comptime T: type, columns: []const []const T) std.mem.Allocator.Error![]const []const T {
    const saved = try allocator.alloc([]const T, columns.len);

    for (saved, columns) |*target, source| target.* = try allocator.dupe(T, source);

    return saved;
}
