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

const TransformContext = struct { lowering: *Lower, id: ir.ExprId, transform: ir.Transform };

pub fn lowerTransform(self: *Lower, id: ir.ExprId, transform: ir.Transform) Lower.Error!node.ExpressionId {
    const eval = @import("expressions/evaluate.zig");
    const RenewalSource = zx.facade.DerefOptionalField(eval.TransformVal, "renewal_source");
    var context: TransformContext = .{ .lowering = self, .id = id, .transform = transform };

    if (transform.kind == .reduce and self.plan.renewals.keys.len != 0) {
        const type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(id)]);

        return RenewalWorkspace.run(&context, RenewalSource, .{ .type_id = type_id, .roots = &.{} }, runTransform);
    }

    return runTransform(&context, self.workspace, null);
}

fn runTransform(context: *TransformContext, _: std.mem.Allocator, renewal_source: ?*const zx.facade.DerefOptionalField(@import("expressions/evaluate.zig").TransformVal, "renewal_source")) Lower.Error!node.ExpressionId {
    const self = context.lowering;
    const eval = @import("expressions/evaluate.zig");
    const transform = context.transform;
    const SortVal = zx.facade.DerefOptionalField(eval.TransformVal, "sort");
    const Errors = @FieldType(SortVal, "errors");
    const ErrFns = zx.facade.DerefField(Errors, "functions");
    const scope_mod = @import("functions/scope.zig");
    const Conversion = @import("state_value/conversion.zig").Emission;
    const publication = @import("construction/publication.zig");
    const is_sort = transform.kind == .sort;
    var worker: Lower = if (is_sort) scope_mod.inherit(self, .Sort) else undefined;

    if (is_sort) try scope_mod.reserve(&worker, self.allocator, .Sort);

    const w_writer = if (is_sort) publication.Writer.init(&worker).bind() else undefined;
    var w_types: Conversion.Types = undefined;
    var w_tables: Conversion.Tables = undefined;
    const w_conv = if (is_sort) Conversion.borrowSource(&worker, &w_writer, &w_types, &w_tables) else undefined;
    var err_fns: ErrFns = undefined;
    var err_ext: zx.facade.DerefOne(@FieldType(ErrFns, "external")) = undefined;

    if (is_sort) ir.FunctionTable.bind(ErrFns, &err_fns, &err_ext, &self.program.functions);

    const sort_val: SortVal = if (is_sort) .{ .auxiliary_base = self.task_declarations.count(), .errors = .{ .functions = zx.facade.ref(@FieldType(Errors, "functions"), &err_fns), .contracts = zx.columns.borrow(@FieldType(Errors, "contracts"), @as(*const zx.ir.ContractTable, &self.program.contracts)), .known = self.function_errors }, .control = zx.columns.pointer(@FieldType(SortVal, "control"), self.program.body.control), .root = if (self.program.body.root) |r| @backingInt(r) else null, .worker_writer = zx.columns.pointer(@FieldType(SortVal, "worker_writer"), &w_writer), .worker_conversion = zx.columns.pointer(@FieldType(SortVal, "worker_conversion"), &w_conv), .worker_names = worker.names, .worker_used = worker.used, .worker_state_active = worker.state_active } else undefined;
    var pass: eval.TransformPass = .{ .worker = if (is_sort) &worker else null, .input = .{ .expressions = zx.columns.pointer(@FieldType(eval.TransformVal, "expressions"), &self.program.expressions), .used = self.used, .symbol_types = self.program.symbols.types, .parameters = @import("../node/view.zig").slice([]const u32, transform.parameters), .kind = @fromBackingInt(@backingInt(transform.kind)), .target = @backingInt(transform.target), .reusable = self.plan.get(context.id).in_place, .scratch = self.scratchFor(context.id), .body_expr = @backingInt(transform.body), .initial = if (transform.initial) |init_id| @backingInt(init_id) else null, .inline_lists = if (self.iteration_value) |it| it.inline_lists else false, .renewal_source = if (renewal_source) |rs| zx.facade.ref(@FieldType(eval.TransformVal, "renewal_source"), rs) else null, .sort = if (is_sort) zx.facade.ref(@FieldType(eval.TransformVal, "sort"), &sort_val) else null } };

    return eval.lowerTransformPass(self, context.id, &pass);
}
