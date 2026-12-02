const std = @import("std");
const AstWriterStorage = @import("construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const Consumer = @import("iteration_consumer.zig").Consumer;
const Frame = @import("iteration/execution/frame.zig");
const prepare = @import("iteration/execution/frame.zig").Preparation;
const generated = @import("genz_options").generated_analysis;
const entry = if (generated) @import("generated_lower_loop") else struct {};
const Input = if (generated) std.meta.Child(entry.Input) else void;
const RenewalSource = if (generated) std.meta.Child(std.meta.Child(@FieldType(Input, "renewal_source"))) else void;
const Receipt = if (generated) std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child) else void;
const Request = if (generated) std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Output), "next")).optional.child) else void;
const Cache = if (generated) std.meta.Child(@FieldType(Receipt, "cache")) else void;
pub const Initial = if (generated) std.meta.Child(@typeInfo(@FieldType(Request, "begin")).optional.child) else void;
pub const Projection = if (generated) std.meta.Child(@typeInfo(@FieldType(Request, "fields")).optional.child) else Frame.SeedProjection;

const Execution = if (generated) struct {
    const Resources = @import("iteration_value/root.zig").Resources;
    const Snapshot = std.meta.Child(@typeInfo(@FieldType(Receipt, "spans")).optional.child);

    frame: *Frame,
    drained: std.ArrayList(u64) = .empty,
    spans: Snapshot = undefined,
    cache: Cache = undefined,
    resources: Resources = undefined,
    resources_open: bool = false,
    fn resolve(self: *@This(), request: *const Request) Lower.Error!Receipt {
        const frame = self.frame;
        const lowering = frame.lowering;

        if (request.begin) |plan| {
            frame.initial = plan.*;
            frame.type_id = @fromBackingInt(lowering.program.expressions.types[@backingInt(frame.id)]);
            frame.context = .{ .lowering = lowering, .declarations = &frame.body, .inline_lists = plan.buffered };

            self.resources.push(&frame.context);

            self.resources_open = true;
        }

        if (request.initial_scope orelse false) prepare.setLoopInitialScope(frame, true);

        if (request.guard_name) |name| {
            const slot = &lowering.names[@backingInt(frame.iteration.condition_parameter)];

            frame.guard_name = slot.*;
            slot.* = name;
            frame.initial_scope = @import("state_value/root.zig").Scope.activate(lowering, .Iteration, .{ .iteration_value = null });
        }

        if (request.fields) |fields| frame.fields = fields;
        if (request.parameters) |binding| try self.bind(binding);
        if (request.rename) |name| self.rename(name);

        if (request.update) |scope| {
            if (scope.projected) |projected| {
                frame.openUpdate(if (projected) .Projected else .Ordinary, scope.delayed);
            } else {
                frame.restoreUpdate();
            }
        }

        var receipt: Receipt = .{ .cache = &self.cache, .expression = null, .spans = null };

        if (request.child) |child| {
            receipt.expression = @backingInt(try @import("expressions/operand.zig").lower(lowering, child));
        }

        if (request.restore_name) |name| self.rename(name);

        if (request.restore_initial orelse false) {
            prepare.setLoopInitialScope(frame, false);
            frame.restoreGuardName();
        }

        if (request.activate orelse false) try prepare.enterLoopRepresentation(frame);

        if (request.drain orelse false) {
            std.mem.swap(std.ArrayList(u64), &self.drained, &frame.body.parts);

            self.spans = .{ .parts = self.drained.items, .last = frame.body.last };

            frame.body.clearRetainingCapacity();

            receipt.spans = &self.spans;
        }

        self.cache = lowering.cache.view(Cache);

        return receipt;
    }
    fn bind(self: *@This(), binding: anytype) Lower.Error!void {
        const frame = self.frame;

        frame.parameters.flags = .{
            true,
            binding.remove_state_condition,
            binding.remove_state_step,
            binding.remove_stack_condition,
            binding.remove_stack_step,
        };

        frame.parameters.previous = .{ binding.previous_condition, binding.previous_step };

        self.rename(binding.name);

        if (frame.initial.parameters != .Plain) try prepare.addLoopParameterMembers(frame, binding.add_condition, binding.add_step);
        if (frame.initial.parameters == .Deep) prepare.openLoopParameterContext(frame);
    }
    fn rename(self: *@This(), name: []const u8) void {
        const frame = self.frame;
        const names = frame.lowering.names;

        names[@backingInt(frame.iteration.condition_parameter)] = name;
        names[@backingInt(frame.iteration.parameter)] = name;
    }
} else void;

pub const Mode = enum { reference, value, discard, consume };

pub fn lower(self: *Lower, id: ir.ExprId, iteration: ir.Iteration) Lower.Error!node.ExpressionId {
    return (try lowerMode(self, id, iteration, .reference, null)).?;
}

pub fn lowerValue(self: *Lower, id: ir.ExprId, iteration: ir.Iteration) Lower.Error!node.ExpressionId {
    return (try lowerMode(self, id, iteration, .value, null)).?;
}

pub fn discard(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const value = self.program.expression(id).value;

    if (value != .iteration) return self.expr(id);

    return (try lowerMode(self, id, value.iteration, .discard, null)).?;
}

pub fn consume(self: *Lower, id: ir.ExprId, consumer: Consumer) Lower.Error!?node.ExpressionId {
    return lowerMode(self, id, self.program.expression(id).value.iteration, .consume, consumer);
}

fn lowerMode(self: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?Consumer) Lower.Error!?node.ExpressionId {
    var frame = Frame.create(self, id, iteration, mode, consumer);

    if (!generated) {
        defer frame.restoreSeed();

        return @import("iteration/seed.zig").run(&frame);
    }

    defer frame.release();

    return run(&frame);
}

