const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const seed_calls = @import("growth/call_seed.zig");
pub const reserve = seed_calls.reserve;
pub const reserveBounded = seed_calls.reserveBounded;
pub const copy = seed_calls.copy;
pub const retract = seed_calls.retract;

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

const Delivery = struct {
    const zx = @import("zx");
    const publication = @import("construction/publication.zig");
    const generated = @import("generated_growth_delivery");
    const Input = std.meta.Child(generated.Input);

    fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId, normalize: bool) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const records = zx.columns.view(std.meta.Child(@FieldType(Input, "records")), self.plan.renewals);

        const call: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .types = &types,
            .records = &records,
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .owner = @backingInt(id),
            .type_id = self.program.expressions.types[@backingInt(id)],
            .value = @backingInt(value),
            .normalize = normalize,
            .inline_lists = if (self.iteration_value) |context| context.inline_lists else false,
            .may_grow = self.may_grow,
            .state_active = self.state_active,
            .shared = self.shared_types,
        };

        return @fromBackingInt(generated.executeIn(memory.allocator(), &call) catch |err| return publication.failure(err));
    }
};

const Flags = @import("uniqueness/root.zig").Flags;
const generated_analysis = @import("genz_options").generated_analysis;
const GrowthMode = if (generated_analysis) @typeInfo(@typeInfo(@TypeOf(@import("generated_expression_growth").executeValue)).@"fn".return_type.?).error_union.payload else enum { Keep, Normalize, Renew };

pub inline fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const getters = self.placement.ephemeral_getters;
    const mode = selectGrowth(self.plan.get(id), getters.len != 0 and getters[@backingInt(id)]);

    if (mode == .Keep) return value;
    if (generated_analysis) return Delivery.finish(self, id, value, mode == .Normalize);

    return switch (mode) {
        .Keep => value,
        .Normalize => @import("growth/normalize_seed.zig").normalize(self, id, value),
        .Renew => @import("growth/value_seed.zig").renewValue(self, id, value),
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
