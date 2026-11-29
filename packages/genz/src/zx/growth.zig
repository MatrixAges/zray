const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const aggregate = @import("aggregate.zig");
const seed_calls = @import("growth/call_seed.zig");
pub const reserve = seed_calls.reserve;
pub const reserveBounded = seed_calls.reserveBounded;
pub const copy = seed_calls.copy;
pub const retract = seed_calls.retract;

/// The value of `id` with the lists the plan renews in it moved to growth buffers of their own, where a value read out of
/// a list or another opaque source enters the values that later appends extend.
pub fn renewValue(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("growth/value_seed.zig").renewValue(self, id, value);

    var body = self.builder.statementSequence(self.workspace);

    defer body.deinit();

    const name = try self.fresh("renewed");
    const renewed = try self.builder.identifier(name);
    const source = if (self.state_active) try @import("state_value/ownership.zig").clip(self, &body, id, value) else value;

    try body.append(try self.builder.statements(&.{.{ .variable = .{ .name = name, .value = source } }}));
    try Delivery.appendValue(self, &body, id, renewed);

    return aggregate.finish(self, &body, renewed);
}

/// One growth copy of a plain list the plan found flowing into appends, so they extend it in place from then on.
pub fn normalize(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("growth/normalize_seed.zig").normalize(self, id, value);
    if (self.iteration_value) |context| if (context.buffered(self.program.expression(id).type_id)) return value;

    var body = self.builder.statementSequence(self.workspace);

    defer body.deinit();

    const type_id = self.program.expression(id).type_id;
    const child = self.program.typeOf(type_id).list;

    const element = if (self.state_active)
        try @import("state_value/element_emission.zig").Elements.typeExpr(self, type_id)
    else
        try @import("iteration_value/types.zig").element(self, child);

    const selected = @import("state_value/list.zig").selected(self, type_id);
    const qualified = if (selected) try @import("state_value/ownership.zig").clip(self, &body, id, value) else value;
    const serial = self.serial;
    const layout = if (selected) try @import("types.zig").get(self, self.state_types, type_id) else null;

    std.debug.assert(serial == self.serial);

    const result = try Delivery.normalize(self, &body, element, qualified, selected, layout);

    return aggregate.finish(self, &body, result);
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
    const Sequence = @import("../node/blocks.zig").Sequence;
    const publication = @import("construction/publication.zig");
    const generated = @import("generated_growth_delivery");
    const Call = std.meta.Child(generated.Input);
    const Input = std.meta.Child(@FieldType(Call, "request"));
    const Normalize = std.meta.Child(std.meta.Child(@FieldType(Input, "normalize")));
    const Value = std.meta.Child(std.meta.Child(@FieldType(Input, "value")));
    const Source = std.meta.Child(@FieldType(Normalize, "source"));
    const Capture = std.meta.Child(std.meta.Child(@FieldType(Source, "capture")));
    const Types = std.meta.Child(@FieldType(Value, "types"));
    const Records = std.meta.Child(@FieldType(Value, "records"));

    const Result = struct {
        root: node.ExpressionId,
        block: node.Block,
    };
    pub fn normalize(self: *Lower, body: *Sequence, element: node.ExpressionId, value: node.ExpressionId, selected: bool, layout: ?node.ExpressionId) Lower.Error!node.ExpressionId {
        const capture = captureInput(self);
        const source = prepare(self, .Reserve, element, value, false, &capture);

        const request: Normalize = .{
            .source = &source,
            .selected = selected,
            .layout = if (layout) |expression| @backingInt(expression) else 0,
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
        };

        const delivered = try deliver(self, body, .{
            .normalize = &request,
            .entry = null,
            .value = null,
            .uses_allocator = self.uses_allocator,
        });

        return delivered.root;
    }
    pub fn appendValue(self: *Lower, body: *Sequence, id: ir.ExprId, reference: node.ExpressionId) Lower.Error!void {
        const capture = captureInput(self);
        const source = prepare(self, .Renew, @fromBackingInt(0), reference, !self.may_grow, &capture);
        const types = ir.TypeTable.borrow(Types, self.program.types);
        const records = zx.columns.view(Records, self.plan.renewals);

        const input: Value = .{
            .source = &source,
            .types = &types,
            .type_id = @backingInt(self.program.expression(id).type_id),
            .records = &records,
            .owner = @backingInt(id),
            .inline_lists = inlineLists(self),
        };

        _ = try deliver(self, body, .{
            .normalize = null,
            .entry = null,
            .value = &input,
            .uses_allocator = self.uses_allocator,
        });
    }

    fn prepare(self: *const Lower, operation: @FieldType(Source, "operation"), element: node.ExpressionId, value: node.ExpressionId, flag: bool, capture: *const ?Capture) Source {
        return .{
            .operation = operation,
            .element = @backingInt(element),
            .value = @backingInt(value),
            .count = 0,
            .minimum = 0,
            .flag = flag,
            .shared = self.shared_types,
            .capture = if (capture.*) |*boundary| boundary else null,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .serial = self.serial,
        };
    }
    fn captureInput(self: *const Lower) ?Capture {
        const capture = self.capture orelse return null;

        return .{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) };
    }
    fn inlineLists(self: *const Lower) bool {
        const context = self.iteration_value orelse return false;

        return context.inline_lists;
    }
    fn deliver(self: *Lower, body: ?*Sequence, input: Input) Lower.Error!Result {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .request = &input,
        };

        const published = generated.executeIn(memory.allocator(), &call) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };

        const block: node.Block = .{ .start = @intCast(published.start), .len = @intCast(published.count) };

        if (body) |sequence| try sequence.append(block);

        return .{ .root = @fromBackingInt(published.root), .block = block };
    }
};

const Flags = @import("uniqueness/root.zig").Flags;
const generated_analysis = @import("genz_options").generated_analysis;
const GrowthMode = if (generated_analysis) @typeInfo(@typeInfo(@TypeOf(@import("generated_expression_growth").executeValue)).@"fn".return_type.?).error_union.payload else enum { Keep, Normalize, Renew };
const mode_count = 1 << @bitSizeOf(Flags);

pub inline fn finish(self: *Lower, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    return switch (selectGrowth(self.plan.get(id))) {
        .Keep => value,
        .Normalize => normalize(self, id, value),
        .Renew => renewValue(self, id, value),
    };
}

inline fn selectGrowth(flags: Flags) GrowthMode {
    if (!generated_analysis) {
        if (flags.normalize) return .Normalize;
        if (flags.renew) return .Renew;

        return .Keep;
    }

    const policies = comptime growthModes();

    return policies[@as(u8, @bitCast(flags))];
}

fn growthModes() [mode_count]GrowthMode {
    @setEvalBranchQuota(20_000);

    const entry = @import("generated_expression_growth");
    var result: [mode_count]GrowthMode = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    for (&result, 0..) |*mode, flags| {
        mode.* = entry.executeValue(fixed.allocator(), flags) catch unreachable;
    }

    return result;
}
