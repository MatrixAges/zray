const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Fields = @import("../fields/host.zig");
const RowMemory = @import("../solve/host.zig").ScopedBuffer(std.heap.page_size_min);
const Solve = @import("../../project/workflow/solve/host.zig").Solve;
const Self = @This();
pub const View = std.meta.Child(@FieldType(Solve, "objects"));
pub const ConstructionRow = std.meta.Child(@FieldType(View, "construction"));
pub const SelectionRow = std.meta.Child(@FieldType(View, "selection"));
const Constructions = std.meta.Child(@FieldType(View, "constructions"));
const Selections = std.meta.Child(@FieldType(View, "selections"));
const Columns = std.meta.Child(@FieldType(Constructions, "columns"));

graph: *Graph = undefined,
scope: *zx.memory.ArenaScope = undefined,
memory: RowMemory = .{},
view: View = undefined,
columns: Columns = undefined,
constructions: Constructions = undefined,
selections: Selections = undefined,
readiness: Readiness.Session = undefined,
context: Readiness.Context = undefined,
fields: Fields.Replay = undefined,
constructed: Construction.Frame = undefined,
construction: ConstructionRow = undefined,
selection: SelectionRow = undefined,
source: std.meta.Child(@FieldType(SelectionRow, "source")) = undefined,
pub fn bind(self: *Self, graph: *Graph, closure: *Readiness.Closure, scope: *zx.memory.ArenaScope) void {
    self.graph = graph;
    self.scope = scope;
    self.readiness = .{ .graph = graph, .closure = closure };

    self.readiness.bind();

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

    self.columns = .{
        .kinds = zx.columns.slice(@FieldType(Columns, "kinds"), kinds),
        .arguments = rows.items(.argument),
        .members = rows.items(.members),
        .type_kinds = types.kinds.items,
        .type_sizes = types.second.items,
    };

    self.constructions.parents = self.graph.parents();
    self.selections.parents = self.constructions.parents;
    self.context = self.readiness.context();
    self.selections.kinds = self.context.kinds;
    self.selections.revision = self.context.revision;
}

pub fn commit(self: *Self, effect: anytype, reply: anytype) zx.Error!void {
    switch (effect.object_step) {
        .UpdateReadiness => reply.ready = try Readiness.updateReadiness(&self.readiness, effect.rebuild.?, effect.position.?, effect.spread.?, effect.shared.?),
        .OpenConstruction => Construction.openRow(self, effect.row.?, effect.root.?, effect.final.?),
        .OpenSelection => self.openSelection(effect.row.?, effect.root.?),
        .FinishRow => {
            self.memory.close(self.scope);
            self.refresh();
        },
        .ReserveSpreads, .BindSpread, .CommitSpread, .RegisterSource, .DescribeTarget, .InferField, .RejectConstruction => try Construction.apply(&self.constructed, effect, reply),
        else => try Fields.applyReplay(&self.fields, effect, reply),
    }
}

