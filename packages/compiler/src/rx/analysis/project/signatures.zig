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

pub const SignatureIndex = struct {
    const frontend = @import("frontend");
    const SourceGraph = @import("source_graph/model.zig").Graph;
    const Sources = @import("source_graph/model.zig").Sources;
    const SignatureModule = frontend.project.signature_project.Module;
    const Index = frontend.project.source_index.Map;
    const Self = @This();
    const generated = @import("rx_options").generated_graph;
    const bulk_index = generated and @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64) and @hasField(Index, "keys");

    graph: SourceGraph,
    modules: []const SignatureModule,
    indices: []const i64,
    forwards: []const u64,
    pub fn init(allocator: std.mem.Allocator, graph: SourceGraph, modules: []const SignatureModule, paths: *const Index) std.mem.Allocator.Error!Self {
        if (comptime bulk_index) {
            if (modules.len != 0) {
                const indexed = try publishIndex(allocator, modules, paths, graph.sources);

                return .{ .graph = graph, .modules = modules, .indices = @ptrCast(indexed.indices), .forwards = indexed.forwards };
            }
        }

        const indices = try allocator.alloc(i64, graph.sources.zx_count);

        @memset(indices, 0);

        const forwards = try publishSeed(allocator, graph.sources, modules, indices, paths);

        return .{ .graph = graph, .modules = modules, .indices = indices, .forwards = forwards };
    }

    const publish_rule = @import("generated_rx_publish_signature_index");

    fn publishIndex(allocator: std.mem.Allocator, modules: []const SignatureModule, paths: *const Index, sources: Sources) std.mem.Allocator.Error!@typeInfo(@TypeOf(publish_rule.executeIn(undefined, undefined))).error_union.payload {
        const memory = @import("zx").memory;
        const Request = std.meta.Child(publish_rule.Input);
        const SignatureRow = @FieldType(SignatureModule, "signature");
        const base = @offsetOf(SignatureModule, "signature");
        const word = @sizeOf(u64);
        const bytes = std.mem.sliceAsBytes(modules);
        const words = std.mem.bytesAsSlice(u64, bytes);
        const store = base + @offsetOf(SignatureRow, "has_store");
        const deferred = base + @offsetOf(SignatureRow, "has_deferred_source");
        const source = @divExact(@offsetOf(SignatureModule, "source_row"), word);
        const path_offset = base + @offsetOf(SignatureRow, "deferred_source");

        comptime {
            if (@sizeOf(@FieldType(SignatureModule, "source_row")) != word or @alignOf(SignatureModule) < @alignOf(u64) or
                @sizeOf(@FieldType(SignatureRow, "has_store")) != @sizeOf(u8) or
                @sizeOf(@FieldType(SignatureRow, "has_deferred_source")) != @sizeOf(u8) or
                @FieldType(SignatureRow, "deferred_source") != []const u8)
            {
                @compileError("Incompatible layout for borrowing source signature rows");
            }
        }

        const deferred_paths: memory.TextColumn = .{
            .bytes = bytes,
            .count = modules.len,
            .stride = @sizeOf(SignatureModule),
            .offset = path_offset,
        };

        const input_rows: std.meta.Child(@FieldType(Request, "modules")) = .{
            .count = modules.len,
            .sources = words[source..],
            .word_stride = @divExact(@sizeOf(SignatureModule), word),
            .byte_stride = @sizeOf(SignatureModule),
            .store = bytes[store..],
            .deferred = bytes[deferred..],
            .paths = @ptrCast(&deferred_paths),
        };

        const input: Request = .{
            .modules = &input_rows,
            .source_count = sources.zx_count,
            .forwarding = &.{
                .keys = paths.keys,
                .buckets = @ptrCast(&paths.buckets),
                .capacity = paths.buckets.len,
                .sources = &.{ .zx_count = sources.zx_count, .rx_end = sources.rx_end },
            },
        };

        return publish_rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    fn publishSeed(allocator: std.mem.Allocator, sources: Sources, modules: []const SignatureModule, indices: []i64, paths: *const Index) std.mem.Allocator.Error![]const u64 {
        var forwards: []u64 = &.{};

        for (modules, 0..) |module, index| {
            const source = module.source_row;

            if (indices[source] != 0) continue;

            const number: i64 = @intCast(index + 1);

            indices[source] = if (module.signature.has_store) -number else number;

            if (module.signature.has_deferred_source) {
                if (forwards.len == 0) {
                    forwards = try allocator.alloc(u64, modules.len);

                    @memset(forwards, 0);
                }

                forwards[index] = forwardSeed(paths, module.signature.deferred_source, sources);
            }
        }

        return forwards;
    }
    fn forwardSeed(paths: *const Index, path: []const u8, sources: Sources) u64 {
        const target = sources.at(paths.get(path) orelse return std.math.maxInt(u64));

        return if (target == .rx) @as(u64, target.rx) + 1 else std.math.maxInt(u64);
    }
    /// Source signatures use one-based indices; a negative index identifies a Store setter.
    pub fn indexAt(indices: []const i64, target: usize) ?usize {
        if (target >= indices.len) return null;

        const index = @abs(indices[target]);

        return if (index != 0) @intCast(index - 1) else null;
    }
};
