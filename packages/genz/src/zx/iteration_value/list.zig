const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");
const Operands = @import("generated_lower_iteration_elements");
const emitting = Literals;
const recursive_scratch_bytes = 1024;

pub fn lower(self: *Context, id: ir.TypeId, items: []const ir.ExprId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("list_seed.zig").lower(self, id, items);

    const lowering = self.lowering;
    const element = try @import("types.zig").get(self, lowering.program.typeOf(id).list);
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [recursive_scratch_bytes]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const allocator = memory.allocator();
    const values = try lowerOperands(self, allocator, items, null, false);
    const layout = try @import("types.zig").get(self, id);

    return emitting.lower(self, .{ .mode = .List, .type_id = id, .layout = layout, .element = element, .bindings = values.bindings });
}

pub const Aggregate = struct {
    pub fn lower(self: *Context, id: ir.ExprId) Lower.Error!node.ExpressionId {
        if (!@import("genz_options").generated_analysis) return @import("aggregate_seed.zig").lower(self, id);

        const lowering = self.lowering;
        const expression = lowering.program.expression(id);
        const type_expr = try @import("types.zig").get(self, expression.type_id);
        var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
        var buffer: [recursive_scratch_bytes]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const allocator = memory.allocator();

        if (expression.value == .tuple) {
            const values = try lowerOperands(self, allocator, expression.value.tuple, null, false);

            return emitting.lower(self, .{ .mode = .Tuple, .type_id = expression.type_id, .layout = type_expr, .bindings = values.bindings });
        }

        const object = expression.value.object;
        const saved = try self.cache.snapshot(allocator, object.evaluation);

        defer self.cache.restore(lowering.allocator, object.evaluation, saved);

        const values = try lowerOperands(self, allocator, object.evaluation, object.fields.values[0..object.fields.len], true);

        return emitting.lower(self, .{
            .mode = .Object,
            .type_id = expression.type_id,
            .layout = type_expr,
            .bindings = values.bindings,
            .field_indices = object.fields.indices,
            .field_values = values.field_values,
            .evaluation = object.evaluation,
            .prior = values.prior,
        });
    }
};

const Literals = struct {
    const zx = @import("zx");
    const failure = @import("../construction/publication.zig").failure;
    const enabled = @import("genz_options").generated_analysis;
    const entry = if (enabled) @import("generated_iteration_literals") else struct {};
    const Input = if (enabled) std.meta.Child(entry.Input) else void;
    const Bindings = if (enabled) @FieldType(std.meta.Child(Operands.Output), "bindings") else void;
    pub const Mode = if (enabled) @FieldType(Input, "mode") else enum { Object, Tuple, List };

    const Request = struct {
        mode: Mode,
        type_id: ir.TypeId,
        layout: node.ExpressionId,
        element: node.ExpressionId = @fromBackingInt(0),
        bindings: Bindings,
        field_indices: []const u32 = &.{},
        field_values: []const u32 = &.{},
        evaluation: []const ir.ExprId = &.{},
        prior: []const u64 = &.{},
    };
    pub noinline fn lower(context: *Context, args: Request) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const Counter = std.meta.Child(@FieldType(Input, "reads"));
        const Index = std.meta.Child(@FieldType(Counter, "index"));
        const Bases = std.meta.Child(@FieldType(Input, "bases"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const index = context.reads.indexView(Index);
        const reads: Counter = .{ .index = &index, .values = context.reads.state.values.items };

        const bases: Bases = .{
            .capture = if (self.capture) |capture| &.{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) } else null,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .serial = self.serial,
        };

        comptime std.debug.assert(@typeInfo(ir.ExprId).@"enum".tag_type == u32);

        const input: Input = .{
            .writer = @ptrCast(self),
            .frame = @ptrCast(self),
            .mode = args.mode,
            .types = &types,
            .type_id = @backingInt(args.type_id),
            .layout = @backingInt(args.layout),
            .element = @backingInt(args.element),
            .bindings = zx.columns.pointer(@FieldType(Input, "bindings"), args.bindings),
            .field_indices = args.field_indices,
            .field_values = args.field_values,
            .evaluation = @as([*]const u32, @ptrCast(args.evaluation.ptr))[0..args.evaluation.len],
            .prior = args.prior,
            .reads = &reads,
            .bases = &bases,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        return @fromBackingInt(result);
    }
};

fn lowerOperands(context: *Context, allocator: std.mem.Allocator, operands: []const ir.ExprId, fields: ?[]const u32, observe: bool) Lower.Error!Operands.Output {
    const lowering = context.lowering;

    const input: std.meta.Child(Operands.Input) = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .operands = @ptrCast(operands),
        .fields = fields,
        .observe = observe,
    };

    return Operands.executeIn(allocator, &input) catch |err| return @import("../construction/publication.zig").failure(err);
}
