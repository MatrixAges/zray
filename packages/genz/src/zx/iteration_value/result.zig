const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const consumer = @import("../iteration_consumer.zig");
const planning = ResultPlan;
const Context = @import("root.zig");
const evaluation = @import("../expressions/evaluate.zig");
const Api = evaluation.Api;

pub fn eligible(lowering: *Lower, selected: consumer.Consumer) Lower.Error!bool {
    if (!@import("genz_options").generated_analysis) return @import("result_seed.zig").eligible(lowering, selected);

    return planning.valid(lowering.workspace, &lowering.program, &lowering.cache, selected, .Eligible, lowering.capture != null);
}

pub fn candidate(allocator: std.mem.Allocator, program: ir.Program, selected: consumer.Consumer) Lower.Error!bool {
    if (!@import("genz_options").generated_analysis) return @import("result_seed.zig").candidate(allocator, program, selected);

    return planning.valid(allocator, &program, null, selected, .Candidate, false);
}

pub fn lower(lowering: *Lower, selected: consumer.Consumer, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("result_seed.zig").lower(lowering, selected, state);

    return materialize(lowering, null, {}, selected, state);
}

pub fn buffered(context: *Context, body: anytype, selected: consumer.Consumer, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("result_seed.zig").buffered(context, body, selected, state);

    std.debug.assert(context.inline_lists);

    return materialize(context.lowering, context, body, selected, state);
}

fn materialize(lowering: *Lower, context: ?*Context, body: anytype, selected: consumer.Consumer, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered_allocator = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = buffered_allocator.allocator();

    const plan = if (@TypeOf(body) == void)
        try planning.analyze(temporary, &lowering.program, &lowering.cache, selected, .Plan, false)
    else
        try planning.analyze(temporary, &lowering.program, &lowering.cache, selected, .Buffered, false);

    std.debug.assert(plan.primitive or plan.valid);
    defer if (!plan.primitive) lowering.cache.removeKeys(plan.projections);

    var resources: Context.Resources = undefined;
    const previous_body = if (context) |owner| owner.active_body else null;

    if (context) |owner| resources.push(owner);

    defer if (context != null) resources.pop();

    if (@TypeOf(body) != void) context.?.active_body = body;

    defer if (context) |owner| {
        owner.active_body = previous_body;
    };

    const application = @import("generated_apply_iteration_result");
    const Input = std.meta.Child(application.Input);

    const input: Input = .{
        .lower = @ptrCast(lowering),
        .plan = @import("zx").columns.pointer(@FieldType(Input, "plan"), plan),
        .consumer = &.{
            .symbol = @backingInt(selected.symbol),
            .result = @backingInt(selected.result),
            .result_type = lowering.program.expressions.types[@backingInt(selected.result)],
            .layout = selected.layout,
        },
        .state = @backingInt(state),
        .buffered = context != null,
    };

    const publisher: evaluation.CachePublisher = .{ .lowering = lowering };
    const result = application.executeIn(temporary, &input, publisher) catch |err| return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(result);
}

pub fn projectIterationResult(frame: *anyopaque, is_buffered: bool, source: *const Api.LoopConsumer, state: u32, raw: ?u32) Lower.Error!u32 {
    const lowering = evaluation.borrow(frame);

    const selected: consumer.Consumer = .{
        .symbol = @fromBackingInt(source.symbol),
        .result = @fromBackingInt(source.result),
        .layout = source.layout,
    };

    const value: node.ExpressionId = @fromBackingInt(state);

    if (raw) |id| {
        return @backingInt(if (is_buffered)
            try @import("projection_emission.zig").lower(lowering.iteration_resources.?.context, selected, @fromBackingInt(id), value)
        else
            try consumer.read(lowering, selected, @fromBackingInt(id), value));
    }

    if (is_buffered) {
        const context = lowering.iteration_resources.?.context;

        return @backingInt(try buffered(context, context.declarations, selected, value));
    }

    return @backingInt(try lower(lowering, selected, value));
}

pub fn transferIterationResult(allocator: std.mem.Allocator, handle: *anyopaque, id: u32, value: u32) Lower.Error!*const Api.IterationTransferResult {
    const lowering = evaluation.borrow(handle);
    const context = lowering.iteration_resources.?.context;
    const entry = @import("generated_iteration_transfer");
    const Input = std.meta.Child(entry.Input);
    const Record = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);
    const history = context.transfers.view(std.meta.Child(@FieldType(Input, "history")));

    const input: Input = .{
        .frame = @ptrCast(handle),
        .writer = @ptrCast(handle),
        .types = &types,
        .history = &history,
        .type_id = lowering.program.expressions.types[id],
        .value = value,
    };

    var record: Record = &.{ .type_id = 0, .owner = 0, .value = 0, .ready = 0, .span = 0 };
    var publisher = TransferPublisher(Record){ .context = context, .store_0 = &record };
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const moved = entry.executeIn(memory.allocator(), &input, &publisher) catch |err| return @import("../construction/publication.zig").failure(err);
    const result = try allocator.create(Api.IterationTransferResult);

    result.* = .{ .root = moved.root, .cached = moved.cached };

    return result;
}

fn TransferPublisher(comptime Record: type) type {
    return struct {
        context: *Context,
        store_0: *Record,
        pub fn commit(host: *@This(), pending: anytype) Lower.Error!void {
            const next = pending.store_0 orelse return;
            const context = host.context;

            try context.active_body.?.append(@import("../construction/publication.zig").unpackSpan(next.span));
            try context.transfers.retain(context.lowering.allocator, next.type_id, next.owner, next.value, next.ready);

            host.store_0.* = next;
        }
    };
}

const ResultPlan = struct {
    const zx = @import("zx");
    const Consumer = @import("../iteration_consumer.zig").Consumer;
    const Cache = @import("../expression_map.zig").Map(ir.ExprId);
    const enabled = @import("genz_options").generated_analysis;
    const generated = if (enabled) @import("generated_iteration_result") else struct {};
    pub const Output = if (enabled) std.meta.Child(generated.Output) else void;

    pub fn valid(workspace: std.mem.Allocator, program: *const ir.Program, cache: ?*const Cache, selected: Consumer, comptime mode: anytype, capture: bool) Lower.Error!bool {
        var scratch = std.heap.ArenaAllocator.init(workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch_buffer = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        return (try analyze(scratch_buffer.allocator(), program, cache, selected, mode, capture)).valid;
    }
    pub fn analyze(allocator: std.mem.Allocator, program: *const ir.Program, cache: ?*const Cache, selected: Consumer, comptime mode: anytype, capture: bool) Lower.Error!*const Output {
        const Input = std.meta.Child(generated.Input);
        const Cached = std.meta.Child(@typeInfo(@FieldType(Input, "cached")).optional.child);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), program.types);
        const cached: Cached = if (cache) |value| value.view(Cached) else undefined;

        const input: Input = .{
            .types = &types,
            .table = zx.columns.pointer(@FieldType(Input, "table"), &program.expressions),
            .symbol = @backingInt(selected.symbol),
            .result = @backingInt(selected.result),
            .cached = if (cache != null) &cached else null,
            .capture = capture,
            .mode = @field(@FieldType(Input, "mode"), @tagName(mode)),
        };

        return generated.executeIn(allocator, &input) catch |err| @import("../construction/publication.zig").failure(err);
    }
};
