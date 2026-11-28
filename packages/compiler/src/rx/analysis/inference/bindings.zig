const zx = @import("zx");
const Graph = @import("types.zig");
const generated = @import("rx_options").generated_graph;
const Status = enum { Void, Pending, Value };
const CollisionAction = enum { Ignore, Defer, Conflict };
const Selection = struct { value: ?Graph.Id = null, multiple: bool = false };
pub const missing_message = "flow value is not defined in this scope";
pub const Use = struct { value: Graph.Id, span: zx.Span };
pub const Collision = struct { left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8 };
pub const Lookup = struct { candidates: []const Graph.Id, value: Graph.Id, span: zx.Span };

pub fn isVoid(graph: *const Graph, id: Graph.Id) bool {
    if (comptime generated) {
        const outcome = inspect(graph, id) catch unreachable;

        return outcome.message != null;
    }

    return seedStatus(graph, id) == .Void;
}

pub fn requireValue(graph: *Graph, value: Graph.Id, span: zx.Span) zx.Error!void {
    if (comptime generated) return require(graph, value, span);

    switch (seedStatus(graph, value)) {
        .Void => return graph.reporter.fail(.name, span, missing_message),
        .Value => {},
        .Pending => try graph.pending.value_uses.append(graph.pending.allocator, .{ .value = value, .span = span }),
    }
}

pub fn validateUsesSeed(graph: *const Graph) zx.Error!void {
    const uses = graph.pending.value_uses.slice();
    const index = seedMissing(graph, uses.items(.value)) orelse return;

    return graph.reporter.fail(.name, uses.items(.span)[index], missing_message);
}

pub fn distinct(graph: *Graph, left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8, action: CollisionAction) zx.Error!void {
    switch (action) {
        .Ignore => {},
        .Conflict => return graph.reporter.fail(.name, span, message),
        .Defer => try graph.pending.binding_collisions.append(graph.pending.allocator, .{ .left = left, .right = right, .span = span, .message = message }),
    }
}

pub fn propagateSeed(graph: *Graph, final: bool) zx.Error!void {
    const collisions = graph.pending.binding_collisions.slice();

    for (0..collisions.len) |index| {
        const row = collisions.get(index);

        if (seedPair(graph, row.left, row.right, final) == .Conflict) return graph.reporter.fail(.name, row.span, row.message);
    }

    const lookups = graph.pending.binding_lookups.slice();

    for (0..lookups.len) |index| {
        const query = lookups.get(index);
        const choice = seedSelect(graph, query.candidates);

        if (choice.multiple) continue;

        const candidate = choice.value orelse return graph.reporter.fail(.name, query.span, missing_message);

        try graph.unify(query.value, candidate, query.span);
    }
}

fn seedStatus(graph: *const Graph, id: Graph.Id) Status {
    const index = @backingInt(graph.root(id));
    const kind = graph.nodes.items(.kind)[index];
    const argument = graph.nodes.items(.argument)[index];

    if (kind == .Unknown) return .Pending;
    if (kind == .Known and argument == @backingInt(@import("frontend").types.scalarId(.void))) return .Void;

    return .Value;
}

pub fn seedPair(graph: *const Graph, left: Graph.Id, right: Graph.Id, final: bool) CollisionAction {
    const first = seedStatus(graph, left);

    if (first == .Void) return .Ignore;

    const second = seedStatus(graph, right);

    if (second == .Void) return .Ignore;

    return if (final or (first == .Value and second == .Value)) .Conflict else .Defer;
}

fn seedMissing(graph: *const Graph, values: []const Graph.Id) ?usize {
    for (values, 0..) |value, index| {
        if (seedStatus(graph, value) == .Void) return index;
    }

    return null;
}

fn seedSelect(graph: *const Graph, candidates: []const Graph.Id) Selection {
    var result: Selection = .{};

    for (candidates) |candidate| {
        if (seedStatus(graph, candidate) == .Void) continue;
        if (result.value != null) result.multiple = true;

        result.value = candidate;
    }

    return result;
}

