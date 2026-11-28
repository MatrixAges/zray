const std = @import("std");
const zx = @import("zx");
const Conditions = @import("../../verification/root.zig").Conditions;
const scratch_buffer_size = 32 * 1024;
pub const validate = GraphView.validate;
pub const Circuit = GraphView.FlatCircuit;
pub const Result = Generated(ir.Module);
pub const CircuitResult = Generated(Circuit);

fn Generated(comptime Graph: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { module: Graph, diagnostic: zx.Diagnostic },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
}

pub fn generate(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Result {
    return generateGraph(ir.Module, allocator, program);
}

pub fn generateCircuit(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!CircuitResult {
    return generateGraph(Circuit, allocator, program);
}

fn generateGraph(comptime Graph: type, allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Generated(Graph) {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (try @import("frontend").validateIr(allocator, program)) |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } };

    var symbolic = std.heap.ArenaAllocator.init(allocator);

    defer symbolic.deinit();

    var buffer: [scratch_buffer_size]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, symbolic.allocator());
    const scratch = memory.allocator();
    var reporter: zx.Reporter = .{};
    var evaluation_scratch = zx.Arena.init(allocator);

    defer evaluation_scratch.deinit();

    var conditions = Conditions{ .allocator = scratch, .scratch = &evaluation_scratch, .program = program, .reporter = &reporter };

    const model = conditions.model(arena.allocator()) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic orelse diagnostic("unsupported hardware symbolic model") } };
    };

    const module = build(Graph, arena.allocator(), scratch, program, model) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = diagnostic("invalid or oversized typed hardware expression") } };
    };

    return .{ .arena = arena, .value = .{ .module = module } };
}

fn diagnostic(message: []const u8) zx.Diagnostic {
    return .{ .code = .unsupported, .span = .{ .start = 0, .end = 0 }, .message = message };
}

fn build(comptime Graph: type, allocator: std.mem.Allocator, scratch: std.mem.Allocator, program: zx.ir.Program, model: Conditions.Model) (std.mem.Allocator.Error || error{InvalidHardwareTerm})!Graph {
    const Value = @import("../../verification/execution/expression.zig").Value;
    const source = @import("generated_build_hardware_graph");
    const limits = @import("generated_hardware_limits").@"zx.constants";
    const node = GraphView.GraphNode;
    const Input = std.meta.Child(source.Input);
    const Table = std.meta.Child(@FieldType(Input, "types"));
    const program_types: *const zx.ir.TypeTable = &program.types;
    const types = zx.columns.borrow(Table, program_types);
    const rows = model.definitions;
    const origins = rows.items(.origin);
    const input_types = zx.memory.borrowReadColumn(zx.ir.TypeId, "type_id", model.inputs);
    const input_names = zx.memory.borrowTextColumn("symbol", model.inputs);
    const input_paths = zx.memory.borrowTextColumn("path", model.inputs);
    const definition_files = zx.memory.borrowTextColumn("file_name", origins);

    const input: Input = .{
        .types = &types,
        .inputs = model.inputs.len,
        .input_types = @ptrCast(&input_types),
        .input_names = @ptrCast(&input_names),
        .input_paths = @ptrCast(&input_paths),
        .definitions = rows.len,
        .rows = &.{
            .names = rows.items(.name),
            .expressions = rows.items(.expression),
            .widths = rows.items(.width),
            .files = @ptrCast(&definition_files),
        },
        .output_path = limits.output_path,
        .output_type = @backingInt(program.output_type),
        .output = std.mem.asBytes(&model.output.value),
        .value_layout = &Value.layout(std.meta.Child(@FieldType(Input, "value_layout"))),
        .safety = model.output.safe,
    };

    const graph = (source.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IndexOutOfBounds, error.IntegerOverflow, error.Overflow => return error.InvalidHardwareTerm,
        else => unreachable,
    }) orelse return error.InvalidHardwareTerm;

    const Node = if (Graph == Circuit) node.Row else ir.Node;
    const nodes = try allocator.alloc(Node, graph.nodes.len);
    var previous_file: []const u8 = &.{};
    var owned_file: []const u8 = &.{};

    for (graph.nodes, nodes) |row, *result| {
        const origin: ?ir.Origin = if (row.origin) |location| loc: {
            if (previous_file.ptr != location.file.ptr or previous_file.len != location.file.len) {
                owned_file = try allocator.dupe(u8, location.file);
                previous_file = location.file;
            }

            break :loc .{ .file_name = owned_file, .span = origins[@intCast(location.row)].span };
        } else null;

        const value = zx.columns.view(node.Node, row.node);

        result.* = if (Graph == Circuit) .{ .node = value, .origin = origin } else node.legacy(&value, origin);
    }

    return .{
        .nodes = nodes,
        .inputs = try ports(allocator, graph.inputs, false),
        .outputs = try ports(allocator, graph.outputs, true),
        .safe = @fromBackingInt(graph.safe),
    };
}

