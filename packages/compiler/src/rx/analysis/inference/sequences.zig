const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const Graph = @import("types.zig");
const Expression = @import("expression.zig");

pub const Sequence = struct { value: Graph.Id, elements: []const Graph.Id, spans: []const zx.Span, span: zx.Span };

const Elements = std.MultiArrayList(struct { element: Graph.Id, span: zx.Span });

pub fn infer(self: *Expression, items: anytype, expected: ?Graph.Id, span: zx.Span) zx.Error!Graph.Id {
    const value = try self.graph.add(.sequence, span);

    if (expected) |target| try self.graph.expect(value, target, span);

    const rows = try inferElements(self, items);

    try self.graph.pending.sequences.append(self.graph.pending.allocator, .{
        .value = value,
        .elements = rows.items(.element),
        .spans = rows.items(.span),
        .span = span,
    });

    return value;
}

fn inferElements(self: *Expression, items: anytype) zx.Error!Elements.Slice {
    var storage: Elements = .empty;

    try storage.setCapacity(self.graph.pending.allocator, items.len);

    storage.len = items.len;

    const rows = storage.slice();
    const elements = rows.items(.element);
    const spans = rows.items(.span);

    for (elements, 0..) |*element, index| {
        const item = syntax.item(items, index);

        spans[index] = self.sourceSpan(item.span);
        element.* = try self.infer(item, null);
    }

    return rows;
}

fn expectList(graph: *Graph, sequence: Sequence, child: u32, declared: bool) zx.Error!void {
    if (sequence.elements.len == 0) return;

    const member = try Target.child(graph, child, declared, sequence.spans[0]);

    for (sequence.elements, sequence.spans) |element, span| try graph.expect(element, member, span);
}

fn lengthMismatch(graph: *const Graph, span: zx.Span) zx.Error {
    return graph.reporter.fail(.type_mismatch, span, "tuple element count does not match the required type");
}

fn invalidSequence(graph: *const Graph, span: zx.Span) zx.Error {
    return graph.reporter.fail(.type_mismatch, span, "a sequence requires a list or tuple type");
}

pub const Target = struct {
    const Kind = @import("nodes.zig").Kind;

    pub fn borrow(comptime View: type, graph: *const Graph) View {
        const rows = graph.nodes.slice();
        const kinds: []const Kind = rows.items(.kind);
        const types = &graph.types.items;

        return .{
            .parents = graph.parents(),
            .kinds = zx.columns.slice(@FieldType(View, "kinds"), kinds),
            .arguments = rows.items(.argument),
            .members = rows.items(.members),
            .type_kinds = types.kinds.items,
            .type_first = types.first.items,
            .type_second = types.second.items,
            .type_children = types.children.items,
        };
    }

    pub fn child(graph: *Graph, value: u32, declared: bool, span: zx.Span) zx.Error!Graph.Id {
        return if (declared) graph.known(@fromBackingInt(value), span) else @fromBackingInt(value);
    }
};

pub const Index = struct { target: Graph.Id, value: Graph.Id, position: ?u64, span: zx.Span, index_span: zx.Span, resolved: bool = false };

pub fn inferIndex(self: *Expression, item: anytype, span: zx.Span) zx.Error!Graph.Id {
    const target = try self.infer(item.target, null);

    _ = try self.infer(item.index, try self.graph.scalar(.u64, span));

    const value = try self.graph.add(.unknown, span);

    const projection = Index{
        .target = target,
        .value = value,
        .position = try literalIndex(self, item.index),
        .span = span,
        .index_span = self.sourceSpan(item.index.span),
    };

    {
        try register(self.graph, projection);
    }

    return value;
}

fn literalIndex(self: *Expression, source: anytype) zx.Error!?u64 {
    return switch (syntax.value(source)) {
        .number => |number| try @import("frontend").parseInteger(self.graph.allocator, number),
        else => null,
    };
}

const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxResolveIndex", "rx_resolve_index");
const Input = std.meta.Child(rule.Input);

fn register(graph: *Graph, pending: Index) zx.Error!void {
    const view = Target.borrow(std.meta.Child(@FieldType(Input, "graph")), graph);

    const input: Input = .{
        .graph = &view,
        .root = @backingInt(pending.target),
        .value = @backingInt(pending.value),
        .position = pending.position,
    };

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, graph.scratch);
    const outcome = rule.executeIn(scratch.allocator(), &input) catch |err| return @import("frontend").project.executionError(err);

    if (outcome.append) {
        try graph.pending.indexes.append(graph.pending.allocator, pending);

        return;
    }

    try Projection.applyIndex(graph, &pending, outcome);
}