const std = @import("std");
const Kind = @import("nodes.zig").Kind;
const Solve = @import("../project/workflow/solve/host.zig").Solve;
const Replay = std.meta.Child(@FieldType(Solve, "bindings"));
const Topology = std.meta.Child(@FieldType(Replay, "topology"));
const View = std.meta.Child(@FieldType(Topology, "graph"));
const Collisions = std.meta.Child(@FieldType(Replay, "collisions"));
const require_rule = @import("generated_rx_require_binding_value");
const Requirement = std.meta.Child(require_rule.Input);
const Required = @typeInfo(@typeInfo(@TypeOf(require_rule.executeValue)).@"fn".return_type.?).error_union.payload;

pub const Frame = struct {
    graph: *Graph,
    view: Replay,
    topology: Topology,
    nodes: View,
    collisions: Collisions,
    collision_spans: []const zx.Span,
    lookup_spans: []const zx.Span,
    use_spans: []const zx.Span,
    pub fn bind(self: *Frame, graph: *Graph) void {
        const pending = &graph.pending;
        const collisions = pending.binding_collisions.slice();
        const lookups = pending.binding_lookups.slice();
        const uses = pending.value_uses.slice();

        self.graph = graph;

        self.bindTopology();

        self.collision_spans = collisions.items(.span);
        self.lookup_spans = lookups.items(.span);
        self.use_spans = uses.items(.span);

        self.collisions = .{
            .left = @ptrCast(collisions.items(.left)),
            .right = @ptrCast(collisions.items(.right)),
            .messages = collisions.items(.message),
        };

        self.view = .{
            .topology = &self.topology,
            .collisions = &self.collisions,
            .candidates = @ptrCast(lookups.items(.candidates)),
            .values = @ptrCast(lookups.items(.value)),
            .uses = @ptrCast(uses.items(.value)),
        };
    }
    fn bindTopology(self: *Frame) void {
        self.nodes = view(Topology, self.graph);
        self.topology = .{ .graph = &self.nodes, .parents = self.graph.parents() };
    }

    pub fn refresh(self: *Frame) void {
        self.bindTopology();
    }
    pub fn unify(self: *Frame, row: usize, value: u32) zx.Error!void {
        try self.graph.unify(@fromBackingInt(self.view.values[row]), @fromBackingInt(value), self.lookup_spans[row]);
    }
    pub fn reject(self: *Frame, diagnostic: anytype) zx.Error {
        const spans = switch (diagnostic.source) {
            .Collision => self.collision_spans,
            .Lookup => self.lookup_spans,
            .Use => self.use_spans,
        };

        return self.graph.reporter.fail(.name, spans[@intCast(diagnostic.row)], diagnostic.message);
    }
};

pub fn inspect(graph: *const Graph, value: Graph.Id) zx.Error!Required {
    const RequireTopology = std.meta.Child(@FieldType(Requirement, "topology"));

    const input: Requirement = .{
        .topology = &.{ .graph = &view(RequireTopology, graph), .parents = graph.parents() },
        .value = @backingInt(value),
    };

    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(require_rule.executeValue, empty.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);
}

pub fn require(graph: *Graph, value: Graph.Id, span: zx.Span) zx.Error!void {
    const result = try inspect(graph, value);

    if (result.message) |message| return graph.reporter.fail(.name, span, message);
    if (result.pending) try graph.pending.value_uses.append(graph.pending.allocator, .{ .value = value, .span = span });
}

pub fn view(comptime Target: type, graph: *const Graph) std.meta.Child(@FieldType(Target, "graph")) {
    const Columns = std.meta.Child(@FieldType(Target, "graph"));
    const rows = graph.nodes.slice();
    const kinds: []const Kind = rows.items(.kind);

    return .{ .kinds = zx.columns.slice(@FieldType(Columns, "kinds"), kinds), .arguments = rows.items(.argument) };
}
