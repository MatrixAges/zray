const std = @import("std");
const zx = @import("zx");
const scratch_buffer_size = 32 * 1024;
pub const validate = GraphView.validate;
pub const Circuit = GraphView.FlatCircuit;
pub const Result = Generated(ir.Module);
pub const CircuitResult = Generated(Circuit);

pub const EmitOptions = struct {
    clocked: bool = false,
    module_name: ?[]const u8 = null,
    skid_buffer: bool = false,
    multi_cycle_div: bool = true,
};

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn emitNamed(owner: std.mem.Allocator, module: ir.Module, options: EmitOptions) ![]u8 {
    var scratch: std.heap.ArenaAllocator = .init(owner);

    defer scratch.deinit();

    const allocator = scratch.allocator();
    var view: GraphView = undefined;

    try view.init(allocator, module);

    const render = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "RenderVerilog", "render_verilog", .{ .wrap_out = true });
    const scan = view.scan();

    const text = render.executeCanonical(allocator, .{
        .circuit = ptrOrVal(@FieldType(render.ValueInput, "circuit"), &scan),
        .clocked = options.clocked,
        .module_name = options.module_name,
        .skid_buffer = options.skid_buffer,
        .multi_cycle_div = options.multi_cycle_div,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return owner.dupe(u8, text orelse return error.InvalidHardwareIr);
}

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
    const build_op = zx.facade.Operation(@import("generated_execution_compiler_facade"), "BuildHardwareGraph", "build_hardware_graph");
    const Input = build_op.ValueInput;
    const types = zx.columns.borrow(zx.facade.DerefOne(@FieldType(Input, "types")), &program.types);
    const expressions = zx.columns.borrow(zx.facade.DerefOne(@FieldType(Input, "expressions")), &program.expressions);
    const control = zx.columns.borrow(zx.facade.DerefOne(@FieldType(Input, "control")), program.body.control);
    const root_block: ?u32 = if (program.body.root) |id| @backingInt(id) else null;

    const outcome = build_op.executeCanonical(scratch, .{
        .types = ptrOrVal(@FieldType(Input, "types"), &types),
        .expressions = ptrOrVal(@FieldType(Input, "expressions"), &expressions),
        .control = ptrOrVal(@FieldType(Input, "control"), &control),
        .root_block = root_block,
        .symbol_count = @intCast(program.symbols.count()),
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .file_name = program.file_name,
        .type_only = program.type_only,
        .has_stores = program.stores.count() != 0,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (outcome.diagnostic) |issue| {
        const message = try arena.allocator().dupe(u8, issue.message);

        return .{ .arena = arena, .value = .{ .diagnostic = diagnostic(message) } };
    }

    const module = try publish(Graph, arena.allocator(), outcome.graph.?);

    return .{ .arena = arena, .value = .{ .module = module } };
}

fn diagnostic(message: []const u8) zx.Diagnostic {
    return .{ .code = .unsupported, .span = .{ .start = 0, .end = 0 }, .message = message };
}

fn publish(comptime Graph: type, allocator: std.mem.Allocator, graph: anytype) std.mem.Allocator.Error!Graph {
    const publication = zx.facade.Operation(@import("generated_execution_compiler_facade"), "PublishHardwareGraph", "publish_hardware_graph");

    const published = publication.executeCanonical(allocator, if (comptime @typeInfo(@TypeOf(graph)) == .pointer) graph.* else graph) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const node = GraphView.GraphNode;
    const Node = if (Graph == Circuit) node.Row else ir.Node;
    const nodes = try allocator.alloc(Node, published.nodes.len);

    for (published.nodes, nodes) |row, *result| {
        const value = zx.columns.view(node.Node, row.node);

        const origin: ?ir.Origin = if (row.origin) |location| .{
            .file_name = location.file_name,
            .span = .{ .start = @intCast(location.span.start), .end = @intCast(location.span.end) },
        } else null;

        result.* = if (Graph == Circuit) .{ .node = value, .origin = origin } else node.legacy(&value, origin);
    }

    return .{
        .nodes = nodes,
        .inputs = try zx.columns.bridge([]const ir.Port, allocator, published.inputs),
        .outputs = try zx.columns.bridge([]const ir.Port, allocator, published.outputs),
        .safe = @fromBackingInt(published.safe),
    };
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

    pub const Operator = zx.facade.Operation(@import("generated_compiler_facade"), "HardwareBinaryTraits", "hardware_binary_traits").Input;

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
    const validate_graph = zx.facade.Operation(@import("generated_execution_compiler_facade"), "ValidateHardwareGraph", "validate_hardware_graph");
    pub const Scan = validate_graph.ValueInput;
    const Ports = zx.facade.DerefOne(@FieldType(Scan, "inputs"));
    const NodeColumns = zx.facade.DerefOne(@FieldType(Scan, "nodes"));
    const node_fields = @typeInfo(NodeColumns).@"struct".field_names;
    const Self = @This();
    input_columns: PortColumns,
    output_columns: PortColumns,
    inputs: Ports,
    outputs: Ports,
    count: usize,
    safe: ir.Id,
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
                .names = zx.columns.pointer(@FieldType(Ports, "names"), &self.names),
                .widths = zx.columns.pointer(@FieldType(Ports, "widths"), &self.widths),
                .booleans = zx.columns.pointer(@FieldType(Ports, "booleans"), &self.booleans),
                .nodes = zx.columns.pointer(@FieldType(Ports, "nodes"), &self.nodes),
                .signed = zx.columns.pointer(@FieldType(Ports, "signed"), &self.signed),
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
        self.count = module.nodes.len;
        self.safe = module.safe;
    }
    fn bindNodes(self: *Self, rows: anytype) void {
        const nested = std.meta.Elem(@TypeOf(rows)) == GraphNode.Row;

        inline for (node_fields, 0..) |name, index| {
            const Member = @FieldType(GraphNode.Node, name);

            self.node_columns[index] = if (nested)
                memory.borrowNestedColumn(Member, &.{ "node", name }, rows)
            else
                memory.borrowReadColumn(Member, name, rows);

            @field(self.nodes, name) = zx.columns.pointer(@FieldType(NodeColumns, name), @as(*const memory.ReadColumn, &self.node_columns[index]));
        }
    }
    pub fn scan(self: *const Self) Scan {
        return .{
            .inputs = ptrOrVal(@FieldType(Scan, "inputs"), &self.inputs),
            .outputs = ptrOrVal(@FieldType(Scan, "outputs"), &self.outputs),
            .nodes = ptrOrVal(@FieldType(Scan, "nodes"), &self.nodes),
            .count = self.count,
            .safe = @backingInt(self.safe),
        };
    }

    pub fn validate(module: ir.Module) bool {
        var scratch: std.heap.ArenaAllocator = .init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

        defer scratch.deinit();

        const allocator = scratch.allocator();
        var view: Self = undefined;

        view.init(allocator, module) catch return false;

        return validate_graph.executeCanonical(allocator, view.scan()) catch |err| switch (@as(anyerror, err)) {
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
