const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Fields = Graph.FieldAccess;
const Solve = @import("../../project/constraints.zig").Solver.Solve;
const Self = @This();
pub const View = std.meta.Child(@FieldType(Solve, "objects"));
pub const ConstructionRow = std.meta.Child(@FieldType(View, "construction"));
pub const SelectionRow = std.meta.Child(@FieldType(View, "selection"));
const Constructions = std.meta.Child(@FieldType(View, "constructions"));
const Selections = std.meta.Child(@FieldType(View, "selections"));
const Columns = std.meta.Child(@FieldType(Constructions, "columns"));
const Context = std.meta.Child(@FieldType(View, "readiness"));
const Cache = std.meta.Child(@FieldType(Context, "cache"));
const SequenceProjection = @import("../sequences.zig").Projection;

const empty_cache: Cache = .{
    .revision = 0,
    .index = &.{ &.{}, &.{} },
    .edges = &.{ &.{}, &.{}, &.{}, &.{} },
    .marks = &.{ &.{}, &.{}, &.{} },
};

graph: *Graph = undefined,
view: View = undefined,
columns: Columns = undefined,
type_rows: std.meta.Child(@FieldType(Columns, "types")) = undefined,
constructions: Constructions = undefined,
selections: Selections = undefined,
closure: *std.heap.ArenaAllocator = undefined,
cache: Cache = empty_cache,
context: Context = undefined,
fields: Fields.Replay = undefined,
constructed: Construction.Frame = undefined,
constructed_open: bool = false,
construction: ConstructionRow = undefined,
selection: SelectionRow = undefined,
source: std.meta.Child(@FieldType(SelectionRow, "source")) = undefined,
pub fn bind(self: *Self, graph: *Graph, closure: *std.heap.ArenaAllocator, _: *zx.memory.ArenaScope) void {
    self.graph = graph;
    self.closure = closure;
    self.constructed_open = false;

    const objects = graph.pending.constructions.slice();
    const selections = graph.pending.selections.slice();

    self.constructions = .{
        .columns = &self.columns,
        .parents = undefined,
        .results = @ptrCast(objects.items(.result)),
        .parts = objects.items(.count),
    };

    self.selections = .{
        .parents = undefined,
        .kinds = undefined,
        .sources = @ptrCast(selections.items(.source)),
        .constructions = objects.len,
        .revision = undefined,
        .spans = .Selection,
    };

    self.view = .{
        .constructions = &self.constructions,
        .construction = &self.construction,
        .selections = &self.selections,
        .selection = &self.selection,
        .readiness = &self.context,
    };

    self.refresh();
}

fn refresh(self: *Self) void {
    const rows = self.graph.nodes.slice();
    const types = &self.graph.types.items;
    const kinds: []const @import("../nodes.zig").Kind = rows.items(.kind);

    self.type_rows = zx.columns.view(@TypeOf(self.type_rows), types.view());

    self.columns = .{
        .kinds = zx.columns.slice(@FieldType(Columns, "kinds"), kinds),
        .arguments = rows.items(.argument),
        .members = rows.items(.members),
        .types = &self.type_rows,
    };

    self.constructions.parents = self.graph.parents();
    self.selections.parents = self.constructions.parents;

    self.context = .{
        .kinds = zx.columns.slice(@FieldType(Context, "kinds"), kinds),
        .revision = self.graph.object_revision,
        .constructions = self.graph.pending.constructions.len,
        .selections = self.graph.pending.selections.len,
        .cache = &self.cache,
    };

    if (self.constructed_open) {
        self.constructed.parts.shapes = self.columns.kinds;
        self.constructed.scan.parents = self.constructions.parents;
    }

    self.selections.kinds = self.context.kinds;
    self.selections.revision = self.context.revision;
}

fn sync(self: *Self) void {
    self.refresh();
    self.fields.refresh();
}

pub const OutcomeReply = struct { ready: ?bool = null, id: ?u32 = null };

