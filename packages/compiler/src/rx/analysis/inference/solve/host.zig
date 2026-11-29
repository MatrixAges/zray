const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Bindings = @import("../bindings.zig");
const generated = @import("rx_options").generated_graph;
const NonNull = @import("../non_null.zig");
const ObjectClosure = @import("../object_closure/replay.zig").Readiness.Closure;
const Projections = Projection.ProjectionFrame;
const Known = @import("../known.zig");
const Objects = @import("../object_closure/replay.zig");
const Input = @import("../../project/workflow/solve/host.zig").Solve;

pub const Frame = struct {
    graph: *Graph = undefined,
    input: if (generated) Input else void = undefined,
    resolution: if (generated) Resolution.Cursor else void = if (generated) .{} else {},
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

pub const Projection = struct {
    const Access = @import("../fields/host.zig");
    const Index = @import("../sequences.zig").Index;
    const Registration = @import("../assignment/registration/host.zig");

    pub fn commit(graph: *Graph, immediate: ?*const Index, effect: anytype, reply: anytype) zx.Error!void {
        switch (effect.projection_step) {
            .AppendIndex => try graph.pending.indexes.append(graph.pending.allocator, immediate.?.*),
            .ExpectSequence => {
                const sequence = graph.pending.sequences.get(@intCast(effect.site.?.row));

                const targets: Registration.Targets = if (effect.repeated) |child|
                    .{ .repeated = @fromBackingInt(child) }

                else if (effect.declared.?)
                    .{ .declared = effect.members.? }
                else
                    .{ .inferred = effect.members.? };

                try Registration.expectMany(graph, sequence.elements, sequence.spans, targets);
            },
            .RegisterType => {
                const id = try graph.known(@fromBackingInt(effect.left.?), span(graph, immediate, effect.site.?));

                reply.id = @backingInt(id);
            },
            .Merge => try graph.unify(@fromBackingInt(effect.left.?), @fromBackingInt(effect.right.?), span(graph, immediate, effect.site.?)),
            .RequireList => {
                const id = try graph.payload(@fromBackingInt(effect.left.?), .list, span(graph, immediate, effect.site.?));

                reply.id = @backingInt(id);
            },
            .ReadLength => {
                const id = try Access.open(graph, @fromBackingInt(effect.left.?), Access.length_name, span(graph, immediate, effect.site.?));

                reply.id = @backingInt(id);
            },
            .Reject => return graph.reporter.fail(
                if (effect.unsupported.?) .unsupported else .type_mismatch,
                span(graph, immediate, effect.site.?),
                effect.message.?,
            ),
        }
    }
    fn span(graph: *const Graph, immediate: ?*const Index, site: anytype) zx.Span {
        const row: usize = @intCast(site.row);

        return switch (site.spans) {
            .Node => graph.nodes.items(.span)[row],
            .Assignment => graph.pending.assignments.items(.span)[row],
            .Length => graph.pending.lengths.items(.span)[row],
            .Index => if (immediate) |entry| entry.span else graph.pending.indexes.items(.span)[row],
            .IndexPosition => if (immediate) |entry| entry.index_span else graph.pending.indexes.items(.index_span)[row],
            .Sequence => graph.pending.sequences.items(.span)[row],
            .SequenceElement => graph.pending.sequences.items(.spans)[row][0],
            .Selection => graph.pending.selections.items(.span)[row],
        };
    }

    const Nodes = @import("../nodes.zig");
    const Target = @import("../sequences.zig").Target;
    const Solve = @import("../../project/workflow/solve/host.zig").Solve;
    const Sequences = std.meta.Child(@FieldType(Solve, "sequences"));
    const Lengths = std.meta.Child(@FieldType(Solve, "lengths"));
    const Indexes = std.meta.Child(@FieldType(Solve, "indexes"));
    const KnownLengths = std.meta.Child(@FieldType(Lengths, "known"));

    pub const ProjectionFrame = struct {
        sequences: Sequences,
        lengths: Lengths,
        indexes: Indexes,
        known: KnownLengths,
        length_types: std.meta.Child(@FieldType(Lengths, "types")),
        sequence_view: std.meta.Child(@FieldType(Indexes, "graph")),
        pub fn bindSequences(self: *ProjectionFrame, graph: *Graph) void {
            const rows = graph.pending.sequences.slice();

            self.sequence_view = Target.borrow(@TypeOf(self.sequence_view), graph);

            self.sequences = .{
                .spans = .Sequence,
                .graph = &self.sequence_view,
                .parents = graph.parents(),
                .values = @ptrCast(rows.items(.value)),
                .elements = @ptrCast(rows.items(.elements)),
            };
        }
        pub fn bindLengths(self: *ProjectionFrame, graph: *Graph) void {
            const rows = graph.pending.lengths.slice();
            const nodes = graph.nodes.slice();
            const types = &graph.types.items;
            const kinds: []const Nodes.Kind = nodes.items(.kind);

            self.known = graph.pending.known_types.borrow(KnownLengths);

            self.length_types = .{
                .kinds = types.kinds.items,
                .first = types.first.items,
                .second = types.second.items,
                .field_names = types.field_names.items,
                .field_types = types.field_types.items,
            };

            self.lengths = .{
                .kinds = zx.columns.slice(@FieldType(Lengths, "kinds"), kinds),
                .arguments = nodes.items(.argument),
                .allowed = nodes.items(.allowed),
                .types = &self.length_types,
                .parents = graph.parents(),
                .known = &self.known,
                .targets = @ptrCast(rows.items(.target)),
                .values = @ptrCast(rows.items(.value)),
                .spans = .Length,
            };
        }
        pub fn bindIndexes(self: *ProjectionFrame, graph: *Graph) void {
            const rows = graph.pending.indexes.slice();

            self.known = graph.pending.known_types.borrow(KnownLengths);
            self.sequence_view = Target.borrow(@TypeOf(self.sequence_view), graph);

            self.indexes = .{
                .graph = &self.sequence_view,
                .parents = graph.parents(),
                .known = &self.known,
                .targets = @ptrCast(rows.items(.target)),
                .values = @ptrCast(rows.items(.value)),
                .spans = .Index,
                .index_spans = .IndexPosition,
                .resolved = rows.items(.resolved),
                .positions = rows.items(.position),
            };
        }
    };
};

pub const Resolution = struct {
    const Nodes = @import("../nodes.zig");
    const frontend = @import("frontend");
    const Writer = frontend.type_publication_view;
    const Scratch = ScopedBuffer(512);
    const Validation = std.meta.Child(@FieldType(Input, "validation"));
    const Session = std.meta.Child(@FieldType(Validation, "resolver"));
    const View = std.meta.Child(@FieldType(Session, "graph"));
    const Tables = std.meta.Child(@FieldType(Session, "tables"));
    const Table = std.meta.Child(@FieldType(Tables, "base"));
    const empty_table = zx.ir.TypeTable.borrow(Table, .{});

    pub const Cursor = struct {
        graph: *Graph = undefined,
        rows: Nodes.Storage.Slice = undefined,
        scope: *zx.memory.ArenaScope = undefined,
        scratch: Scratch = .{},
        graph_view: View = undefined,
        view: Session = undefined,
        tables: Tables = undefined,
        base: Table = undefined,
        payload: std.meta.Child(@FieldType(Session, "payload")) = undefined,
        pub fn bind(self: *Cursor, graph: *Graph, scope: *zx.memory.ArenaScope) void {
            const rows = graph.nodes.slice();
            const kinds: []const Nodes.Kind = rows.items(.kind);
            self.graph = graph;
            self.rows = rows;
            self.scope = scope;

            comptime std.debug.assert(@sizeOf(Nodes.Kind) == @sizeOf(u8));

            self.graph_view = .{
                .kinds = zx.columns.slice(@FieldType(View, "kinds"), kinds),
                .arguments = rows.items(.argument),
                .members = rows.items(.members),
                .allowed = rows.items(.allowed),
                .fallback = rows.items(.fallback),
            };

            self.tables = .{ .base = &self.base, .delta = &empty_table };

            self.view = .{
                .graph = &self.graph_view,
                .parents = graph.parents(),
                .tables = &self.tables,
                .payload = &self.payload,
            };
        }
        pub fn close(self: *Cursor) void {
            if (self.scratch.previous != null) self.scratch.close(self.scope);
        }
    };
    pub fn commit(frame: *Cursor, effect: anytype) zx.Error!void {
        switch (effect.resolve_step) {
            .Record => recordType(frame, effect.node.?, effect.type_id.?),
            .Reject => return reportFailure(frame, effect.node.?, effect.code.?, effect.message.?),
            .Prepare => prepareConstruction(frame, effect.node.?, effect.object.?),
            .RejectType => return frontend.reportTypeConstruction(&frame.graph.types, .{ .start = 0, .end = 0 }, effect.code.?, effect.message.?),
            .Publish => try publishType(frame, effect),
            .Finish => frame.close(),
        }
    }

    fn recordType(frame: *Cursor, node: u32, type_id: u32) void {
        const graph = frame.graph;

        frame.rows.items(.argument)[node] = type_id;
        frame.rows.items(.kind)[node] = .Known;

        graph.object_revision += 1;
    }
    fn reportFailure(frame: *Cursor, node: u32, code: []const u8, message: []const u8) zx.Error!void {
        const tag = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), code) orelse unreachable;

        return frame.graph.reporter.fail(tag, frame.rows.items(.span)[node], message);
    }
    fn prepareConstruction(frame: *Cursor, node: u32, object: bool) void {
        const names = if (object) Graph.Fields.viewFromValues(@ptrCast(frame.rows.items(.members)[node])).names() else &.{};

        frame.base = zx.ir.TypeTable.borrow(Table, frame.graph.types.items.view());
        frame.payload = .{ .names = names };
        _ = frame.scratch.open(frame.scope, frame.graph.scratch);
    }
    fn publishType(frame: *Cursor, effect: anytype) std.mem.Allocator.Error!void {
        const graph = frame.graph;

        const delta: zx.ir.TypeTable = .{
            .kinds = &.{effect.kind.?},
            .first = &.{effect.first.?},
            .second = &.{effect.second.?},
            .labels = &.{effect.label.?},
            .children = effect.children.?,
            .field_types = effect.field_types.?,
            .field_names = effect.field_names.?,
            .names = effect.names.?,
        };

        const empty = .{
            .ids = @as([]const u32, &.{}),
            .kinds = @as([]const u8, &.{}),
            .owners = @as([]const []const u8, &.{}),
            .members = @as([]const []const u8, &.{}),
        };

        var writer: Writer = undefined;

        writer.init(.{
            .allocator = graph.types.allocator,
            .payload = graph.types.allocator,
            .types = &graph.types.items,
            .origins = null,
            .text_mode = .Borrow,
        });

        var pending = try writer.prepare(frame.scope.active, delta, empty);

        pending.publish();
    }
};
