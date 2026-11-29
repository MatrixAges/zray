const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn eligible(self: *const Lower, id: ir.ExprId, slot: u32) bool {
    if (!@import("genz_options").generated_analysis) return @import("ownership/query_seed.zig").eligible(self, id, slot);

    return Query.eligible(self, id, slot);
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

    return Query.needed(self, id, type_id, slot);
}

pub const Projection = struct {
    const zx = @import("zx");
    const Converted = @import("execution_abi").layouts.@"zig:ast_rows".ConvertedValue;
    const preparation = @import("generated_prepare_ownership_projection");
    const Position = std.meta.Child(@FieldType(preparation.zx_pending, "store_0"));

    const PreparationHost = struct {
        lowering: *Lower,
        store_0: *Position,
        pub fn commit(self: PreparationHost, pending: anytype) Lower.Error!void {
            const position = pending.store_0 orelse return;

            self.lowering.serial = @intCast(position.serial);
            self.store_0.* = position;
        }
    };
    pub fn lower(self: *Lower, body: anytype, id: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId, slot: u32, required: bool) Lower.Error!node.ExpressionId {
        const output = try publish(self, id, type_id, value, slot, required);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try body.append(unpackSpan(output.binding));
        try body.append(unpackSpan(output.body));

        return @fromBackingInt(output.root);
    }
    pub fn publish(self: *Lower, id: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId, slot: u32, required: bool) Lower.Error!Converted {
        const Request = std.meta.Child(preparation.Input);
        const PlanInput = std.meta.Child(@FieldType(Request, "plan"));
        const Outline = std.meta.Child(@FieldType(PlanInput, "source"));
        const QueryInput = std.meta.Child(@FieldType(Outline, "source"));
        const Facts = std.meta.Child(@FieldType(QueryInput, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = Query.borrowFacts(Facts, self, &types);
        const query: QueryInput = .{ .facts = &facts, .node = @backingInt(id), .type_id = @backingInt(type_id), .slot = slot };
        const outline: Outline = .{ .source = &query, .referenced = self.state_plan.borrowed };

        const plan_input: PlanInput = .{
            .source = &outline,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = &self.state_plan.keys[@backingInt(type_id)],
            .required = required,
        };

        const layouts: []const u32 = @ptrCast(self.state_layouts);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const request: Request = .{ .frame = @ptrCast(self), .writer = @ptrCast(&writer), .plan = &plan_input, .layouts = layouts };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = buffered.allocator();
        var position: Position = &.{ .serial = self.serial };
        const host: PreparationHost = .{ .lowering = self, .store_0 = &position };
        const prepared = (preparation.executeIn(temporary, &request, host) catch |err| return failure(err)) orelse return .{ .root = @backingInt(value), .binding = 0, .body = 0 };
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
            .writer = @ptrCast(&writer),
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

pub const Query = struct {
    const zx = @import("zx");

    pub fn eligible(self: *const Lower, id: ir.ExprId, slot: u32) bool {
        const module = @import("generated_ownership_eligible");
        const Input = std.meta.Child(module.Input);

        const input: Input = .{
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .node = @backingInt(id),
            .slot = slot,
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(module.executeValue, empty.allocator(), &input) catch unreachable;
    }
    pub fn needed(self: *const Lower, id: ir.ExprId, type_id: ir.TypeId, slot: u32) bool {
        const module = @import("generated_ownership_needed");
        const Input = std.meta.Child(module.Input);
        const Facts = std.meta.Child(@FieldType(Input, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = borrowFacts(Facts, self, &types);

        const input: Input = .{
            .facts = &facts,
            .node = @backingInt(id),
            .type_id = @backingInt(type_id),
            .slot = slot,
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(module.executeValue, empty.allocator(), &input) catch unreachable;
    }
    pub fn outlined(self: *const Lower, id: ir.ExprId, type_id: ir.TypeId, slot: u32) bool {
        const module = @import("generated_ownership_outlined");
        const Input = std.meta.Child(module.Input);
        const Source = std.meta.Child(@FieldType(Input, "source"));
        const Facts = std.meta.Child(@FieldType(Source, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = borrowFacts(Facts, self, &types);

        const source: Source = .{
            .facts = &facts,
            .node = @backingInt(id),
            .type_id = @backingInt(type_id),
            .slot = slot,
        };

        const input: Input = .{
            .source = &source,
            .referenced = self.state_plan.borrowed,
        };

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(module.executeValue, empty.allocator(), &input) catch unreachable;
    }
    pub fn borrowFacts(comptime Facts: type, self: *const Lower, types: @FieldType(Facts, "types")) Facts {
        return .{
            .types = types,
            .selected = self.state_plan.selected,
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
        };
    }
};