fn run(frame: *Frame) Lower.Error!?node.ExpressionId {
    const roots = [_]u32{ @backingInt(frame.iteration.condition), @backingInt(frame.iteration.body) };

    return @import("growth.zig").RenewalWorkspace.run(frame, RenewalSource, .{
        .type_id = @fromBackingInt(frame.lowering.program.expressions.types[@backingInt(frame.id)]),
        .roots = &roots,
    }, execute);
}

fn execute(frame: *Frame, temporary: std.mem.Allocator, renewal_source: ?*const RenewalSource) Lower.Error!?node.ExpressionId {
    const Views = std.meta.Child(@FieldType(Input, "parameters"));
    const Index = std.meta.Child(@FieldType(Views, "state"));
    const self = frame.lowering;
    const state_view = self.state_symbols.view(Index);
    const stack_view = self.stack_symbols.view(Index);

    const parameters: Views = .{
        .condition = @backingInt(frame.iteration.condition_parameter),
        .step = @backingInt(frame.iteration.parameter),
        .names = self.names,
        .state = &state_view,
        .stack = &stack_view,
    };

    const previous_spans = self.iteration_spans;

    self.iteration_spans = &frame.body;
    defer self.iteration_spans = previous_spans;

    comptime std.debug.assert(@typeInfo(node.ExpressionId).@"enum".tag_type == u32);

    var execution: Execution = .{ .frame = frame };

    defer execution.drained.deinit(self.workspace);
    defer if (execution.resources_open) execution.resources.pop();

    var scoped_bindings: []const u32 = &.{};
    const previous_bindings = self.scoped_bindings;

    self.scoped_bindings = &scoped_bindings;

    defer {
        self.cache.removeKeys(scoped_bindings);

        self.scoped_bindings = previous_bindings;
    }

    const Ownership = std.meta.Child(@FieldType(Input, "ownership_facts"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Ownership, "types")), self.program.types);

    const ownership: Ownership = .{
        .types = &types,
        .selected = self.state_plan.selected,
        .counts = self.slot_counts,
        .first = self.plan.slot_first,
        .transfers = self.plan.transfers,
    };

    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const conversion = @import("state_value/conversion.zig").Emission;
    const Conversion = std.meta.Child(@FieldType(Input, "conversion"));
    var conversion_types: conversion.Types = undefined;
    var conversion_tables: conversion.Tables = undefined;
    const conversion_source = conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);

    var input: Input = .{
        .dereferenced = null,
        .continuation = null,
        .reply = null,
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .conversion = &.{
            .state = zx.columns.pointer(@FieldType(Conversion, "state"), &conversion_source),
            .layouts = zx.columns.slice(@FieldType(Conversion, "layouts"), self.layout_types),
        },
        .consumer = if (frame.consumer) |consumer| &.{
            .symbol = @backingInt(consumer.symbol),
            .result = @backingInt(consumer.result),
            .result_type = self.program.expressions.types[@backingInt(consumer.result)],
            .layout = consumer.layout,
        } else null,
        .ownership_facts = &ownership,
        .result_queries = zx.columns.slice(@FieldType(Input, "result_queries"), self.state_plan.queries),
        .result_element_storage = self.state_plan.element_storage,
        .state_active = self.state_active,
        .scratch = std.mem.indexOfScalar(u32, self.placement.scratch_loops, @backingInt(frame.id)) != null,
        .id = @backingInt(frame.id),
        .type_id = self.program.expressions.types[@backingInt(frame.id)],
        .initial = @backingInt(frame.iteration.initial),
        .parameters = &parameters,
        .condition = @backingInt(frame.iteration.condition),
        .body = @backingInt(frame.iteration.body),
        .postcondition = frame.iteration.postcondition,
        .discard = frame.mode == .discard,
        .renewal_source = renewal_source,
        .growth_facts = &.{
            .shared = self.shared_types,
            .may_grow = self.may_grow,
            .inline_lists = if (self.iteration_value) |context| context.inline_lists else false,
        },
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .symbol_types = self.program.symbols.types,
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .environment = &.{
            .modules = self.function_modules,
            .self_function = if (self.self_function) |id| @backingInt(id) else null,
            .local_regular = self.local_regular_function,
        },
        .layout_source = &.{
            .state_queries = zx.columns.slice(@FieldType(std.meta.Child(@FieldType(Input, "layout_source")), "state_queries"), self.state_plan.queries),
            .function_inputs = self.program.functions.input_types,
            .function_outputs = self.program.functions.output_types,
            .pure_functions = self.pure_functions,
            .local_functions = self.local_functions,
            .value_functions = self.value_functions,
            .identity_free_functions = self.identity_free_functions,
            .symbol_count = self.program.symbols.count(),
            .mode = @fromBackingInt(@intCast(@backingInt(frame.mode))),
            .fields_allowed = self.loop_fields == null and self.iteration_value == null and self.capture == null,
        },
    };

    const failure = @import("construction/publication.zig").failure;
    var receipt: Receipt = undefined;
    var output = entry.executeIn(temporary, &input) catch |err| return failure(err);

    if (output.dereference orelse false) {
        input.dereferenced = @backingInt(try lower(self, frame.id, frame.iteration));
        output = entry.executeIn(temporary, &input) catch |err| return failure(err);
    }

    while (output.next) |next| {
        receipt = try execution.resolve(next);
        input.continuation = next.continuation;
        input.reply = &receipt;
        output = entry.executeIn(temporary, &input) catch |err| return failure(err);
    }

    return if (output.expression) |expression| @fromBackingInt(expression) else null;
}