pub fn applyOutcome(self: *Self, outcome: anytype) zx.Error!OutcomeReply {
    const graph = self.graph;
    var reply: OutcomeReply = .{};

    switch (outcome.action) {
        .Done => return .{},
        .UpdateReadiness => return .{ .ready = try self.updateReadiness(outcome.update.?) },
        .OpenConstruction => {
            Construction.openRow(self, outcome.row.?, outcome.root, outcome.final);

            self.constructed_open = true;
        },
        .OpenSelection => {
            self.openSelection(outcome.row.?, outcome.root);

            self.constructed_open = false;
        },
        .FinishRow => {
            self.constructed_open = false;

            self.refresh();

            return .{};
        },
        .BindSpread => {
            Construction.bindObjectSpreadFields(&self.constructed, outcome.root);

            return .{};
        },
        .RegisterSource => reply.id = try Construction.registerConstructedSource(&self.constructed, outcome.row.?, outcome.type_id),
        .DescribeTarget => {
            Construction.describeConstructedTarget(&self.constructed, outcome.target);

            return .{};
        },
        .ExpectField => try graph.expect(@fromBackingInt(outcome.source), @fromBackingInt(outcome.target), self.fields.span),
        .InferField => try Construction.inferConstructedField(&self.constructed, outcome.row.?, outcome.name, outcome.target),
        .RegisterFields => if (outcome.members.len != 0) {
            _ = try graph.registerKnown(outcome.members, null, self.fields.span);
        },
        .UnifyFields => try graph.unify(@fromBackingInt(outcome.target), @fromBackingInt(outcome.source), self.fields.span),
        .ApplyFieldAccess => reply.id = @backingInt(try Fields.applyOutcome(&self.fields.access, outcome.field_access.?)),
        .RejectConstruction => try Construction.reportObjectConstruction(&self.constructed, outcome.row, outcome.message),
        .RejectField => return graph.reporter.fail(if (outcome.name_error) .name else .type_mismatch, self.fields.span, outcome.message),
        .RejectSelection => return SequenceProjection.rejectDiagnostic(graph, outcome.diagnostic.?),
    }

    self.sync();

    return reply;
}

fn openSelection(frame: *Self, row: u64, root: u32) void {
    const graph = frame.graph;
    const selection = graph.pending.selections.get(@intCast(row));
    const source = Fields.View.describe(graph, @fromBackingInt(root), null);

    frame.fields = .{ .graph = graph, .result = selection.result, .span = selection.span };
    frame.source = .{ .names = source.names, .values = source.values };

    frame.selection = .{
        .field_view = &frame.fields.view,
        .source = &frame.source,
        .mode = zx.columns.view(@FieldType(SelectionRow, "mode"), source.mode),
        .keys = selection.keys,
        .omit = selection.omit,
    };
}

