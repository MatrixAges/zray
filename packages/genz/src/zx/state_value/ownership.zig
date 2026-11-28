const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn eligible(self: *const Lower, id: ir.ExprId, slot: u32) bool {
    if (!@import("genz_options").generated_analysis) return @import("ownership/query_seed.zig").eligible(self, id, slot);

    return @import("ownership/query.zig").eligible(self, id, slot);
}

pub fn clip(self: *Lower, body: anytype, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const type_id = self.program.expression(id).type_id;

    return projected(self, body, id, type_id, value, 0);
}

pub fn needsClip(self: *const Lower, id: ir.ExprId) bool {
    return needed(self, id, self.program.expression(id).type_id, 0);
}

pub fn carries(self: *const Lower, type_id: ir.TypeId) bool {
    return needed(self, @fromBackingInt(std.math.maxInt(u32)), type_id, 0);
}

pub fn erase(self: *Lower, body: anytype, type_id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    return projected(self, body, @fromBackingInt(std.math.maxInt(u32)), type_id, value, 0);
}

pub fn projected(self: *Lower, body: anytype, id: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId, slot: u32) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("ownership/projected_seed.zig").lower(self, body, id, type_id, value, slot);

    return Projection.lower(self, body, id, type_id, value, slot, false);
}

pub fn count(self: *const Lower, id: ir.TypeId) u32 {
    return if (@backingInt(id) < self.slot_counts.len) self.slot_counts[@backingInt(id)] else 0;
}

pub fn needed(self: *const Lower, id: ir.ExprId, type_id: ir.TypeId, slot: u32) bool {
    if (!@import("genz_options").generated_analysis) return @import("ownership/query_seed.zig").needed(self, id, type_id, slot);

    return @import("ownership/query.zig").needed(self, id, type_id, slot);
}

pub const Projection = struct {
    const zx = @import("zx");
    const Converted = @import("execution_abi").layouts.@"zig:ast_rows".ConvertedValue;

    pub fn lower(self: *Lower, body: anytype, id: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId, slot: u32, required: bool) Lower.Error!node.ExpressionId {
        const output = try publish(self, id, type_id, value, slot, required);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try body.append(unpackSpan(output.binding));
        try body.append(unpackSpan(output.body));

        return @fromBackingInt(output.root);
    }
    pub fn publish(self: *Lower, id: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId, slot: u32, required: bool) Lower.Error!Converted {
        const preparation = @import("generated_prepare_ownership_projection");
        const Request = std.meta.Child(preparation.Input);
        const PlanInput = std.meta.Child(@FieldType(Request, "plan"));
        const Outline = std.meta.Child(@FieldType(PlanInput, "source"));
        const Query = std.meta.Child(@FieldType(Outline, "source"));
        const Facts = std.meta.Child(@FieldType(Query, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = @import("ownership/query.zig").borrowFacts(Facts, self, &types);
        const query: Query = .{ .facts = &facts, .node = @backingInt(id), .type_id = @backingInt(type_id), .slot = slot };
        const outline: Outline = .{ .source = &query, .referenced = self.state_plan.borrowed };

        const plan_input: PlanInput = .{
            .source = &outline,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = &self.state_plan.keys[@backingInt(type_id)],
            .serial = self.serial,
            .required = required,
        };

        const layouts: []const u32 = @ptrCast(self.state_layouts);
        const request: Request = .{ .frame = @ptrCast(self), .plan = &plan_input, .layouts = layouts };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = buffered.allocator();
        const prepared = (preparation.executeIn(temporary, &request) catch |err| return failure(err)) orelse return .{ .root = @backingInt(value), .binding = 0, .body = 0 };
        const emitter = @import("generated_ownership_projection");
        const CallRequest = std.meta.Child(emitter.Input);
        const Input = std.meta.Child(@FieldType(CallRequest, "projection"));
        const Helper = @typeInfo(@FieldType(Input, "helper")).optional.child;
        const Clear = @typeInfo(@FieldType(Input, "clear_plan")).optional.child;
        const ast = zx.columns.view(std.meta.Child(@FieldType(Input, "ast")), @import("list.zig").Emission.borrow(self));

        const input: Input = .{
            .source = zx.columns.pointer(@FieldType(Input, "source"), &outline),
            .name = prepared.name,
            .helper = if (prepared.helper) |helper| zx.columns.pointer(Helper, helper) else null,
            .clear_plan = if (prepared.clear_plan) |clear| zx.columns.pointer(Clear, clear) else null,
            .layouts = layouts,
            .type_expr = prepared.type_expr,
            .value = @backingInt(value),
            .ast = &ast,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .declaration_base = @intCast(self.task_declarations.count()),
            .serial = self.serial,
        };

        const call: CallRequest = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(self),
            .projection = &input,
        };

        const published = emitter.executeIn(temporary, &call) catch |err| return failure(err);

        return .{ .root = published.root, .binding = published.binding, .body = published.body };
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid ownership projection generation"),
        };
    }
};
