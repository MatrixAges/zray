const ir = @import("zx").ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const Self = @This();

states: []const bool,
symbols: []const bool,
borrowed: []const bool,
type_id: ir.TypeId,
layout: node.ExpressionId,
seed: node.ExpressionId,
capacity: ?struct { operation: ir.ExprId, source: u32 } = null,
pub fn minimum(self: *const Self, lowering: *Lower, operation: ir.ExprId) Lower.Error!?node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("projection_seed.zig").minimum(self, lowering, operation);

    return Projection.minimum(self, lowering, operation);
}

pub fn expression(self: *const Self, id: ir.ExprId) bool {
    return self.states[@backingInt(id)];
}

pub fn symbol(self: *const Self, id: ir.SymbolId) bool {
    return self.symbols[@backingInt(id)];
}

pub fn initial(self: *const Self, lowering: *Lower) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("projection_seed.zig").initial(self, lowering);

    return Projection.initial(self, lowering);
}

pub fn restore(self: *const Self, lowering: *Lower, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("projection_seed.zig").restore(self, lowering, state);

    return Projection.restore(self, lowering, state);
}

pub const maskBorrowed = if (@import("genz_options").generated_analysis)
    @import("ownership.zig").maskBorrowed

else
    @import("projection_seed.zig").maskBorrowed;

pub const qualify = if (@import("genz_options").generated_analysis)
    @import("ownership.zig").qualify

else
    @import("projection_seed.zig").qualify;

pub const Projection = struct {
    const std = @import("std");
    const Mode = if (@import("genz_options").generated_analysis) @FieldType(std.meta.Child(@import("generated_loop_fields_projection").Input), "mode") else enum { Initial, Restore, Minimum, Rebuild };

    pub const Fields = struct {
        values: []const u32 = &.{},
        changed: []const u32 = &.{},
        replacements: []const u32 = &.{},
    };

    const Request = struct {
        mode: Mode,
        value: node.ExpressionId,
        layout: node.ExpressionId = @fromBackingInt(0),
        operation: ir.ExprId = @fromBackingInt(0),
        fields: Fields = .{},
    };
    pub fn initial(context: *const Self, lowering: *Lower) Lower.Error!node.ExpressionId {
        return (try build(context, lowering, .{ .mode = .Initial, .value = context.seed, .layout = context.layout })).?;
    }
    pub fn restore(context: *const Self, lowering: *Lower, state: node.ExpressionId) Lower.Error!node.ExpressionId {
        const layout = try lowering.layoutExpr(context.type_id);

        return (try build(context, lowering, .{ .mode = .Restore, .value = state, .layout = layout })).?;
    }
    pub fn minimum(context: *const Self, lowering: *Lower, operation: ir.ExprId) Lower.Error!?node.ExpressionId {
        return build(context, lowering, .{ .mode = .Minimum, .value = context.seed, .operation = operation });
    }

    pub fn rebuild(context: *const Self, lowering: *Lower, source: node.ExpressionId, layout: node.ExpressionId, fields: Fields) Lower.Error!node.ExpressionId {
        return (try build(context, lowering, .{ .mode = .Rebuild, .value = source, .layout = layout, .fields = fields })).?;
    }

    fn build(context: *const Self, lowering: *Lower, request: Request) Lower.Error!?node.ExpressionId {
        const entry = @import("generated_loop_fields_projection");
        const Input = std.meta.Child(entry.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);

        const input: Input = .{
            .frame = @ptrCast(lowering),
            .writer = @ptrCast(lowering),
            .types = &types,
            .type_id = @backingInt(context.type_id),
            .borrowed = context.borrowed,
            .value = @backingInt(request.value),
            .layout = @backingInt(request.layout),
            .mode = request.mode,
            .capacity = if (context.capacity) |capacity| &.{ .operation = @backingInt(capacity.operation), .source = capacity.source } else null,
            .operation = @backingInt(request.operation),
            .active = lowering.state_active,
            .selected = lowering.state_plan.selected,
            .values = request.fields.values,
            .changed = request.fields.changed,
            .replacements = request.fields.replacements,
            .expression_base = @intCast(lowering.builder.nodes.expressions.tags.items.len),
            .field_base = @intCast(lowering.builder.nodes.field_columns.count()),
        };

        var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const root = (entry.executeIn(memory.allocator(), &input) catch |err| return failure(err)) orelse return null;

        return @fromBackingInt(root);
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};