pub const Construction = struct {
    const FieldView = Graph.FieldAccess.View;
    const Object = @import("../objects.zig").Object;
    const Replay = Self;
    const Input = Replay.ConstructionRow;
    const Parts = std.meta.Child(@FieldType(Input, "parts"));
    const Activation = std.meta.Child(@FieldType(Input, "shape"));
    const Projection = std.meta.Child(@FieldType(Input, "projection"));
    const Scan = std.meta.Child(@FieldType(Projection, "scan"));
    const Members = std.meta.Child(@FieldType(Projection, "members"));

    pub const Frame = struct {
        graph: *Graph,
        object: Object,
        parts: Parts,
        members: Members = undefined,
        shape: Activation = undefined,
        projection: Projection = undefined,
        scan: Scan = undefined,
    };
    pub fn openRow(replay: *Replay, row: u64, root: u32, final: bool) void {
        const graph = replay.graph;
        const object = graph.pending.constructions.get(@intCast(row));
        const result = FieldView.describe(graph, @fromBackingInt(root), null);
        const first: usize = @intCast(object.first);
        const count: usize = @intCast(object.count);
        const parts = graph.pending.construction_parts.slice();
        const columns = replay.constructions.columns;
        const frame = &replay.constructed;

        frame.* = .{ .graph = graph, .object = object, .parts = .{
            .explicit = parts.items(.name)[first..][0..count],
            .explicit_values = @ptrCast(parts.items(.value)[first..][0..count]),
            .shapes = columns.kinds,
        } };

        replay.fields = .{ .graph = graph, .result = object.result, .span = object.span };

        frame.scan = .{
            .names = frame.parts.explicit,
            .values = frame.parts.explicit_values,
            .columns = columns,
            .parents = replay.constructions.parents,
            .result = root,
            .initial = result.names,
            .final = final,
        };

        frame.projection = .{
            .scan = &frame.scan,
            .members = &frame.members,
            .readiness = &replay.context,
        };

        replay.construction = .{
            .mode = zx.columns.view(@FieldType(Input, "mode"), result.mode),
            .parts = &frame.parts,
            .field_view = &replay.fields.view,
            .shape = &frame.shape,
            .projection = &frame.projection,
        };
    }

    pub fn bindObjectSpreadFields(frame: *Frame, root: u32) void {
        const source = FieldView.describe(frame.graph, @fromBackingInt(root), null);

        frame.members = .{ .names = source.names, .values = source.values };
    }
    pub fn registerConstructedSource(frame: *Frame, index: u64, type_id: u32) zx.Error!u32 {
        const part = frame.object.part(frame.graph, @intCast(index));

        return @backingInt(try frame.graph.known(@fromBackingInt(type_id), part.span));
    }
    pub fn describeConstructedTarget(frame: *Frame, target: u32) void {
        const shape = FieldView.describe(frame.graph, frame.graph.root(@fromBackingInt(target)), null);

        frame.shape = .{
            .kind = @fromBackingInt(@backingInt(shape.kind)),
            .type_kind = shape.type_kind,
            .restricted = shape.restricted,
        };
    }
    pub fn inferConstructedField(frame: *Frame, index: u64, name: []const u8, target: u32) zx.Error!void {
        const part = frame.object.part(frame.graph, @intCast(index));
        const value = try frame.graph.field(part.value, name, frame.object.span);

        try frame.graph.expect(value, @fromBackingInt(target), frame.object.span);
    }
    pub fn reportObjectConstruction(frame: *Frame, index: ?u64, message: []const u8) zx.Error!void {
        const span = if (index) |row| frame.object.part(frame.graph, @intCast(row)).span else frame.object.span;

        return frame.graph.reporter.fail(.type_mismatch, span, message);
    }
};

fn updateReadiness(self: *Self, request: anytype) std.mem.Allocator.Error!bool {
    const update = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxUpdateObjectReadiness", "rx_update_object_readiness");
    const Update = std.meta.Child(update.Input);
    const Layout = std.meta.Child(@FieldType(Update, "layout"));
    const graph = self.graph;
    const rebuild = request.rebuild;

    if (rebuild) {
        self.cache = empty_cache;
        _ = self.closure.reset(.retain_capacity);
    }

    const kinds: []const @import("../nodes.zig").Kind = graph.nodes.items(.kind);
    const constructions = graph.pending.constructions.slice();
    const parts = graph.pending.construction_parts.slice();
    const selections = graph.pending.selections.slice();

    const input: Update = .{
        .cache = &self.cache,
        .layout = &.{
            .kinds = zx.columns.slice(@FieldType(Layout, "kinds"), kinds),
            .columns = &.{
                .construction_results = @ptrCast(constructions.items(.result)),
                .part_first = constructions.items(.first),
                .part_count = constructions.items(.count),
                .part_names = parts.items(.name),
                .part_values = @ptrCast(parts.items(.value)),
                .selection_results = @ptrCast(selections.items(.result)),
                .selection_sources = @ptrCast(selections.items(.source)),
            },
            .parents = graph.parents(),
        },
        .revision = graph.object_revision,
        .rebuild = rebuild,
        .spread = request.spread,
        .shared = request.shared,
        .position = request.position,
    };

    const outcome = update.executeIn(self.closure.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    self.cache = outcome.cache.*;
    self.context.cache = &self.cache;

    return outcome.ready;
}
