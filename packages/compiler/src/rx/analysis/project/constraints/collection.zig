const std = @import("std");
const zx = @import("zx");
const Graph = @import("../../inference/types.zig");
const Expression = @import("../../inference/expression.zig");
const SourceMap = @import("../../module.zig").SourceMap;
const Prepared = @import("../prepare.zig");
const Inputs = @import("../prepare.zig").CallInputs;
const Requests = @import("../signatures.zig").Requests;
const Constraints = @import("../constraints.zig");
const Self = @This();

graph: *Graph,
modules: []const Prepared.Module,
source_map: SourceMap,
states: Constraints.Ports,
arguments: *const Inputs,
requests: *Requests,
scope: zx.Arena,
expression: Expression = undefined,

walker: Constraints.Walker = undefined,
pub fn open(self: *Self, row: usize) bool {
    self.scope.reset(std.heap.page_size_min);

    const module = &self.modules[row];
    const location = module.source.node.location;

    self.expression = .{
        .graph = self.graph,
        .scope = self.scope.allocator(),
        .aliases = module.value_imports,
        .input = self.states.items(.input)[row],
        .attribute = .{ .name = "", .value = "", .location = location, .value_location = location },
        .span_offset = self.source_map.base(row),
    };

    self.walker = .{
        .expression = &self.expression,
        .module = module,
        .states = self.states,
        .output = self.states.items(.output)[row],
        .arguments = self.arguments.module(row),
        .requests = self.requests,
        .binding_first = self.requests.bindings.len,
        .task_first = self.requests.tasks.items.len,
    };

    return module.deferred_shortcut;
}

pub fn seed(self: *Self) zx.Error!void {
    const fixed = self.states.items(.input_fixed);
    const binding_ends = self.states.items(.binding_end);
    const task_ends = self.states.items(.task_end);
    var unused: usize = 0;

    for (0..self.modules.len) |row| {
        if (self.open(row)) {
            try self.walker.forwardShortcut();

            fixed[row] = true;
        } else {
            try self.walker.inferBody();
            if (!self.walker.returned) try self.defaultType(self.walker.output, @import("frontend").types.scalarId(.void));

            fixed[row] = fixed[row] or self.expression.input_used;
        }

        unused += @intFromBool(!fixed[row]);
        binding_ends[row] = self.requests.bindings.len;
        task_ends[row] = self.requests.tasks.items.len;
    }

    self.scope.reset(0);

    if (unused != 0) try self.defaultInputs(fixed);
}

pub fn defaultType(self: *Self, input: Graph.Id, type_id: zx.ir.TypeId) zx.Error!void {
    const span = self.graph.nodes.items(.span)[@backingInt(input)];

    try self.graph.unify(input, try self.graph.known(type_id, span), span);
}

fn defaultInputs(self: *Self, fixed: []const bool) zx.Error!void {
    const graph = self.graph;
    const edges = graph.pending.assignments.slice();
    const inputs = self.states.items(.input);
    const void_type = @import("frontend").types.scalarId(.void);

    for (inputs, fixed) |input, skip| {
        if (skip) continue;

        const root = graph.root(input);

        const referenced = for (edges.items(.value), edges.items(.expected)) |value, expected| {
            if (graph.root(value) == root or graph.root(expected) == root) break true;
        } else false;

        if (!referenced) try self.defaultType(input, void_type);
    }
}

pub const Execution = struct {
    const Input = @import("../workflow/solve/host.zig").CollectionInput;
    const Columns = std.meta.Child(@FieldType(Input, "default_columns"));

    pub const Frame = struct {
        state: *Self = undefined,
        input: Input = undefined,
        edges: std.meta.Child(@FieldType(Columns, "edges")) = undefined,
        known: std.meta.Child(@FieldType(Input, "default_known")) = undefined,
        columns: Columns = undefined,
        pub fn bind(self: *Frame, state: *Self) void {
            self.state = state;

            self.input = .{
                .modules = state.modules.len,
                .default_columns = &self.columns,
                .default_known = &self.known,
            };
        }
        pub fn commit(frame: *Frame, effect: anytype, reply: anytype) zx.Error!void {
            const state = frame.state;

            switch (effect.collection_step) {
                .Open => {
                    const index: usize = @intCast(effect.row.?);
                    reply.shortcut = state.open(index);
                    reply.input_fixed = state.states.items(.input_fixed)[index];
                },
                .Release => state.scope.reset(0),
                .Forward => {
                    try state.walker.forwardShortcut();

                    frame.summarize(reply);
                },
                .Infer => {
                    try state.walker.inferBody();

                    frame.summarize(reply);
                },
                .DefaultOutput => try state.defaultType(state.walker.output, @fromBackingInt(effect.default_type.?)),
                .PublishPort => {
                    const index: usize = @intCast(effect.row.?);

                    state.states.items(.input_fixed)[index] = effect.fixed.?;
                    state.states.items(.binding_end)[index] = effect.binding_end.?;
                    state.states.items(.task_end)[index] = effect.task_end.?;
                },
                .OpenDefaults => reply.parents = frame.openDefaults(),
                .DefaultInput => {
                    try state.defaultType(@fromBackingInt(effect.input.?), @fromBackingInt(effect.default_type.?));

                    reply.parents = state.graph.parents();
                },
            }
        }
        fn summarize(frame: *Frame, reply: anytype) void {
            const state = frame.state;
            reply.returned = state.walker.returned;
            reply.used = state.expression.input_used;
            reply.bindings = state.requests.bindings.len;
            reply.tasks = state.requests.tasks.items.len;
        }
        fn openDefaults(frame: *Frame) []const u32 {
            const state = frame.state;
            const graph = state.graph;
            const edges = graph.pending.assignments.slice();

            frame.edges = .{
                .left = @ptrCast(edges.items(.value)),
                .right = @ptrCast(edges.items(.expected)),
            };

            frame.known = graph.pending.known_types.borrow(@TypeOf(frame.known));

            frame.columns = .{
                .inputs = @ptrCast(state.states.items(.input)),
                .fixed = state.states.items(.input_fixed),
                .edges = &frame.edges,
            };

            return graph.parents();
        }
    };
};
