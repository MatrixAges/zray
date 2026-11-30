const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const seed_calls = @import("growth/call_seed.zig");
pub const reserve = seed_calls.reserve;
pub const reserveBounded = seed_calls.reserveBounded;
pub const copy = seed_calls.copy;
pub const retract = seed_calls.retract;

/// The value of `id` with the lists the plan renews in it moved to growth buffers of their own, where a value read out of
/// a list or another opaque source enters the values that later appends extend.
pub fn renewValue(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("growth/value_seed.zig").renewValue(self, id, value);

    return Delivery.appendValue(self, id, value);
}

/// One growth copy of a plain list the plan found flowing into appends, so they extend it in place from then on.
pub fn normalize(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("growth/normalize_seed.zig").normalize(self, id, value);
    if (self.iteration_value) |context| if (context.buffered(self.program.expression(id).type_id)) return value;

    const type_id = self.program.expression(id).type_id;
    const child = self.program.typeOf(type_id).list;

    const element = if (self.state_active)
        try @import("state_value/element_emission.zig").Elements.typeExpr(self, type_id)
    else
        try @import("iteration_value/types.zig").element(self, child);

    const selected = @import("state_value/list.zig").selected(self, type_id);

    return Delivery.deliver(self, id, value, element, selected, null);
}

pub const RenewalWorkspace = struct {
    const zx = @import("zx");

    pub const Request = struct {
        type_id: ir.TypeId,
        roots: []const u32,
    };

    pub noinline fn run(frame: anytype, comptime Source: type, request: Request, comptime execute: anytype) @typeInfo(@TypeOf(execute)).@"fn".return_type.? {
        const self = frame.lowering;
        const Facts = std.meta.Child(@FieldType(Source, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const records = zx.columns.view(std.meta.Child(@FieldType(Source, "records")), self.plan.renewals);
        const expressions: *const ir.ExpressionTable = &self.program.expressions;

        const facts: Facts = .{
            .expressions = zx.columns.pointer(@FieldType(Facts, "expressions"), expressions),
            .types = &types,
            .selected = self.state_plan.selected,
            .referenced = self.state_plan.borrowed,
            .roots = request.roots,
            .state_type = @backingInt(request.type_id),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        var planning_buffer: [std.heap.page_size_min]u8 = undefined;
        var planning = std.heap.BufferFirstAllocator.init(&planning_buffer, scratch.allocator());
        const source: Source = .{ .facts = &facts, .records = &records };

        return execute(frame, planning.allocator(), &source);
    }
};

pub const Delivery = struct {
    const zx = @import("zx");
    const publication = @import("construction/publication.zig");
    const generated = @import("generated_growth_delivery");
    const Call = std.meta.Child(generated.Input);
    const Input = std.meta.Child(std.meta.Child(@FieldType(Call, "expression")));
    const Value = std.meta.Child(std.meta.Child(@FieldType(Input, "renewal")));
    const Types = std.meta.Child(@FieldType(Value, "types"));
    const Records = std.meta.Child(@FieldType(Value, "records"));

    pub fn appendValue(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const types = ir.TypeTable.borrow(Types, self.program.types);
        const records = zx.columns.view(Records, self.plan.renewals);

        const input: Value = .{
            .types = &types,
            .records = &records,
            .inline_lists = inlineLists(self),
            .may_grow = self.may_grow,
        };

        return deliver(self, id, value, null, self.state_active, &input);
    }
    fn inlineLists(self: *const Lower) bool {
        const context = self.iteration_value orelse return false;

        return context.inline_lists;
    }
    fn deliver(self: *Lower, id: ir.ExprId, value: node.ExpressionId, element: ?node.ExpressionId, project: bool, renewal: ?*const Value) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .request = null,
            .expression = &.{
                .owner = @backingInt(id),
                .type_id = @backingInt(self.program.expression(id).type_id),
                .value = @backingInt(value),
                .element = if (element) |item| @backingInt(item) else null,
                .renewal = renewal,
                .project = project,
                .shared = self.shared_types,
            },
        };

        const published = generated.executeIn(memory.allocator(), &call) catch |err| return publication.failure(err);

        return @fromBackingInt(published.root);
    }
};

const Flags = @import("uniqueness/root.zig").Flags;
const generated_analysis = @import("genz_options").generated_analysis;
const GrowthMode = if (generated_analysis) @typeInfo(@typeInfo(@TypeOf(@import("generated_expression_growth").executeValue)).@"fn".return_type.?).error_union.payload else enum { Keep, Normalize, Renew };

pub inline fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const getters = self.placement.ephemeral_getters;

    return switch (selectGrowth(self.plan.get(id), getters.len != 0 and getters[@backingInt(id)])) {
        .Keep => value,
        .Normalize => normalize(self, id, value),
        .Renew => renewValue(self, id, value),
    };
}

inline fn selectGrowth(flags: Flags, borrowed_store: bool) GrowthMode {
    if (!generated_analysis) {
        if (flags.normalize) return .Normalize;
        if (flags.renew) return .Renew;

        return .Keep;
    }

    return @import("generated_expression_growth").executeValue(.failing, &.{ .flags = @as(u8, @bitCast(flags)), .borrowed_store = borrowed_store }) catch unreachable;
}
