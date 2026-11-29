const zx = @import("zx");
const Graph = @import("../types.zig");
const AssignmentClasses = @import("../assignment/seed/base.zig");
const validateAssignments = @import("../assignment/validation/seed.zig").validate;
const defaults = @import("../sequences/defaults/seed.zig");
const std = @import("std");
const Construction = @import("../construction/seed.zig");
const Selection = @import("../objects.zig").Projection;
const Sequences = @import("../sequences.zig");
const bindings = @import("../bindings.zig");
const optional = @import("../optional/seed.zig");
const lengths = @import("../projections/seed.zig");
const indexes = @import("../index/seed.zig");

pub fn finish(graph: *Graph) zx.Error!void {
    var workspace = std.heap.ArenaAllocator.init(graph.scratch);

    defer workspace.deinit();

    return run(graph, &workspace);
}

fn run(graph: *Graph, workspace: *std.heap.ArenaAllocator) zx.Error!void {
    while (true) {
        const revision = graph.revision;

        try bindings.validateUsesSeed(graph);
        try bindings.propagateSeed(graph, false);
        try propagateNonNull(graph, false);
        try Sequences.replaySeed(graph);
        try Construction.replaySeed(graph, false);
        try Selection.replaySeed(graph, false);
        try lengths.replay(graph);
        try indexes.replay(graph);
        if (graph.revision != revision) continue;

        _ = workspace.reset(.retain_capacity);
        const allocator = workspace.allocator();
        const classes = try AssignmentClasses.init(graph, allocator);

        try classes.propagate(graph);

        if (graph.revision != revision) continue;
        if (try defaults.apply(graph, classes)) continue;
        try classes.materialize(graph, allocator);
        if (graph.revision != revision) continue;
        if (try indexes.defaultLists(graph)) continue;

        const final_revision = graph.revision;

        try propagateNonNull(graph, true);

        if (graph.revision != final_revision) continue;
        try Selection.replaySeed(graph, true);
        if (graph.revision != final_revision) continue;
        try Construction.replaySeed(graph, true);
        if (graph.revision != final_revision) continue;
        try lengths.validate(graph);
        try bindings.propagateSeed(graph, true);
        try validateAssignments(graph);

        return;
    }
}

fn propagateNonNull(graph: *Graph, infer_source: bool) zx.Error!void {
    const projections = graph.pending.nonnull.slice();

    for (0..projections.len) |index| {
        const projection = projections.get(index);

        if (try optional.guarded(graph, projection.source, projection.span)) |value| {
            try graph.unify(projection.value, value, projection.span);
        } else if (infer_source and graph.shape(projection.value) != .unknown) {
            const container = try graph.add(.{ .optional = projection.value }, projection.span);

            try graph.unify(projection.source, container, projection.span);
        }
    }
}
