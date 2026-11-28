const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Nodes = @import("../nodes.zig");
const scalar = @import("../scalar/seed.zig");
const Fields = @import("../unification/fields/seed.zig");

pub fn merge(self: *Graph, left: Graph.Id, right: Graph.Id, span: zx.Span, depth: usize) zx.Error!void {
    const work = try prepare(self, left, right, span, depth);

    switch (work.route) {
        .Same => return,
        .Depth => return depthLimit(self, span),
        .Recursive => return recursive(self, span),
        else => {},
    }

    const first = self.nodeAt(work.left);
    const second = self.nodeAt(work.right);
    const shape = try combine(self, first.shape, second.shape, work.route, span, depth);

    try publishSeed(self, @fromBackingInt(work.left), @fromBackingInt(work.right), first, second, shape, span);
}

fn combine(self: *Graph, left: Graph.Shape, right: Graph.Shape, route: Route, span: zx.Span, depth: usize) zx.Error!Graph.Shape {
    switch (route) {
        .Left => return left,
        .Right => return right,
        .Known => {
            const declared = if (left == .known) left else right;
            const inferred = if (left == .known) right else left;

            try applyKnown(self, inferred, concreteType(self, left, right), span, depth);

            return declared;
        },
        .Child => {
            const a = if (left == .list) left.list else left.optional;
            const b = if (right == .list) right.list else right.optional;

            try merge(self, a, b, span, depth + 1);
        },
        .Tuple => for (left.tuple, right.tuple) |a, b| {
            try merge(self, a, b, span, depth + 1);
        },
        .Object => return .{ .object = try Fields.combine(self, left.object, right.object, span, depth + 1) },
        else => |issue| return self.reporter.fail(.type_mismatch, span, shapeMessage(issue)),
    }

    return left;
}

fn applyKnown(self: *Graph, shape: Graph.Shape, concrete: ?zx.ir.Type, span: zx.Span, depth: usize) zx.Error!void {
    switch (shape) {
        .known, .sequence => {},
        .object => |fields| try Fields.applyKnown(self, fields, concrete.?.object, span, depth + 1),
        .list, .optional => |child| {
            const value = concrete.?;
            const type_id = if (shape == .list) value.list else value.optional;

            try merge(self, child, try self.known(type_id, span), span, depth + 1);
        },
        .tuple => |children| {
            const tuple = concrete.?.tuple;

            for (children, 0..) |child, index| {
                try merge(self, child, try self.known(tuple.at(index), span), span, depth + 1);
            }
        },
        .unknown => unreachable,
    }
}

fn shapeMessage(route: Route) []const u8 {
    return switch (route) {
        .SequenceMismatch => "a sequence requires a list or tuple type",
        .ShapeMismatch => "incompatible inferred input shapes",
        .TupleMismatch => "incompatible inferred tuple lengths",
        .ConcreteMismatch => "input uses require different concrete types",
        .ConcreteObjectMismatch => "input object requirements conflict with its complete type",
        .ConcreteContainerMismatch => "input container requirements conflict with its complete type",
        .ConcreteTupleMismatch => "input tuple requirements conflict with its complete type",
        else => unreachable,
    };
}

pub fn compressRoot(parents: []u32, index: u32, first: u32) u32 {
    var current = index;
    var next = first;

    while (next != current) {
        const grandparent = parents[next];

        parents[current] = grandparent;
        current = grandparent;
        next = parents[current];
    }

    return current;
}

fn publishSeed(graph: *Graph, parent: Graph.Id, child: Graph.Id, first: Graph.Node, second: Graph.Node, shape: Graph.Shape, span: zx.Span) zx.Error!void {
    graph.setShape(@backingInt(parent), shape);
    graph.parents()[@backingInt(child)] = @backingInt(parent);

    const constraints = scalar.combine(
        .{ .allowed = first.allowed, .fallback = first.fallback },
        .{ .allowed = second.allowed, .fallback = second.fallback },
    );

    graph.nodes.items(.fallback)[@backingInt(parent)] = if (constraints.fallback) |fallback| @backingInt(fallback) else null;

    graph.revision += 1;
    graph.object_revision += 1;

    if (constraints.allowed) |mask| try graph.restrict(parent, mask, span);
}

const Route = enum {
    Ready,
    Same,
    Depth,
    Recursive,
    Left,
    Right,
    Known,
    Child,
    Tuple,
    Object,
    SequenceMismatch,
    ShapeMismatch,
    TupleMismatch,
    ConcreteMismatch,
    ConcreteObjectMismatch,
    ConcreteContainerMismatch,
    ConcreteTupleMismatch,
};

