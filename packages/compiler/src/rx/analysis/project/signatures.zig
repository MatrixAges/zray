const std = @import("std");
const zx = @import("zx");
const Module = @import("../module.zig");
const Graph = @import("../inference/types.zig");
const Ports = @import("constraints.zig").Ports;

pub const Signature = struct {
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
    bindings: Module.Bindings,
    tasks: []const zx.ir.TypeId,
};

pub const Table = struct {
    inputs: []const u32 = &.{},
    outputs: []const u32 = &.{},
    binding_ends: []const u64 = &.{},
    task_ends: []const u64 = &.{},
    names: []const []const u8 = &.{},
    binding_types: []const u32 = &.{},
    task_types: []const u32 = &.{},
    pub fn at(self: *const Table, row: usize) Signature {
        const first: usize = if (row == 0) 0 else @intCast(self.binding_ends[row - 1]);
        const end: usize = @intCast(self.binding_ends[row]);
        const task_first: usize = if (row == 0) 0 else @intCast(self.task_ends[row - 1]);
        const task_end: usize = @intCast(self.task_ends[row]);

        return .{
            .input_type = @fromBackingInt(self.inputs[row]),
            .output_type = @fromBackingInt(self.outputs[row]),
            .bindings = .{ .names = self.names[first..end], .types = @ptrCast(self.binding_types[first..end]) },
            .tasks = @ptrCast(self.task_types[task_first..task_end]),
        };
    }
};

pub fn borrow(ports: Ports, requests: Requests) Table {
    if (ports.len == 0) return .{};

    const bindings = requests.bindings.slice();

    return .{
        .inputs = @ptrCast(ports.items(.input)),
        .outputs = @ptrCast(ports.items(.output)),
        .binding_ends = ports.items(.binding_end),
        .task_ends = ports.items(.task_end),
        .names = bindings.items(.name),
        .binding_types = @ptrCast(bindings.items(.value)),
        .task_types = requests.tasks.items,
    };
}

pub fn resolveSeed(graph: *Graph, ports: Ports, requests: Requests) zx.Error!Table {
    if (ports.len == 0) return .{};

    const inputs: []u32 = @ptrCast(ports.items(.input));
    const outputs: []u32 = @ptrCast(ports.items(.output));
    const binding_ends = ports.items(.binding_end);
    const task_ends = ports.items(.task_end);
    const bindings = requests.bindings.slice();
    const binding_types: []u32 = @ptrCast(bindings.items(.value));
    const task_types = requests.tasks.items;
    const resolveNode = @import("../inference/resolve/seed.zig").resolve;
    var binding_start: usize = 0;
    var task_start: usize = 0;

    for (inputs, outputs, binding_ends, task_ends) |*input, *output, raw_binding_end, raw_task_end| {
        const binding_end: usize = @intCast(raw_binding_end);
        const task_end: usize = @intCast(raw_task_end);

        for (binding_types[binding_start..binding_end]) |*binding| binding.* = @backingInt(try resolveNode(graph, @fromBackingInt(binding.*), 0));
        for (task_types[task_start..task_end]) |*task| task.* = binding_types[binding_start + task.*];

        input.* = @backingInt(try resolveNode(graph, @fromBackingInt(input.*), 0));
        output.* = @backingInt(try resolveNode(graph, @fromBackingInt(output.*), 0));
        binding_start = binding_end;
        task_start = task_end;
    }

    return borrow(ports, requests);
}

const Kind = @import("../inference/nodes.zig").Kind;
const Input = @import("workflow/solve/host.zig").SignaturesInput;
const Columns = std.meta.Child(@FieldType(Input, "columns"));
const Nodes = std.meta.Child(@FieldType(Columns, "nodes"));

pub const Frame = struct {
    table: Table = .{},
    input: Input = undefined,
    columns: Columns = undefined,
    nodes: Nodes = undefined,
    ports: std.meta.Child(@FieldType(Columns, "ports")) = undefined,
    pub fn bind(self: *Frame, graph: *const Graph, table: Table, resolver: @FieldType(Input, "resolver")) void {
        const rows = graph.nodes.slice();
        const kinds: []const Kind = rows.items(.kind);
        self.table = table;

        self.nodes = .{
            .parents = graph.parents(),
            .kinds = zx.columns.slice(@FieldType(Nodes, "kinds"), kinds),
            .arguments = rows.items(.argument),
        };

        self.ports = .{
            .inputs = table.inputs,
            .outputs = table.outputs,
            .binding_ends = table.binding_ends,
            .task_ends = table.task_ends,
            .binding_values = table.binding_types,
            .task_offsets = table.task_types,
        };

        self.columns = .{ .nodes = &self.nodes, .ports = &self.ports };
        self.input = .{ .resolver = resolver, .columns = &self.columns };
    }
};

pub const Requests = struct {
    const Binding = struct { name: []const u8, value: Graph.Id };

    bindings: std.MultiArrayList(Binding) = .empty,
    tasks: std.ArrayList(u32) = .empty,
    /// Task ids follow declaration order. Nested tasks publish their bindings in completion order.
    pub fn recordTask(self: *@This(), allocator: std.mem.Allocator, first: usize, id: usize, binding: usize) std.mem.Allocator.Error!void {
        const row = std.math.add(usize, first, id) catch return error.OutOfMemory;
        const position = std.math.cast(u32, binding) orelse return error.OutOfMemory;

        if (row >= self.tasks.items.len) {
            const end = std.math.add(usize, row, 1) catch return error.OutOfMemory;

            try self.tasks.resize(allocator, end);
        }

        self.tasks.items[row] = position;
    }
};
