const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Nodes = @import("../nodes.zig");
const Topology = @import("../optional/topology.zig").borrowType;
const Solve = @import("../../project/workflow/solve/abi.zig").Solve;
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

const entry = @import("generated_rx_read_non_null");
const Input = std.meta.Child(entry.Input);

pub fn read(graph: *Graph, source: Graph.Id, span: zx.Span) zx.Error!Graph.Id {
    var topology: Topology(Input) = undefined;

    topology.bind(graph);

    const input: Input = .{
        .graph = &topology.graph,
        .known = &topology.known,
        .parents = topology.parents,
        .value = @backingInt(source),
    };

    var bytes: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);
    const guard = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch unreachable;

    if (guard.registration) |request| {
        return (try @import("../known.zig").registerPayload(graph, request.type_id, request.remaining, span)).node;
    }

    if (guard.value) |value| return @fromBackingInt(value);

    const value = try graph.add(.unknown, span);

    errdefer graph.nodes.len -= 1;

    try graph.pending.nonnull.append(graph.pending.allocator, .{ .source = source, .value = value, .span = span });

    return value;
}