pub const Projection = struct {
    const Access = Graph.FieldAccess;

    pub fn applyIndex(graph: *Graph, immediate: ?*const Index, outcome: anytype) zx.Error!void {
        const origin = span(graph, immediate, outcome.site);

        if (outcome.message) |message| return graph.reporter.fail(.type_mismatch, origin, message);

        const left: Graph.Id = if (outcome.declared)
            try graph.known(@fromBackingInt(outcome.left), origin)
        else
            @fromBackingInt(outcome.left);

        try graph.unify(left, @fromBackingInt(outcome.right), origin);
    }
    pub fn applyLength(graph: *Graph, outcome: anytype) zx.Error!void {
        const origin = span(graph, null, outcome.site);

        if (outcome.message) |message| return graph.reporter.fail(.type_mismatch, origin, message);

        const target: Graph.Id = @fromBackingInt(outcome.target);
        const value: Graph.Id = @fromBackingInt(outcome.value);

        if (outcome.node) |node| return graph.unify(@fromBackingInt(node), value, origin);

        switch (outcome.route) {
            .Open => {
                const id = try Access.open(graph, @fromBackingInt(outcome.root), Access.length_name, origin);

                return graph.unify(id, value, origin);
            },
            .RequireList => _ = try graph.payload(target, .list, origin),
            else => {},
        }

        const id = try graph.known(@fromBackingInt(outcome.plan_value), origin);

        try graph.unify(id, value, origin);
    }
    pub fn applySequence(graph: *Graph, outcome: anytype) zx.Error!void {
        if (outcome.diagnostic) |issue| return rejectDiagnostic(graph, issue);

        if (outcome.repeated) {
            const element_origin = graph.pending.sequences.items(.spans)[@intCast(outcome.row)][0];

            const repeated: Graph.Id = if (outcome.declared)
                try graph.known(@fromBackingInt(outcome.argument), element_origin)
            else
                @fromBackingInt(outcome.argument);

            return registerSequence(graph, outcome.row, .{ .repeated = repeated });
        }

        if (outcome.declared) return registerSequence(graph, outcome.row, .{ .declared = outcome.members });

        return registerSequence(graph, outcome.row, .{ .inferred = outcome.members });
    }
    pub fn defaultList(graph: *Graph, site_value: anytype) zx.Error!void {
        const origin = span(graph, null, site_value.site);

        _ = try graph.payload(@fromBackingInt(site_value.value), .list, origin);
    }
    pub fn defaultIndex(graph: *Graph, candidate: anytype) zx.Error!void {
        const origin = span(graph, null, candidate.site);
        const id = try graph.payload(@fromBackingInt(candidate.target), .list, origin);

        try graph.unify(id, @fromBackingInt(candidate.value), origin);
    }
    pub fn rejectDiagnostic(graph: *Graph, issue: anytype) zx.Error {
        const origin = span(graph, null, .{ .spans = issue.spans, .row = issue.row });

        return graph.reporter.fail(if (issue.unsupported) .unsupported else .type_mismatch, origin, issue.message);
    }
    fn registerSequence(graph: *Graph, row: u64, targets: Graph.AssignmentTargets) zx.Error!void {
        const sequence = graph.pending.sequences.get(@intCast(row));

        try graph.expectMany(sequence.elements, sequence.spans, targets);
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

    const Nodes = @import("nodes.zig");
    const Solve = @import("../project/constraints.zig").Solver.Solve;
    const Sequences = std.meta.Child(@FieldType(Solve, "sequences"));
    const Lengths = std.meta.Child(@FieldType(Solve, "lengths"));
    const IndexInput = std.meta.Child(@FieldType(Solve, "indexes"));
    const KnownLengths = std.meta.Child(@FieldType(Lengths, "known"));

    pub const ProjectionFrame = struct {
        sequences: Sequences,
        sequence_assignments: std.meta.Child(@FieldType(Sequences, "assignments")),
        lengths: Lengths,
        indexes: IndexInput,
        known: KnownLengths,
        length_types: std.meta.Child(@FieldType(Lengths, "types")),
        sequence_view: std.meta.Child(@FieldType(IndexInput, "graph")),
        pub fn bindSequences(self: *ProjectionFrame, graph: *Graph) void {
            const rows = graph.pending.sequences.slice();

            self.sequence_view = Target.borrow(@TypeOf(self.sequence_view), graph);

            self.sequence_assignments = .{
                .parents = graph.parents(),
                .keys = graph.pending.assignments.items(.key),
                .buckets = graph.pending.assignment_keys,
            };

            self.sequences = .{
                .known = &self.known,
                .assignments = &self.sequence_assignments,
                .spans = .Sequence,
                .graph = &self.sequence_view,
                .values = @ptrCast(rows.items(.value)),
                .elements = @ptrCast(rows.items(.elements)),
            };
        }
        pub fn bindLengths(self: *ProjectionFrame, graph: *Graph) void {
            const rows = graph.pending.lengths.slice();
            const nodes = graph.nodes.slice();
            const types = &graph.types.items;
            const kinds: []const Nodes.Kind = nodes.items(.kind);

            self.known = graph.knownView(KnownLengths);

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
        pub fn bindIndexes(self: *ProjectionFrame, graph: *Graph, active: []const u64) void {
            const rows = graph.pending.indexes.slice();

            self.known = graph.knownView(KnownLengths);
            self.sequence_view = Target.borrow(@TypeOf(self.sequence_view), graph);

            self.indexes = .{
                .graph = &self.sequence_view,
                .parents = graph.parents(),
                .known = &self.known,
                .targets = @ptrCast(rows.items(.target)),
                .values = @ptrCast(rows.items(.value)),
                .spans = .Index,
                .index_spans = .IndexPosition,
                .active = active,
                .positions = rows.items(.position),
            };
        }
    };
};
