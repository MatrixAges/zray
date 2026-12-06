const std = @import("std");
const rx = @import("rx");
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

const Kind = @import("../inference/nodes.zig").Kind;
const Input = @import("constraints.zig").Solver.SignaturesInput;
const ColumnsField = @FieldType(Input, "columns");
const Columns = zx.facade.DerefOne(ColumnsField);
const NodesField = @FieldType(Columns, "nodes");
const Nodes = zx.facade.DerefOne(NodesField);
const PortsField = @FieldType(Columns, "ports");

pub const Frame = struct {
    table: Table = .{},
    input: Input = undefined,
    columns: Columns = undefined,
    nodes: Nodes = undefined,
    ports: zx.facade.DerefOne(PortsField) = undefined,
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

        self.columns = .{ .nodes = rx.ptrOrVal(NodesField, &self.nodes), .ports = rx.ptrOrVal(PortsField, &self.ports) };
        self.input = .{ .resolver = resolver, .columns = rx.ptrOrVal(ColumnsField, &self.columns) };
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

    graph: SourceGraph,
    modules: []const SignatureModule,
    indices: []const i64,
    forwards: []const u64,
    pub fn init(allocator: std.mem.Allocator, graph: SourceGraph, modules: []const SignatureModule, paths: *const Index) std.mem.Allocator.Error!Self {
        if (modules.len != 0) {
            const indexed = try publishIndex(allocator, modules, paths, graph.sources);

            return .{ .graph = graph, .modules = modules, .indices = @ptrCast(indexed.indices), .forwards = indexed.forwards };
        }

        const indices = try allocator.alloc(i64, graph.sources.zx_count);

        @memset(indices, 0);

        return .{ .graph = graph, .modules = modules, .indices = indices, .forwards = &.{} };
    }

    const publish_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxPublishSignatureIndex", "rx_publish_signature_index");

    fn publishIndex(allocator: std.mem.Allocator, modules: []const SignatureModule, paths: *const Index, sources: Sources) std.mem.Allocator.Error!publish_rule.ValueOutput {
        const memory = @import("zx").memory;
        const Request = publish_rule.ValueInput;
        const ModulesField = @FieldType(Request, "modules");
        const ForwardingField = @FieldType(Request, "forwarding");
        const Forwarding = zx.facade.DerefOne(ForwardingField);
        const SourcesField = @FieldType(Forwarding, "sources");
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

        const Modules = zx.facade.DerefOne(ModulesField);

        const input_rows: Modules = .{
            .count = modules.len,
            .sources = words[source..],
            .word_stride = @divExact(@sizeOf(SignatureModule), word),
            .byte_stride = @sizeOf(SignatureModule),
            .store = bytes[store..],
            .deferred = bytes[deferred..],
            .paths = zx.columns.pointer(@FieldType(Modules, "paths"), &deferred_paths),
        };

        const sources_val: zx.facade.DerefOne(SourcesField) = .{ .zx_count = sources.zx_count, .rx_end = sources.rx_end };
        const BucketsField = @FieldType(Forwarding, "buckets");
        const buckets_val: zx.facade.DerefOne(BucketsField) = .{ .values = paths.buckets };

        const forwarding_val: Forwarding = .{
            .keys = paths.keys,
            .buckets = rx.ptrOrVal(BucketsField, &buckets_val),
            .capacity = paths.buckets.len,
            .sources = rx.ptrOrVal(SourcesField, &sources_val),
        };

        const input: Request = .{
            .modules = rx.ptrOrVal(ModulesField, &input_rows),
            .source_count = sources.zx_count,
            .forwarding = rx.ptrOrVal(ForwardingField, &forwarding_val),
        };

        return publish_rule.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    /// Source signatures use one-based indices; a negative index identifies a Store setter.
    pub fn indexAt(indices: []const i64, target: usize) ?usize {
        if (target >= indices.len) return null;

        const index = @abs(indices[target]);

        return if (index != 0) @intCast(index - 1) else null;
    }
};
