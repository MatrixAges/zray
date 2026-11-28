const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const Graph = @import("types.zig");
const Expression = @import("expression.zig");
const seed = @import("index/seed.zig");

pub const Projection = struct { target: Graph.Id, value: Graph.Id, position: ?u64, span: zx.Span, index_span: zx.Span, resolved: bool = false };

pub fn infer(self: *Expression, item: anytype, span: zx.Span) zx.Error!Graph.Id {
    const target = try self.infer(item.target, null);

    _ = try self.infer(item.index, try self.graph.scalar(.u64, span));

    const value = try self.graph.add(.unknown, span);

    const projection = Projection{
        .target = target,
        .value = value,
        .position = try literalIndex(self, item.index),
        .span = span,
        .index_span = self.sourceSpan(item.index.span),
    };

    if (comptime @import("rx_options").generated_graph) {
        try register(self.graph, projection);
    } else if (!try seed.propagate(self.graph, projection)) {
        try self.graph.pending.indexes.append(self.graph.pending.allocator, projection);
    }

    return value;
}

fn literalIndex(self: *Expression, source: anytype) zx.Error!?u64 {
    return switch (syntax.value(source)) {
        .number => |number| try @import("frontend").parseInteger(self.graph.allocator, number),
        else => null,
    };
}

const Target = @import("sequences/target.zig");
const errors = @import("../project/workflow/errors.zig");
const rule = @import("generated_rx_resolve_index");
const Input = std.meta.Child(rule.Input);
const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const Effect = std.meta.Child(Store);
const Execution = @import("../project/workflow/execute.zig");
const Publication = @import("projections/publish.zig");

fn register(graph: *Graph, pending: Projection) zx.Error!void {
    const view = Target.borrow(std.meta.Child(@FieldType(Input, "graph")), graph);

    const site = std.meta.Child(@FieldType(Input, "site")){
        .spans = .Index,
        .row = 0,
    };

    const input: Input = .{
        .site = &site,
        .index_spans = .IndexPosition,
        .graph = &view,
        .target = @backingInt(pending.target),
        .root = @backingInt(graph.root(pending.target)),
        .value = @backingInt(pending.value),
        .position = pending.position,
    };

    const Host = struct {
        graph: *Graph,
        index: *const Projection,
        reply: *Effect,
        store_0: *Store,
        pub fn commit(host: *@This(), changes: rule.zx_pending) zx.Error!void {
            const effect = changes.store_0 orelse return;

            try Publication.commit(host.graph, host.index, effect, host.reply);
        }
    };

    var reply = Execution.snapshot(Effect, .{ .projection_step = .Merge, .id = 0 });
    var store: Store = &reply;
    var host: Host = .{ .graph = graph, .index = &pending, .reply = &reply, .store_0 = &store };
    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, graph.scratch);
    _ = rule.executeIn(scratch.allocator(), &input, &host) catch |err| return errors.errorSet(err);
}
