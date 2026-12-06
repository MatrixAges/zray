const zx = @import("zx");
const Graph = @import("types.zig");

pub const Use = struct { value: Graph.Id, span: zx.Span };
pub const Collision = struct { left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8 };
pub const Lookup = struct { candidates: []const Graph.Id, value: Graph.Id, span: zx.Span };
const std = @import("std");
const rx = @import("rx");
const Kind = @import("nodes.zig").Kind;
const Solve = @import("../project/constraints.zig").Solver.Solve;
const Replay = zx.facade.DerefOne(@FieldType(Solve, "bindings"));
const TopologyField = @FieldType(Replay, "topology");
const Topology = zx.facade.DerefOne(TopologyField);
const GraphField = @FieldType(Topology, "graph");
const View = zx.facade.DerefOne(GraphField);
const CollisionsField = @FieldType(Replay, "collisions");
const Collisions = zx.facade.DerefOne(CollisionsField);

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
        self.nodes = view(Topology, graph);
        self.topology = .{ .graph = rx.ptrOrVal(GraphField, &self.nodes), .parents = graph.parents() };
        self.collision_spans = collisions.items(.span);
        self.lookup_spans = lookups.items(.span);
        self.use_spans = uses.items(.span);

        self.collisions = .{
            .left = @ptrCast(collisions.items(.left)),
            .right = @ptrCast(collisions.items(.right)),
            .messages = collisions.items(.message),
        };

        self.view = .{
            .topology = rx.ptrOrVal(TopologyField, &self.topology),
            .collisions = rx.ptrOrVal(CollisionsField, &self.collisions),
            .candidates = @ptrCast(lookups.items(.candidates)),
            .values = @ptrCast(lookups.items(.value)),
            .uses = @ptrCast(uses.items(.value)),
        };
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

pub fn view(comptime Target: type, graph: *const Graph) zx.facade.DerefOne(@FieldType(Target, "graph")) {
    const Columns = zx.facade.DerefOne(@FieldType(Target, "graph"));
    const rows = graph.nodes.slice();
    const kinds: []const Kind = rows.items(.kind);

    return .{ .kinds = zx.columns.slice(@FieldType(Columns, "kinds"), kinds), .arguments = rows.items(.argument) };
}