const Work = struct {
    left: u32,
    right: u32,
    route: Route,
};

fn prepare(graph: *const Graph, left: Graph.Id, right: Graph.Id, span: zx.Span, depth: usize) zx.Error!Work {
    if (depth >= 256) return .{ .left = @backingInt(left), .right = @backingInt(right), .route = .Depth };

    const a = graph.root(left);
    const b = graph.root(right);

    if (a == b) return .{ .left = @backingInt(a), .right = @backingInt(b), .route = .Same };
    try checkOccurs(graph, a, b, span);

    const first = graph.shapeAt(@backingInt(a));
    const second = graph.shapeAt(@backingInt(b));

    return .{
        .left = @backingInt(a),
        .right = @backingInt(b),
        .route = seed(first, second, concreteType(graph, first, second)),
    };
}

fn concreteType(graph: *const Graph, left: Graph.Shape, right: Graph.Shape) ?zx.ir.Type {
    if (left == .known and right != .unknown and right != .known) return graph.types.get(left.known);
    if (right == .known and left != .unknown and left != .known) return graph.types.get(right.known);

    return null;
}

fn seed(left: Graph.Shape, right: Graph.Shape, concrete: ?zx.ir.Type) Route {
    if (left == .unknown) return .Right;
    if (right == .unknown) return .Left;

    if (left == .known or right == .known) {
        const declared = if (left == .known) left else right;
        const inferred = if (left == .known) right else left;

        return switch (inferred) {
            .known => |id| if (declared.known == id) .Known else .ConcreteMismatch,
            .sequence => if (concrete.? == .list or concrete.? == .tuple) .Known else .SequenceMismatch,
            .object => if (concrete.? == .object) .Known else .ConcreteObjectMismatch,
            .list => if (concrete.? == .list) .Known else .ConcreteContainerMismatch,
            .optional => if (concrete.? == .optional) .Known else .ConcreteContainerMismatch,
            .tuple => |items| if (concrete.? == .tuple and concrete.?.tuple.len == items.len) .Known else .ConcreteTupleMismatch,
            .unknown => unreachable,
        };
    }

    if (left == .sequence) return if (right == .sequence or right == .list or right == .tuple) .Right else .SequenceMismatch;
    if (right == .sequence) return if (left == .list or left == .tuple) .Left else .SequenceMismatch;
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) return .ShapeMismatch;

    return switch (left) {
        .list, .optional => .Child,
        .tuple => if (left.tuple.len == right.tuple.len) .Tuple else .TupleMismatch,
        .object => .Object,
        else => unreachable,
    };
}

fn checkOccurs(graph: *const Graph, left: Graph.Id, right: Graph.Id, span: zx.Span) zx.Error!void {
    const rows = graph.nodes.slice();
    const kinds = rows.items(.kind);
    const members = rows.items(.members);
    const a = @backingInt(left);
    const b = @backingInt(right);

    if (!hasChildren(kinds[a], members[a]) and !hasChildren(kinds[b], members[b])) return;
    if (try contains(graph, left, right, span, 0) or try contains(graph, right, left, span, 0)) return recursive(graph, span);
}

fn hasChildren(kind: Nodes.Kind, members: []const u32) bool {
    return kind == .List or kind == .Optional or (kind != .Known and members.len != 0);
}

fn recursive(graph: *const Graph, span: zx.Span) zx.Error {
    return graph.reporter.fail(.type_mismatch, span, "inference would require a recursive input type");
}

fn depthLimit(graph: *const Graph, span: zx.Span) zx.Error {
    return graph.reporter.fail(.unsupported, span, "type inference nesting exceeds 256 levels");
}

fn contains(self: *const Graph, parent: Graph.Id, child: Graph.Id, span: zx.Span, depth: usize) zx.Error!bool {
    if (depth >= 256) return depthLimit(self, span);

    const root = self.root(parent);

    if (root == child) return true;

    switch (self.shapeAt(@backingInt(root))) {
        .list, .optional => |nested| return contains(self, nested, child, span, depth + 1),
        .tuple => |items| for (items) |item| {
            if (try contains(self, item, child, span, depth + 1)) return true;
        },
        .object => |fields| for (fields.values()) |value| {
            if (try contains(self, value, child, span, depth + 1)) return true;
        },
        else => {},
    }

    return false;
}
