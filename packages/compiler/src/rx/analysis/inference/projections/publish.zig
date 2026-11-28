const std = @import("std");
const zx = @import("zx");
const Graph = @import("../types.zig");
const Access = @import("../fields/host.zig");
const Index = @import("../index.zig").Projection;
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
const Target = @import("../sequences/target.zig");
const Solve = @import("../../project/workflow/solve/abi.zig").Solve;
const Sequences = std.meta.Child(@FieldType(Solve, "sequences"));
const Lengths = std.meta.Child(@FieldType(Solve, "lengths"));
const Indexes = std.meta.Child(@FieldType(Solve, "indexes"));
const Known = std.meta.Child(@FieldType(Lengths, "known"));

pub const Frame = struct {
    sequences: Sequences,
    lengths: Lengths,
    indexes: Indexes,
    known: Known,
    length_types: std.meta.Child(@FieldType(Lengths, "types")),
    sequence_view: std.meta.Child(@FieldType(Indexes, "graph")),
    pub fn bindSequences(self: *Frame, graph: *Graph) void {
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
    pub fn bindLengths(self: *Frame, graph: *Graph) void {
        const rows = graph.pending.lengths.slice();
        const nodes = graph.nodes.slice();
        const types = &graph.types.items;
        const kinds: []const Nodes.Kind = nodes.items(.kind);

        self.known = graph.pending.known_types.borrow(Known);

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

    pub fn bindIndexes(self: *Frame, graph: *Graph) void {
        const rows = graph.pending.indexes.slice();

        self.known = graph.pending.known_types.borrow(Known);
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
