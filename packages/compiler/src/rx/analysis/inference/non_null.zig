const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const optional_seed = @import("optional/seed.zig");
const generated = @import("rx_options").generated_graph;

pub const Projection = struct { source: Graph.Id, value: Graph.Id, span: zx.Span };

pub fn read(graph: *Graph, source: Graph.Id, span: zx.Span) zx.Error!Graph.Id {
    const payload = if (comptime generated)
        try query(graph, source, .Guard, span)
    else
        try optional_seed.guarded(graph, source, span);

    if (payload) |value| return value;

    const value = try graph.add(.unknown, span);

    errdefer {
        if (comptime generated) graph.nodes.len -= 1;
    }

    try graph.pending.nonnull.append(graph.pending.allocator, .{ .source = source, .value = value, .span = span });

    return value;
}

pub fn propagateSeed(graph: *Graph, infer_source: bool) zx.Error!void {
    const projections = graph.pending.nonnull.slice();

    for (0..projections.len) |index| {
        const projection = projections.get(index);

        if (try optional_seed.guarded(graph, projection.source, projection.span)) |value| {
            try graph.unify(projection.value, value, projection.span);
        } else if (infer_source and graph.shape(projection.value) != .unknown) {
            try infer(graph, projection);
        }
    }
}

fn infer(graph: *Graph, projection: Projection) zx.Error!void {
    const optional = try graph.add(.{ .optional = projection.value }, projection.span);

    try graph.unify(projection.source, optional, projection.span);
}

const Nodes = @import("nodes.zig");
const Topology = Graph.OptionalTopology;
const Solve = @import("../project/workflow/solve/host.zig").Solve;
const Replay = std.meta.Child(@FieldType(Solve, "non_null"));

pub const Frame = struct {
    graph: *Graph,
    view: Replay,
    topology: Topology(Replay),
    spans: []const zx.Span,
    pub fn bind(self: *Frame, graph: *Graph) void {
        const projections = graph.pending.nonnull.slice();

        self.graph = graph;
        self.spans = projections.items(.span);

        self.topology.bind(graph);

        self.view = .{
            .graph = &self.topology.graph,
            .parents = self.topology.parents,
            .known = &self.topology.known,
            .sources = @ptrCast(projections.items(.source)),
            .values = @ptrCast(projections.items(.value)),
        };
    }
    pub fn refresh(frame: *Frame) void {
        frame.topology.bind(frame.graph);
        frame.view.parents = frame.topology.parents;
    }
    pub fn register(frame: *Frame, row: usize, value: u32) zx.Error!u32 {
        return @backingInt(try frame.graph.known(@fromBackingInt(value), frame.spans[row]));
    }

    pub fn reserve(frame: *Frame, row: usize, payload: u32) std.mem.Allocator.Error!u32 {
        const created = Nodes.append(frame.graph, .{ .optional = @fromBackingInt(payload) }, frame.spans[row]) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return @backingInt(created);
    }
    pub fn merge(frame: *Frame, row: usize, left: u32, right: u32) zx.Error!void {
        try frame.graph.unify(@fromBackingInt(left), @fromBackingInt(right), frame.spans[row]);
    }
};

const Known = @import("known.zig");
const query_rule = @import("generated_rx_optional_query");
const QueryInput = std.meta.Child(query_rule.Input);
const QueryView = std.meta.Child(@FieldType(QueryInput, "view"));
const QueryStore = std.meta.Child(@FieldType(query_rule.zx_pending, "store_0"));
const QueryEffect = std.meta.Child(QueryStore);

const QueryFrame = struct {
    graph: *Graph,
    topology: Topology(QueryView) = undefined,
    view: QueryView = undefined,
    spans: []const zx.Span = undefined,
    fn bind(self: *QueryFrame) void {
        const rows = self.graph.nodes.slice();

        self.topology.bind(self.graph);

        self.spans = rows.items(.span);

        self.view = .{
            .graph = &self.topology.graph,
            .known = &self.topology.known,
            .parents = self.topology.parents,
            .allowed = rows.items(.allowed),
        };
    }
};

pub fn hint(graph: *Graph, source: Graph.Id) zx.Error!?Graph.Id {
    if (comptime !generated) return optional_seed.hint(graph, source);

    return query(graph, source, .Hint, null);
}

fn query(graph: *Graph, source: Graph.Id, mode: @FieldType(QueryInput, "mode"), span: ?zx.Span) zx.Error!?Graph.Id {
    var frame: QueryFrame = .{ .graph = graph };

    frame.bind();

    const input: QueryInput = .{
        .view = &frame.view,
        .mode = mode,
        .value = @backingInt(source),
    };

    const Host = struct {
        frame: *QueryFrame,
        span: ?zx.Span,
        reply: *QueryEffect,
        store_0: *QueryStore,
        pub fn commit(host: *@This(), pending: query_rule.zx_pending) zx.Error!void {
            const command = pending.store_0 orelse return;
            const current = host.frame;
            const result = try Known.registerPayload(current.graph, command.value, command.remaining, host.span orelse current.spans[command.root]);

            current.bind();

            host.reply.* = .{
                .root = command.root,
                .value = @backingInt(result.node),
                .remaining = result.remaining,
            };
        }
    };

    var reply: QueryEffect = .{ .root = 0, .value = 0, .remaining = 0 };
    var store: QueryStore = &reply;
    var host: Host = .{ .frame = &frame, .span = span, .reply = &reply, .store_0 = &store };
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, graph.scratch);
    const result = query_rule.executeIn(scratch.allocator(), &input, &host) catch |err| return @import("frontend").project.executionError(err);

    if (result.diagnostic) |issue| return graph.reporter.fail(.unsupported, frame.spans[issue.root], issue.message);

    return if (result.value) |id| @fromBackingInt(id) else null;
}
