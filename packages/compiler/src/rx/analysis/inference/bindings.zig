const zx = @import("zx");
const Graph = @import("types.zig");
const CollisionAction = enum { Ignore, Defer, Conflict };
pub const missing_message = "flow value is not defined in this scope";
pub const Use = struct { value: Graph.Id, span: zx.Span };
pub const Collision = struct { left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8 };
pub const Lookup = struct { candidates: []const Graph.Id, value: Graph.Id, span: zx.Span };

pub fn requireValue(graph: *Graph, value: Graph.Id, span: zx.Span) zx.Error!void {
    return require(graph, value, span);
}

pub fn distinct(graph: *Graph, left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8, action: CollisionAction) zx.Error!void {
    switch (action) {
        .Ignore => {},
        .Conflict => return graph.reporter.fail(.name, span, message),
        .Defer => try graph.pending.binding_collisions.append(graph.pending.allocator, .{ .left = left, .right = right, .span = span, .message = message }),
    }
}

const std = @import("std");
const Kind = @import("nodes.zig").Kind;
const Solve = @import("../project/constraints.zig").Solver.Solve;
const Replay = std.meta.Child(@FieldType(Solve, "bindings"));
const Topology = std.meta.Child(@FieldType(Replay, "topology"));
const View = std.meta.Child(@FieldType(Topology, "graph"));
const Collisions = std.meta.Child(@FieldType(Replay, "collisions"));
const require_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRequireBindingValue", "rx_require_binding_value");
const Requirement = std.meta.Child(require_rule.Input);
const Required = std.meta.Child(require_rule.Output);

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

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const required = require_rule.executeIn(scratch.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);

    return required.*;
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
