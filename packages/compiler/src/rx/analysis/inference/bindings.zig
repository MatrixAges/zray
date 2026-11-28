const zx = @import("zx");
const Graph = @import("types.zig");
const generated = @import("rx_options").generated_graph;
const host = @import("bindings/host.zig");
const Status = enum { Void, Pending, Value };
const CollisionAction = enum { Ignore, Defer, Conflict };
const Selection = struct { value: ?Graph.Id = null, multiple: bool = false };
pub const missing_message = "flow value is not defined in this scope";
pub const Use = struct { value: Graph.Id, span: zx.Span };
pub const Collision = struct { left: Graph.Id, right: Graph.Id, span: zx.Span, message: []const u8 };
pub const Lookup = struct { candidates: []const Graph.Id, value: Graph.Id, span: zx.Span };

pub fn isVoid(graph: *const Graph, id: Graph.Id) bool {
    if (comptime generated) {
        const outcome = host.inspect(graph, id) catch unreachable;

        return outcome.message != null;
    }

    return seedStatus(graph, id) == .Void;
}

pub fn requireValue(graph: *Graph, value: Graph.Id, span: zx.Span) zx.Error!void {
    if (comptime generated) return host.require(graph, value, span);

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
