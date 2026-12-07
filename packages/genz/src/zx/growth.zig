const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub const RenewalWorkspace = struct {
    pub const Request = struct {
        type_id: ir.TypeId,
        roots: []const u32,
    };

    pub noinline fn run(frame: anytype, comptime Source: type, request: Request, comptime execute: anytype) @typeInfo(@TypeOf(execute)).@"fn".return_type.? {
        const self = frame.lowering;
        const Facts = zx.facade.DerefField(Source, "facts");
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Facts, "types"), self.program.types);
        const records = zx.columns.view(zx.facade.DerefField(Source, "records"), self.plan.renewals);
        const expressions: *const ir.ExpressionTable = &self.program.expressions;

        const facts: Facts = .{
            .expressions = zx.columns.pointer(@FieldType(Facts, "expressions"), expressions),
            .types = zx.facade.ref(@FieldType(Facts, "types"), &types),
            .selected = self.state_plan.selected,
            .referenced = self.state_plan.borrowed,
            .roots = request.roots,
            .state_type = @backingInt(request.type_id),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        var planning_buffer: [std.heap.page_size_min]u8 = undefined;
        var planning = std.heap.BufferFirstAllocator.init(&planning_buffer, scratch.allocator());

        const source: Source = .{
            .facts = zx.facade.ref(@FieldType(Source, "facts"), &facts),
            .records = zx.facade.ref(@FieldType(Source, "records"), &records),
        };

        return execute(frame, planning.allocator(), &source);
    }
};

const Delivery = struct {
    const publication = @import("construction/publication.zig");
    const generated = zx.facade.Operation(@import("generated_execution_genz_facade"), "GrowthDelivery", "growth_delivery");
    const Input = zx.facade.DerefOne(generated.Input);

    fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId, normalize: bool) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), self.program.types);
        const records = zx.columns.view(zx.facade.DerefField(Input, "records"), self.plan.renewals);

        const call: Input = .{
            .frame = @ptrCast(self),
            .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
            .types = zx.facade.ref(@FieldType(Input, "types"), &types),
            .records = zx.facade.ref(@FieldType(Input, "records"), &records),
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

        return @fromBackingInt(generated.executeCanonical(memory.allocator(), call) catch |err| return publication.failure(err));
    }
};

const Flags = @import("uniqueness/root.zig").Flags;
const growth_fn = @import("generated_genz_exports").expression_growth;
const GrowthMode = @typeInfo(@typeInfo(@TypeOf(growth_fn)).@"fn".return_type.?).error_union.payload;

pub inline fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const kind = self.program.expressions.kinds[@backingInt(id)];

    if (kind == .None or kind == .Unit) return value;

    const getters = self.placement.ephemeral_getters;
    const mode = selectGrowth(self.plan.get(id), getters.len != 0 and getters[@backingInt(id)]);

    if (mode == .Keep) return value;

    return Delivery.finish(self, id, value, mode == .Normalize);
}

inline fn selectGrowth(flags: Flags, borrowed_store: bool) GrowthMode {
    const GrowthParam = @typeInfo(@TypeOf(growth_fn)).@"fn".param_types[1].?;
    const GrowthInput = zx.facade.DerefOne(GrowthParam);
    var storage: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&storage);
    const req: GrowthInput = .{ .flags = @as(u8, @bitCast(flags)), .borrowed_store = borrowed_store };

    return growth_fn(scratch.allocator(), zx.facade.ref(GrowthParam, &req)) catch unreachable;
}