fn ports(allocator: std.mem.Allocator, rows: anytype, comptime copy_text: bool) std.mem.Allocator.Error![]const ir.Port {
    const result = try allocator.alloc(ir.Port, rows.len);

    for (rows, result) |row, *port| {
        port.* = .{
            .name = if (copy_text) try allocator.dupe(u8, row.name) else row.name,
            .path = if (copy_text) try allocator.dupe(u8, row.path) else row.path,
            .sort = .{ .width = row.width, .boolean = row.boolean },
            .signed = row.signed,
            .node = @fromBackingInt(row.node),
        };
    }

    return result;
}

pub const ir = struct {
    pub const Origin = struct { file_name: []const u8, span: zx.Span };
    pub const Id = enum(u32) { _ };

    pub const Sort = struct {
        width: u16,
        boolean: bool = false,
        pub fn equal(self: Sort, other: Sort) bool {
            return self.width == other.width and self.boolean == other.boolean;
        }
    };

    pub const Operator = @import("generated_hardware_binary_traits").Input;

    pub const Node = struct {
        sort: Sort,
        origin: ?Origin = null,
        value: union(enum) {
            input: usize,
            constant: u64,
            invert: Id,
            negate: Id,
            binary: struct { operator: Operator, left: Id, right: Id },
            select: struct { condition: Id, yes: Id, no: Id },
            extend: struct { operand: Id, signed: bool, extra: u16 },
        },
    };

    pub const Port = struct { name: []const u8, path: []const u8, sort: Sort, signed: bool, node: Id };
    pub const Module = struct { nodes: []const Node, inputs: []const Port, outputs: []const Port, safe: Id };
};

