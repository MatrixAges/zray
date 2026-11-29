const AstWriterStorage = @import("../../construction/publication.zig").Writer;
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
    Ownership.mask

else
    @import("projection_seed.zig").maskBorrowed;

pub const qualify = if (@import("genz_options").generated_analysis)
    Ownership.qualifyValue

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
        const ast_writer = AstWriterStorage.init(lowering);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(lowering),
            .writer = @ptrCast(&writer),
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

pub const Ownership = struct {
    const std = @import("std");
    const zx = @import("zx");
    const Context = Self;
    const aggregate = @import("../../aggregate.zig");
    const entry = @import("generated_loop_fields_ownership");
    const publication = @import("../../construction/publication.zig");

    pub fn mask(self: *Context, lowering: *Lower, body: anytype) Lower.Error!void {
        const masked = try rebuild(self, lowering, body, .{ .value = self.seed }) orelse return;

        self.seed = try aggregate.bind(lowering, body, masked);
    }

    pub fn qualifyValue(self: *const Context, lowering: *Lower, body: anytype, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const source = try aggregate.bind(lowering, body, value);

        return (try rebuild(self, lowering, body, .{ .value = source, .origin = id, .layout = self.layout })).?;
    }

    const Request = struct {
        value: node.ExpressionId,
        origin: ?ir.ExprId = null,
        layout: ?node.ExpressionId = null,
    };
    fn rebuild(self: *const Context, lowering: *Lower, body: anytype, request: Request) Lower.Error!?node.ExpressionId {
        const Input = std.meta.Child(entry.Input);
        const Facts = std.meta.Child(@FieldType(Input, "facts"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), lowering.program.types);

        const facts: Facts = .{
            .types = &types,
            .selected = lowering.state_plan.selected,
            .counts = lowering.slot_counts,
            .first = lowering.plan.slot_first,
            .transfers = lowering.plan.transfers,
        };

        const input: Input = .{
            .facts = &facts,
            .type_id = @backingInt(self.type_id),
            .borrowed = self.borrowed,
            .origin = if (request.origin) |origin| @backingInt(origin) else null,
            .value = @backingInt(request.value),
            .expression_base = @intCast(lowering.builder.nodes.expressions.tags.items.len),
        };

        var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();
        const planned = (entry.executeIn(temporary, &input) catch |err| return failure(err)) orelse return null;

        if (!planned.valid) return error.OutOfMemory;

        const execute = @import("generated_rebuild_loop_fields");
        const ExecInput = std.meta.Child(execute.Input);
        const ast_writer = publication.Writer.init(lowering);
        const writer = ast_writer.bind();

        const request_execution: ExecInput = .{
            .frame = @ptrCast(lowering),
            .writer = @ptrCast(&writer),
            .origin = planned.origin,
            .expressions = zx.columns.pointer(@FieldType(ExecInput, "expressions"), planned.expressions),
            .requests = zx.columns.pointer(@FieldType(ExecInput, "requests"), planned.requests),
            .values = planned.values,
            .type_id = @backingInt(self.type_id),
            .layout = if (request.layout) |layout| @backingInt(layout) else null,
        };

        const result = execute.executeIn(temporary, &request_execution) catch |err| return failure(err);

        for (result.spans) |span| try body.append(publication.unpackSpan(span));

        return try Projection.rebuild(self, lowering, request.value, @fromBackingInt(result.layout), .{
            .values = planned.values,
            .changed = planned.requests.fields,
            .replacements = result.replacements,
        });
    }

    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};

pub const Preparation = struct {
    const std = @import("std");
    const zx = @import("zx");
    const Context = Self;

    pub fn prepare(self: *Lower, iteration: ir.Iteration, type_id: ir.TypeId, body: anytype, seed: node.ExpressionId) Lower.Error!?Context {
        if (!@import("genz_options").generated_analysis) return @import("prepare_seed.zig").prepare(self, iteration, type_id, body, seed);
        if (self.loop_fields != null or self.iteration_value != null or self.capture != null) return null;

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const entry = @import("generated_loop_fields_prepare");
        const Input = std.meta.Child(entry.Input);
        const Loop = std.meta.Child(@FieldType(Input, "loop"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const cached = self.cache.view(std.meta.Child(@FieldType(Input, "cached")));
        const program: *const ir.Program = &self.program;

        const loop: Loop = .{
            .expressions = zx.columns.pointer(@FieldType(Loop, "expressions"), &program.expressions),
            .symbol_types = zx.columns.slice(@FieldType(Loop, "symbol_types"), program.symbols.types),
            .parameter = @backingInt(iteration.parameter),
            .condition_parameter = @backingInt(iteration.condition_parameter),
            .initial = @backingInt(iteration.initial),
            .body = @backingInt(iteration.body),
            .condition = @backingInt(iteration.condition),
            .state_type = @backingInt(type_id),
            .field_count = types.second[@backingInt(type_id)],
            .candidates = &.{},
        };

        const input: Input = .{
            .loop = &loop,
            .types = &types,
            .selected = self.state_plan.selected,
            .cached = &cached,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
        };

        const plan = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

        if (!plan.valid) return null;

        const layout_entry = @import("generated_loop_fields_layout");
        const Layout = std.meta.Child(layout_entry.Input);
        const layout_types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Layout, "types")), self.program.types);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const layout_input: Layout = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .types = &layout_types,
            .type_id = @backingInt(type_id),
            .borrowed = plan.borrowed,
        };

        const layout = layout_entry.executeIn(memory.allocator(), &layout_input) catch |err| return failure(err);

        try body.append(@import("../../construction/publication.zig").unpackSpan(layout.span));
        @import("../../../node/import_payloads.zig").Dense.appendBorrowed(self.allocator, &self.builder.nodes.expressions, layout.expressions) catch |err| return failure(err);

        return .{
            .states = try self.allocator.dupe(bool, plan.states),
            .symbols = try self.allocator.dupe(bool, plan.symbols),
            .borrowed = try self.allocator.dupe(bool, plan.borrowed),
            .type_id = type_id,
            .layout = @fromBackingInt(layout.root),
            .seed = seed,
            .capacity = if (!iteration.postcondition) if (plan.capacity) |capacity| .{ .operation = @fromBackingInt(capacity.operation), .source = capacity.source } else null else null,
        };
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};
