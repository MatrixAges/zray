const publication = @import("../construction/publication.zig");
const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const consumer = @import("../iteration_consumer.zig");
const planning = ResultPlan;
const Context = @import("root.zig");
const zx = @import("zx");
const application = @import("generated_apply_iteration_result");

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

    const Input = std.meta.Child(application.Input);
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);
    const ast_writer = publication.Writer.init(lowering);
    const writer = ast_writer.bind();

    const input: Input = .{
        .lower = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .types = &types,
        .expression_types = lowering.program.expressions.types,
        .plan = zx.columns.pointer(@FieldType(Input, "plan"), plan),
        .consumer = &.{
            .symbol = @backingInt(selected.symbol),
            .result = @backingInt(selected.result),
            .result_type = lowering.program.expressions.types[@backingInt(selected.result)],
            .layout = selected.layout,
        },
        .state = @backingInt(state),
        .buffered = context != null,
    };

    var history: std.meta.Child(HistoryStore) = .{
        .transfer = null,
        .projection = null,
        .projected = null,
        .types = &.{},
        .owners = &.{},
        .values = &.{},
        .ready = &.{},
    };

    var stored: HistoryStore = &history;

    var publisher: ResultPublisher = .{
        .lowering = lowering,
        .context = context,
        .history = &history,
    };

    @field(publisher, history_slot) = &stored;

    const result = application.executeIn(temporary, &input, &publisher) catch |err| return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(result);
}

pub fn applyProjection(lowering: *Lower, request: anytype) Lower.Error!u32 {
    const selected: consumer.Consumer = .{
        .symbol = @fromBackingInt(request.symbol),
        .result = @fromBackingInt(request.result),
        .layout = request.layout,
    };

    const value: node.ExpressionId = @fromBackingInt(request.state);

    return @backingInt(switch (request.operation) {
        .Read => try consumer.read(lowering, selected, @fromBackingInt(request.row.?), value),
        .Apply => try lower(lowering, selected, value),
        .ReadBuffered => try projectBuffered(lowering.iteration_resources.?.context, selected, @fromBackingInt(request.row.?), value),
        .ApplyBuffered => projected: {
            const context = lowering.iteration_resources.?.context;

            break :projected try buffered(context, context.declarations, selected, value);
        },
    });
}

const history_slot = historySlot();
const HistoryStore = std.meta.Child(@FieldType(application.zx_pending, history_slot));

const HistoryView = struct {
    types: []const u32,
    owners: []const u32,
    values: []const u32,
    ready: []const u32,
};

fn historySlot() []const u8 {
    inline for (@typeInfo(application.zx_pending).@"struct".field_names) |slot| {
        const State = std.meta.Child(std.meta.Child(@FieldType(application.zx_pending, slot)));

        if (@hasField(State, "transfer")) return slot;
    }

    unreachable;
}

const ResultPublisher = struct {
    lowering: *Lower,
    context: ?*Context,
    history: *std.meta.Child(HistoryStore),
    store_0: if (std.mem.eql(u8, history_slot, "store_0")) *HistoryStore else void = undefined,
    store_1: if (std.mem.eql(u8, history_slot, "store_1")) *HistoryStore else void = undefined,
    pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |next| {
                if (comptime std.mem.eql(u8, slot, history_slot)) {
                    if (next.projection) |request| {
                        self.history.projected = try applyProjection(self.lowering, request);
                    } else {
                        const context = self.context.?;

                        if (next.transfer) |transfer| {
                            try context.active_body.?.append(@import("../construction/publication.zig").unpackSpan(transfer.span));
                            try context.transfers.retain(self.lowering.allocator, transfer.type_id, transfer.owner, transfer.value, transfer.ready);

                            self.lowering.serial = @intCast(transfer.serial);
                            self.lowering.uses_allocator = self.lowering.uses_allocator or transfer.uses_allocator;
                        }

                        const history = context.transfers.view(HistoryView);

                        self.history.* = .{
                            .transfer = null,
                            .projection = null,
                            .projected = null,
                            .types = history.types,
                            .owners = history.owners,
                            .values = history.values,
                            .ready = history.ready,
                        };
                    }

                    @field(self, slot).* = self.history;
                } else {
                    try self.lowering.cache.put(self.lowering.allocator, @fromBackingInt(next.id), @fromBackingInt(next.value));
                }
            }
        }
    }
};

const ResultPlan = struct {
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

fn projectBuffered(context: *Context, selected: consumer.Consumer, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const self = context.lowering;
    const program: *const ir.Program = &self.program;
    const preparer = @import("generated_prepare_iteration_projection");
    const Prepare = std.meta.Child(preparer.Input);
    const PlanInput = std.meta.Child(@FieldType(Prepare, "source"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), self.program.types);

    const request: PlanInput = .{
        .types = &types,
        .table = zx.columns.pointer(@FieldType(PlanInput, "table"), &program.expressions),
        .root = @backingInt(id),
        .symbol = @backingInt(selected.symbol),
        .inline_lists = context.inline_lists,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();

    const preparation: Prepare = .{
        .source = &request,
        .resources = &.{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .history_count = context.transfers.len(),
        },
    };

    const prepared = prepared: {
        var resources: Context.Resources = undefined;

        resources.push(context);
        defer resources.pop();

        break :prepared preparer.executeIn(temporary, &preparation) catch |err| return publication.failure(err);
    };

    if (!prepared.plan.valid) unreachable;
    if (prepared.plan.operations.len == 0) return value;

    const emitter = @import("generated_projection_emit");
    const Call = std.meta.Child(emitter.Input);
    const Input = std.meta.Child(@FieldType(Call, "projection"));
    const history = context.transfers.view(std.meta.Child(@FieldType(Input, "history")));

    const input: Input = .{
        .plan = zx.columns.pointer(@FieldType(Input, "plan"), prepared.plan),
        .prepared = prepared.prepared,
        .serials = prepared.serials,
        .history_count = prepared.history_count,
        .history = &history,
        .value = @backingInt(value),
        .capture = if (self.capture) |capture| &.{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) } else null,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
    };

    const call: Call = .{
        .writer = @ptrCast(&writer),
        .projection = &input,
    };

    const root = emitter.executeIn(temporary, &call) catch |err| return publication.failure(err);

    return @fromBackingInt(root);
}
