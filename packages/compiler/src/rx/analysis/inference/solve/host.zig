const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Bindings = @import("../bindings.zig");
const generated = @import("rx_options").generated_graph;
const NonNull = @import("../non_null.zig");
const ObjectClosure = @import("../object_closure/host.zig").Closure;
const Projections = @import("../projections/publish.zig").Frame;
const Known = @import("../known.zig");
const Objects = @import("../object_closure/replay.zig");
const Input = @import("../../project/workflow/solve/host.zig").Solve;
const Resolve = @import("../resolve/host.zig");

pub const Frame = struct {
    graph: *Graph = undefined,
    input: if (generated) Input else void = undefined,
    resolution: if (generated) Resolve.Frame else void = if (generated) .{} else {},
    workspace: std.heap.ArenaAllocator,
    closure: if (generated) ObjectClosure else void,
    scope: *zx.memory.ArenaScope = undefined,
    objects: if (generated) Objects else void = if (generated) .{} else {},
    assignments: if (generated) Assignments.ViewFrame else void = undefined,
    bindings: if (generated) Bindings.Frame else void = undefined,
    non_null: if (generated) NonNull.Frame else void = undefined,
    projections: if (generated) Projections else void = undefined,
    pub fn bind(self: *Frame, graph: *Graph, scope: *zx.memory.ArenaScope) void {
        self.graph = graph;
        self.scope = scope;
        scope.active = self.workspace.allocator();

        self.input = .{
            .bindings = &self.bindings.view,
            .non_null = &self.non_null.view,
            .lengths = &self.projections.lengths,
            .indexes = &self.projections.indexes,
            .assignments = &self.assignments.view,
            .objects = &self.objects.view,
            .sequences = &self.projections.sequences,
            .validation = &self.assignments.validation,
        };
    }

    pub fn release(self: *Frame) void {
        _ = self.workspace.reset(.free_all);
        _ = self.closure.arena.reset(.free_all);
    }
    pub fn deinit(self: *Frame, scope: *zx.memory.ArenaScope) void {
        if (comptime generated) {
            self.resolution.close();
            self.objects.memory.close(scope);
        }

        self.workspace.deinit();

        if (comptime generated) self.closure.arena.deinit();
    }

    pub fn replay(self: *Frame, effect: anytype, reply: anytype) zx.Error!void {
        const graph = self.graph;

        switch (effect.step) {
            .ReadRevision => reply.revision = graph.revision,
            .RefreshLengths => self.projections.bindLengths(graph),
            .RefreshIndexes => self.projections.bindIndexes(graph),
            .MarkIndexResolved => graph.pending.indexes.items(.resolved)[@intCast(effect.row.?)] = true,
            .RefreshSequences => self.projections.bindSequences(graph),
            .RefreshObjects => self.objects.bind(graph, &self.closure, self.scope),
            .RefreshAssignments => self.assignments.bind(graph),
            .RefreshValidation => {
                self.resolution.bind(graph, self.scope);
                self.assignments.bindValidation(graph, &self.resolution.view);
            },
            .RefreshAssignmentTypes => self.assignments.topology.bindTypes(graph),
            .RegisterAssignmentPayload => {
                const span = graph.nodes.items(.span)[effect.left.?];
                const result = try Known.registerPayload(graph, effect.right.?, effect.budget.?, span);

                self.assignments.refresh();

                reply.id = @backingInt(result.node);
                reply.remaining = result.remaining;
            },
            .ReserveAssignmentOptional => {
                const span = graph.nodes.items(.span)[effect.left.?];
                const count = std.math.cast(usize, effect.budget.?) orelse return error.OutOfMemory;

                reply.id = @backingInt(try graph.addContainers(@fromBackingInt(effect.right.?), .optional, count, span));
            },
            .MergeAssignmentClass => {
                const index: u32 = @intCast(effect.row.?);

                try graph.unify(@fromBackingInt(index), @fromBackingInt(effect.right.?), graph.nodes.items(.span)[index]);

                self.assignments.refresh();
            },
            .RejectAssignmentDepth => return graph.reporter.fail(.unsupported, graph.nodes.items(.span)[effect.left.?], "type inference nesting exceeds 256 levels"),
            .UnifyBinding => try self.bindings.unify(@intCast(effect.row.?), effect.right.?),
            .RefreshBindings => self.bindings.bind(graph),
            .RejectBinding => return self.bindings.reject(effect.diagnostic.?),
            .MergeNonNull => try self.non_null.merge(@intCast(effect.row.?), effect.left.?, effect.right.?),
            .RefreshNonNull => self.non_null.bind(graph),
            .ReserveNonNull => reply.id = try self.non_null.reserve(@intCast(effect.row.?), effect.right.?),
            .RegisterNonNull => reply.id = try self.non_null.register(@intCast(effect.row.?), effect.right.?),
        }
    }
};