fn openSelection(frame: *Self, row: u64, root: u32) void {
    const graph = frame.graph;
    const selection = graph.pending.selections.get(@intCast(row));
    const source = Fields.View.read(graph, @fromBackingInt(root));

    _ = frame.memory.open(frame.scope, graph.scratch);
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
    const FieldView = @import("../fields/host.zig").View;
    const Object = @import("../objects.zig").Object;
    const Replay = Self;
    const Input = Replay.ConstructionRow;
    const Parts = std.meta.Child(@FieldType(Input, "parts"));
    const Activation = std.meta.Child(@FieldType(Input, "shape"));
    const Projection = std.meta.Child(@FieldType(Input, "projection"));
    const Scan = std.meta.Child(@FieldType(Projection, "scan"));
    const Members = std.meta.Child(@FieldType(Projection, "members"));
    const Spread = struct { fields: []const []const u8, values: []const u32, root: u64, open: bool, aliases: bool };

    pub const Frame = struct {
        graph: *Graph,
        object: Object,
        allocator: std.mem.Allocator,
        spread: std.MultiArrayList(Spread) = .empty,
        parts: Parts,
        members: Members = undefined,
        shape: Activation = undefined,
        projection: Projection = undefined,
        scan: Scan = undefined,
    };
    pub fn openRow(replay: *Replay, row: u64, root: u32, final: bool) void {
        const graph = replay.graph;
        const object = graph.pending.constructions.get(@intCast(row));
        const result = FieldView.read(graph, @fromBackingInt(root));
        const first: usize = @intCast(object.first);
        const count: usize = @intCast(object.count);
        const parts = graph.pending.construction_parts.slice();
        const columns = replay.constructions.columns;
        const frame = &replay.constructed;

        frame.* = .{ .graph = graph, .object = object, .allocator = replay.memory.open(replay.scope, graph.scratch), .parts = .{
            .explicit = parts.items(.name)[first..][0..count],
            .explicit_values = @ptrCast(parts.items(.value)[first..][0..count]),
            .fields = &.{},
            .values = &.{},
            .roots = &.{},
            .open = &.{},
            .aliases = &.{},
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

    pub fn apply(frame: *Frame, effect: anytype, reply: anytype) zx.Error!void {
        switch (effect.object_step) {
            .ReserveSpreads => try reserveObjectSpreadColumns(frame),
            .BindSpread => bindObjectSpreadFields(frame, effect.root.?, effect.declared.?, effect.inferred.?),
            .CommitSpread => commitObjectSpread(frame, effect.row.?, effect.root.?, effect.open.?, effect.aliases.?),
            .RegisterSource => reply.id = try registerConstructedSource(frame, effect.row.?, effect.type_id.?),
            .DescribeTarget => describeConstructedTarget(frame, effect.target.?),
            .InferField => try inferConstructedField(frame, effect.row.?, effect.name.?, effect.target.?),
            .RejectConstruction => return reportObjectConstruction(frame, effect.row, effect.message.?),
            else => unreachable,
        }
    }
    fn reserveObjectSpreadColumns(frame: *Frame) std.mem.Allocator.Error!void {
        frame.spread = .empty;

        try frame.spread.resize(frame.allocator, @intCast(frame.object.count));

        const columns = frame.spread.slice();

        frame.parts.fields = columns.items(.fields);
        frame.parts.values = columns.items(.values);
        frame.parts.roots = columns.items(.root);
        frame.parts.open = columns.items(.open);
        frame.parts.aliases = columns.items(.aliases);
    }
    fn bindObjectSpreadFields(frame: *Frame, root: u32, declared: bool, inferred: bool) void {
        const mode: FieldView.Mode = if (declared) .Declared else if (inferred) .Inferred else .Unknown;
        const source = FieldView.readMode(frame.graph, @fromBackingInt(root), mode);

        frame.members = .{ .names = source.names, .values = source.values };
    }
    fn commitObjectSpread(frame: *Frame, row: u64, root: u32, open: bool, aliases: bool) void {
        const index: usize = @intCast(row);
        const columns = frame.spread.slice();

        columns.items(.root)[index] = root;
        columns.items(.open)[index] = open;
        columns.items(.aliases)[index] = aliases;
        columns.items(.fields)[index] = if (aliases) &.{} else frame.members.names;
        columns.items(.values)[index] = if (aliases) &.{} else frame.members.values;
    }
    fn registerConstructedSource(frame: *Frame, index: u64, type_id: u32) zx.Error!u32 {
        const part = frame.object.part(frame.graph, @intCast(index));

        return @backingInt(try frame.graph.known(@fromBackingInt(type_id), part.span));
    }
    fn describeConstructedTarget(frame: *Frame, target: u32) void {
        const shape = FieldView.describe(frame.graph, frame.graph.root(@fromBackingInt(target)));

        frame.shape = .{
            .kind = @fromBackingInt(@backingInt(shape.kind)),
            .type_kind = shape.type_kind,
            .restricted = shape.restricted,
        };
    }
    fn inferConstructedField(frame: *Frame, index: u64, name: []const u8, target: u32) zx.Error!void {
        const part = frame.object.part(frame.graph, @intCast(index));
        const value = try frame.graph.field(part.value, name, frame.object.span);

        try frame.graph.expect(value, @fromBackingInt(target), frame.object.span);
    }
    fn reportObjectConstruction(frame: *Frame, index: ?u64, message: []const u8) zx.Error!void {
        const span = if (index) |row| frame.object.part(frame.graph, @intCast(row)).span else frame.object.span;

        return frame.graph.reporter.fail(.type_mismatch, span, message);
    }
};

pub const Readiness = struct {
    const Kind = @import("../nodes.zig").Kind;
    const Replay = Self;
    pub const Context = std.meta.Child(@FieldType(Replay.View, "readiness"));
    const Cache = std.meta.Child(@FieldType(Context, "cache"));

    const Slot = struct {
        const keys: usize = 0;
        const buckets: usize = 1;
        const sizes: usize = 0;
        const results: usize = 1;
        const offsets: usize = 2;
        const dependents: usize = 3;
        const known: usize = 0;
        const spread: usize = 1;
        const selection: usize = 2;
    };
    const CacheStorage = struct {
        revision: u64 = 0,
        index: [2][]const u32 = @splat(&.{}),
        edges: [4][]const u64 = @splat(&.{}),
        marks: [3][]const bool = @splat(&.{}),
    };
    pub const Closure = struct {
        arena: std.heap.ArenaAllocator,
        cache: CacheStorage = .{},
    };
    pub const Session = struct {
        closure: *Closure,
        graph: *const Graph,
        cache: Cache = undefined,
        pub fn bind(self: *Session) void {
            const cache = &self.closure.cache;

            self.cache = .{
                .revision = cache.revision,
                .index = &cache.index,
                .edges = &cache.edges,
                .marks = &cache.marks,
            };
        }
        pub fn context(self: *Session) Context {
            const kinds: []const Kind = self.graph.nodes.items(.kind);

            return .{
                .cache = &self.cache,
                .kinds = zx.columns.slice(@FieldType(Context, "kinds"), kinds),
                .revision = self.graph.object_revision,
                .constructions = self.graph.pending.constructions.len,
                .selections = self.graph.pending.selections.len,
            };
        }
    };
    pub fn updateReadiness(session: *Session, rebuild: bool, position: u64, spread: bool, shared: bool) std.mem.Allocator.Error!bool {
        const closure = session.closure;
        const graph = session.graph;
        const update = @import("generated_rx_update_object_readiness");
        const Update = std.meta.Child(update.Input);
        const Layout = std.meta.Child(@FieldType(Update, "layout"));
        const cache = &closure.cache;

        if (rebuild) {
            cache.index[Slot.keys] = &.{};
            _ = closure.arena.reset(.retain_capacity);
        }

        const allocator = closure.arena.allocator();
        const kinds: []const Kind = graph.nodes.items(.kind);
        const constructions = graph.pending.constructions.slice();
        const parts = graph.pending.construction_parts.slice();
        const selections = graph.pending.selections.slice();

        const input: Update = .{
            .cache = @ptrCast(&session.cache),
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
            .spread = spread,
            .shared = shared,
            .position = position,
        };

        const outcome = update.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (outcome.revision) |next| {
            cache.revision = next;
            session.cache.revision = next;
        }

        if (outcome.snapshot) |snapshot| {
            cache.edges[Slot.sizes] = snapshot.sizes;
            cache.edges[Slot.results] = snapshot.results;
            cache.edges[Slot.offsets] = snapshot.offsets;
            cache.edges[Slot.dependents] = snapshot.dependents;
            cache.marks[Slot.known] = snapshot.known;
            cache.marks[Slot.spread] = &.{};
            cache.marks[Slot.selection] = &.{};
            cache.index[Slot.buckets] = snapshot.buckets;
            cache.index[Slot.keys] = snapshot.keys;
        }

        if (outcome.spread_marks) |marks| cache.marks[Slot.spread] = marks;
        if (outcome.selection_marks) |marks| cache.marks[Slot.selection] = marks;

        return outcome.ready;
    }
};