pub const GraphView = struct {
    const memory = @import("zx").memory;
    const validate_graph = @import("generated_validate_hardware_graph");
    pub const Scan = std.meta.Child(validate_graph.Input);
    const Graph = std.meta.Child(@FieldType(Scan, "graph"));
    const Ports = std.meta.Child(@FieldType(Graph, "inputs"));
    const Sorts = std.meta.Child(@FieldType(Graph, "sorts"));
    const NodeColumns = std.meta.Child(@FieldType(Scan, "nodes"));
    const node_fields = @typeInfo(NodeColumns).@"struct".field_names;
    const Self = @This();
    input_columns: PortColumns,
    output_columns: PortColumns,
    inputs: Ports,
    outputs: Ports,
    sorts: Sorts,
    graph: Graph,
    nodes: NodeColumns,
    node_columns: [node_fields.len]memory.ReadColumn,
    const PortColumns = struct {
        names: memory.TextColumn,
        widths: memory.ReadColumn,
        booleans: memory.ReadColumn,
        nodes: memory.ReadColumn,
        signed: memory.ReadColumn,
        fn init(rows: []const ir.Port) PortColumns {
            return .{
                .names = memory.borrowTextColumn("name", rows),
                .widths = memory.borrowNestedColumn(u16, &.{ "sort", "width" }, rows),
                .booleans = memory.borrowNestedColumn(bool, &.{ "sort", "boolean" }, rows),
                .nodes = memory.borrowReadColumn(ir.Id, "node", rows),
                .signed = memory.borrowReadColumn(bool, "signed", rows),
            };
        }
        fn view(self: *const PortColumns) Ports {
            return .{
                .count = self.names.count,
                .names = @ptrCast(&self.names),
                .widths = @ptrCast(&self.widths),
                .booleans = @ptrCast(&self.booleans),
                .nodes = @ptrCast(&self.nodes),
                .signed = @ptrCast(&self.signed),
            };
        }
    };
    /// Binds the borrowed column descriptors in place for this graph's synchronous consumers.
    pub fn init(self: *Self, allocator: std.mem.Allocator, module: anytype) std.mem.Allocator.Error!void {
        self.input_columns = .init(module.inputs);
        self.output_columns = .init(module.outputs);

        if (@TypeOf(module) == FlatCircuit) {
            self.bindNodes(module.nodes);
        } else {
            const rows = try allocator.alloc(GraphNode.Node, module.nodes.len);

            for (module.nodes, rows) |*legacy, *flat| flat.* = GraphNode.fromLegacy(legacy);

            self.bindNodes(@as([]const GraphNode.Node, rows));
        }

        self.inputs = self.input_columns.view();
        self.outputs = self.output_columns.view();
        self.sorts = .{ .widths = self.nodes.width, .booleans = self.nodes.boolean };
        self.graph = .{ .inputs = &self.inputs, .outputs = &self.outputs, .sorts = &self.sorts, .count = module.nodes.len, .safe = @backingInt(module.safe) };
    }
    fn bindNodes(self: *Self, rows: anytype) void {
        const nested = std.meta.Elem(@TypeOf(rows)) == GraphNode.Row;

        inline for (node_fields, 0..) |name, index| {
            const Member = @FieldType(GraphNode.Node, name);

            self.node_columns[index] = if (nested)
                memory.borrowNestedColumn(Member, &.{ "node", name }, rows)
            else
                memory.borrowReadColumn(Member, name, rows);

            @field(self.nodes, name) = @ptrCast(&self.node_columns[index]);
        }
    }
    pub fn scan(self: *const Self) Scan {
        return .{ .graph = &self.graph, .nodes = &self.nodes };
    }

    pub fn validate(module: ir.Module) bool {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

        defer scratch.deinit();

        const allocator = scratch.allocator();
        var view: Self = undefined;

        view.init(allocator, module) catch return false;

        return validate_graph.executeIn(allocator, &view.scan()) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => false,
            else => unreachable,
        };
    }
    pub const GraphNode = struct {
        const native = @import("output_execution_abi").layouts.@"zig:hardware_graph_host";
        pub const Node = native.Node;

        pub const Row = struct {
            node: Node,
            origin: ?ir.Origin,
        };
        pub fn fromLegacy(source: *const ir.Node) Node {
            var result: Node = .{
                .kind = undefined,
                .width = source.sort.width,
                .boolean = source.sort.boolean,
                .first = undefined,
                .second = 0,
                .third = 0,
                .operator = 0,
                .extra = 0,
                .signed = false,
            };

            switch (source.value) {
                .input => |value| {
                    result.kind = .Input;
                    result.first = value;
                },
                .constant => |value| {
                    result.kind = .Constant;
                    result.first = value;
                },
                .invert => |value| {
                    result.kind = .Invert;
                    result.first = @backingInt(value);
                },
                .negate => |value| {
                    result.kind = .Negate;
                    result.first = @backingInt(value);
                },
                .binary => |value| {
                    result.kind = .Binary;
                    result.first = @backingInt(value.left);
                    result.second = @backingInt(value.right);
                    result.operator = @intCast(@backingInt(value.operator));
                },
                .select => |value| {
                    result.kind = .Select;
                    result.first = @backingInt(value.condition);
                    result.second = @backingInt(value.yes);
                    result.third = @backingInt(value.no);
                },
                .extend => |value| {
                    result.kind = .Extend;
                    result.first = @backingInt(value.operand);
                    result.extra = value.extra;
                    result.signed = value.signed;
                },
            }

            return result;
        }
        pub fn legacy(node: *const Node, origin: ?ir.Origin) ir.Node {
            return .{
                .sort = .{ .width = node.width, .boolean = node.boolean },
                .origin = origin,
                .value = switch (node.kind) {
                    .Input => .{ .input = @intCast(node.first) },
                    .Constant => .{ .constant = node.first },
                    .Invert => .{ .invert = id(node.first) },
                    .Negate => .{ .negate = id(node.first) },
                    .Binary => .{ .binary = .{ .operator = @fromBackingInt(@intCast(node.operator)), .left = id(node.first), .right = @fromBackingInt(node.second) } },
                    .Select => .{ .select = .{ .condition = id(node.first), .yes = @fromBackingInt(node.second), .no = @fromBackingInt(node.third) } },
                    .Extend => .{ .extend = .{ .operand = id(node.first), .signed = node.signed, .extra = node.extra } },
                },
            };
        }

        fn id(index: u64) ir.Id {
            return @fromBackingInt(@as(u32, @intCast(index)));
        }
    };

    const FlatCircuit = struct {
        nodes: []const GraphNode.Row,
        inputs: []const ir.Port,
        outputs: []const ir.Port,
        safe: ir.Id,
        const Nodes = struct {
            rows: []const GraphNode.Row,
            pub fn jsonStringify(self: Nodes, writer: anytype) !void {
                try writer.beginArray();
                for (self.rows) |*row| try writer.write(GraphNode.legacy(&row.node, row.origin));
                try writer.endArray();
            }
        };
        pub fn jsonStringify(self: FlatCircuit, writer: anytype) !void {
            try writer.write(.{
                .nodes = Nodes{ .rows = self.nodes },
                .inputs = self.inputs,
                .outputs = self.outputs,
                .safe = self.safe,
            });
        }
    };
};