const Assignments = struct {
    const Topology = Graph.OptionalTopology;
    const Solve = @import("../../project/workflow/solve/host.zig").Solve;
    const Request = child(Solve, "assignments");
    const View = child(Request, "view");
    const Validation = child(Solve, "validation");
    const Rows = child(Request, "rows");
    const Sequences = child(Request, "sequences");

    pub const ViewFrame = struct {
        graph: *Graph,
        view: Request,
        validation: Validation,
        validation_columns: child(Validation, "columns"),
        topology: Topology(View),
        merge_view: View,
        nodes: child(Request, "nodes"),
        edges: child(Rows, "edges"),
        rows: Rows,
        sequences: Sequences,
        sequence_rows: child(Sequences, "sequence"),
        indexes: child(Request, "indexes"),
        pub fn bind(self: *ViewFrame, graph: *Graph) void {
            self.graph = graph;

            self.refresh();

            const edges = graph.pending.assignments.slice();

            self.edges = .{
                .left = @ptrCast(edges.items(.value)),
                .right = @ptrCast(edges.items(.expected)),
            };

            self.rows = .{ .edges = &self.edges, .spans = .Assignment };

            const sequences = graph.pending.sequences.slice();

            self.sequence_rows = .{ .values = @ptrCast(sequences.items(.value)), .elements = @ptrCast(sequences.items(.elements)) };
            self.sequences.sequence = &self.sequence_rows;
            self.sequences.spans = .Sequence;

            const indexes = graph.pending.indexes.slice();

            self.indexes = .{ .values = @ptrCast(indexes.items(.value)), .resolved = indexes.items(.resolved) };

            self.view = .{
                .view = &self.merge_view,
                .nodes = &self.nodes,
                .rows = &self.rows,
                .sequences = &self.sequences,
                .indexes = &self.indexes,
                .node_spans = .Node,
            };
        }

        pub fn bindValidation(self: *ViewFrame, graph: *Graph, resolver: @FieldType(Validation, "resolver")) void {
            const edges = graph.pending.assignments.slice();

            self.topology.bind(graph);

            self.validation_columns = .{
                .graph = &self.topology.graph,
                .left = @ptrCast(edges.items(.value)),
                .right = @ptrCast(edges.items(.expected)),
                .parents = self.topology.parents,
            };

            self.validation = .{
                .resolver = resolver,
                .spans = .Assignment,
                .columns = &self.validation_columns,
            };
        }
        pub fn refresh(self: *ViewFrame) void {
            const rows = self.graph.nodes.slice();

            self.topology.bind(self.graph);

            self.nodes = .{ .kinds = self.topology.graph.kinds, .allowed = rows.items(.allowed) };
            self.sequences.members = rows.items(.members);

            self.merge_view = .{
                .graph = &self.topology.graph,
                .parents = self.topology.parents,
                .known = &self.topology.known,
                .allowed = self.nodes.allowed,
            };
        }
    };

    fn child(comptime T: type, comptime field: []const u8) type {
        return std.meta.Child(@FieldType(T, field));
    }
};

pub fn ScopedBuffer(comptime size: usize) type {
    return struct {
        const Self = @This();

        bytes: [size]u8 = undefined,
        arena: std.heap.ArenaAllocator = undefined,
        front: std.heap.BufferFirstAllocator = undefined,
        previous: ?std.mem.Allocator = null,
        pub fn open(self: *Self, scope: *zx.memory.ArenaScope, allocator: std.mem.Allocator) std.mem.Allocator {
            self.arena = .init(allocator);
            self.front = .init(&self.bytes, self.arena.allocator());
            self.previous = scope.active;
            scope.active = self.front.allocator();

            return scope.active;
        }

        pub fn close(self: *Self, scope: *zx.memory.ArenaScope) void {
            const previous = self.previous orelse return;

            scope.active = previous;
            self.previous = null;

            self.arena.deinit();
        }
    };
}
