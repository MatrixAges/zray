const std = @import("std");
const AstWriterStorage = @import("construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
pub const Consumer = struct { symbol: ir.SymbolId, result: ir.ExprId, layout: bool = false };
const Frame = @import("iteration/execution/frame.zig");
const prepare = @import("iteration/execution/frame.zig").Preparation;
const entry = zx.facade.Operation(@import("generated_execution_genz_heavy_facade"), "LowerLoop", "lower_loop");
const Input = zx.facade.DerefOne(entry.Input);
const RenewalSource = zx.facade.DerefOptionalField(Input, "renewal_source");
const Receipt = zx.facade.DerefOptionalField(Input, "reply");
const Request = zx.facade.DerefOptionalField(entry.Output, "next");
const Cache = zx.facade.DerefField(Receipt, "cache");
pub const Initial = zx.facade.DerefOptionalField(Request, "begin");
pub const Projection = zx.facade.DerefOptionalField(Request, "fields");

const Execution = struct {
    const Resources = @import("iteration_value/root.zig").Resources;
    const Snapshot = zx.facade.DerefOptionalField(Receipt, "spans");

    frame: *Frame,
    drained: std.ArrayList(u64) = .empty,
    spans: Snapshot = undefined,
    cache: Cache = undefined,
    resources: Resources = undefined,
    resources_open: bool = false,
    string_appends: ?Lower.StringAppendLoop = null,
    fn resolve(self: *@This(), request: anytype) Lower.Error!Receipt {
        const frame = self.frame;
        const lowering = frame.lowering;

        if (request.begin) |plan| {
            frame.initial = zx.facade.val(plan);
            frame.context = .{ .lowering = lowering, .declarations = &frame.body, .inline_lists = plan.buffered, .symbols = .{ .allocator = lowering.allocator }, .cache = .{ .allocator = lowering.allocator } };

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

        if (request.fields) |fields| frame.fields = zx.facade.val(fields);
        if (request.parameters) |binding| try self.bind(binding);
        if (request.rename) |name| self.rename(name);

        if (request.update) |scope| {
            if (scope.projected) |projected| {
                frame.openUpdate(if (projected) .Projected else .Ordinary, scope.delayed);
            } else {
                frame.restoreUpdate();
            }
        }

        var receipt: Receipt = .{ .cache = undefined, .expression = null, .in_place = null, .spans = null };

        if (request.child) |child| {
            const eligible_step =
                frame.step_scope == .Ordinary and
                frame.fields == null and
                frame.initial.parameters == .State and
                lowering.iteration_value == null and
                lowering.loop_fields == null and
                child.id == @backingInt(frame.iteration.body) and
                lowering.program.expressions.kinds[@intCast(child.id)] == .Scope;

            const prev_loop_sym = lowering.loop_state_symbol;
            const prev_loop_in_place = lowering.loop_state_in_place;
            const prev_string_appends = lowering.string_appends;

            if (eligible_step and self.string_appends == null) {
                self.string_appends = try prepareStringAppend(lowering, frame);
            }

            defer {
                lowering.loop_state_symbol = prev_loop_sym;
                lowering.loop_state_in_place = prev_loop_in_place;
                lowering.string_appends = prev_string_appends;
            }

            lowering.loop_state_symbol = if (eligible_step) @backingInt(frame.iteration.parameter) else null;
            lowering.loop_state_in_place = false;
            lowering.string_appends = if (eligible_step and self.string_appends != null) &self.string_appends.? else prev_string_appends;
            receipt.expression = @backingInt(try @import("expressions/operand.zig").lower(lowering, child));
            receipt.in_place = if (eligible_step) lowering.loop_state_in_place else null;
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

            receipt.spans = zx.facade.ref(@FieldType(Receipt, "spans"), &self.spans);
        }

        self.cache = lowering.cache.view(Cache);
        receipt.cache = zx.facade.ref(@FieldType(Receipt, "cache"), &self.cache);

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

        const cond_idx = @backingInt(frame.iteration.condition_parameter);
        const step_idx = @backingInt(frame.iteration.parameter);

        frame.parameters.mutable = .{
            if (cond_idx < frame.lowering.mutable_symbols.len) frame.lowering.mutable_symbols[cond_idx] else false,
            if (step_idx < frame.lowering.mutable_symbols.len) frame.lowering.mutable_symbols[step_idx] else false,
        };

        if (cond_idx < frame.lowering.mutable_symbols.len) frame.lowering.mutable_symbols[cond_idx] = true;
        if (step_idx < frame.lowering.mutable_symbols.len) frame.lowering.mutable_symbols[step_idx] = true;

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
};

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
    const Views = zx.facade.DerefField(Input, "parameters");
    const Index = zx.facade.DerefField(Views, "state");
    const self = frame.lowering;
    const state_view = self.state_symbols.view(Index);
    const stack_view = self.stack_symbols.view(Index);

    const parameters: Views = .{
        .condition = @backingInt(frame.iteration.condition_parameter),
        .step = @backingInt(frame.iteration.parameter),
        .names = self.names,
        .state = zx.facade.ref(@FieldType(Views, "state"), &state_view),
        .stack = zx.facade.ref(@FieldType(Views, "stack"), &stack_view),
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

    const Ownership = zx.facade.DerefField(Input, "ownership_facts");
    const types = ir.TypeTable.borrow(zx.facade.DerefField(Ownership, "types"), self.program.types);

    const ownership: Ownership = .{
        .types = zx.facade.ref(@FieldType(Ownership, "types"), &types),
        .selected = self.state_plan.selected,
        .counts = self.slot_counts,
        .first = self.plan.slot_first,
        .transfers = self.plan.transfers,
    };

    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const conversion = @import("state_value/conversion.zig").Emission;
    const Conversion = zx.facade.DerefField(Input, "conversion");
    const ConsumerIn = zx.facade.DerefOptionalField(Input, "consumer");
    const GrowthFacts = zx.facade.DerefField(Input, "growth_facts");
    const Environment = zx.facade.DerefField(Input, "environment");
    const LayoutSource = zx.facade.DerefField(Input, "layout_source");
    var conversion_types: conversion.Types = undefined;
    var conversion_tables: conversion.Tables = undefined;
    const conversion_source = conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);

    const conversion_val: Conversion = .{
        .state = zx.columns.pointer(@FieldType(Conversion, "state"), &conversion_source),
        .layouts = zx.columns.slice(@FieldType(Conversion, "layouts"), self.layout_types),
    };

    const consumer_val: ConsumerIn = if (frame.consumer) |consumer| .{
        .symbol = @backingInt(consumer.symbol),
        .result = @backingInt(consumer.result),
        .result_type = self.program.expressions.types[@backingInt(consumer.result)],
        .layout = consumer.layout,
    } else undefined;

    const growth_facts_val: GrowthFacts = .{
        .shared = self.shared_types,
        .may_grow = self.may_grow,
        .inline_lists = if (self.iteration_value) |context| context.inline_lists else false,
    };

    const env_val: Environment = .{
        .modules = self.function_modules,
        .self_function = if (self.self_function) |id| @backingInt(id) else null,
        .local_regular = self.local_regular_function,
    };

    const layout_source_val: LayoutSource = .{
        .state_queries = zx.columns.slice(@FieldType(LayoutSource, "state_queries"), self.state_plan.queries),
        .function_inputs = self.program.functions.input_types,
        .function_outputs = self.program.functions.output_types,
        .pure_functions = self.pure_functions,
        .local_functions = self.local_functions,
        .value_functions = self.value_functions,
        .identity_free_functions = self.identity_free_functions,
        .symbol_count = self.program.symbols.count(),
        .mode = @fromBackingInt(@intCast(@backingInt(frame.mode))),
        .fields_allowed = self.loop_fields == null and self.iteration_value == null and self.capture == null,
    };

    var input: Input = .{
        .dereferenced = null,
        .continuation = null,
        .reply = null,
        .frame = @ptrCast(self),
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .conversion = zx.facade.ref(@FieldType(Input, "conversion"), &conversion_val),
        .consumer = if (frame.consumer != null) zx.facade.ref(@FieldType(Input, "consumer"), &consumer_val) else null,
        .ownership_facts = zx.facade.ref(@FieldType(Input, "ownership_facts"), &ownership),
        .result_queries = zx.columns.slice(@FieldType(Input, "result_queries"), self.state_plan.queries),
        .result_element_storage = self.state_plan.element_storage,
        .state_active = self.state_active,
        .scratch = std.mem.indexOfScalar(u32, self.placement.scratch_loops, @backingInt(frame.id)) != null,
        .id = @backingInt(frame.id),
        .type_id = self.program.expressions.types[@backingInt(frame.id)],
        .initial = @backingInt(frame.iteration.initial),
        .parameters = zx.facade.ref(@FieldType(Input, "parameters"), &parameters),
        .condition = @backingInt(frame.iteration.condition),
        .body = @backingInt(frame.iteration.body),
        .postcondition = frame.iteration.postcondition,
        .discard = frame.mode == .discard,
        .renewal_source = if (renewal_source) |rs| zx.facade.ref(@FieldType(Input, "renewal_source"), rs) else null,
        .growth_facts = zx.facade.ref(@FieldType(Input, "growth_facts"), &growth_facts_val),
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .symbol_types = self.program.symbols.types,
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .environment = zx.facade.ref(@FieldType(Input, "environment"), &env_val),
        .layout_source = zx.facade.ref(@FieldType(Input, "layout_source"), &layout_source_val),
    };

    const failure = @import("construction/publication.zig").failure;
    var receipt: Receipt = undefined;
    var output = entry.executeCanonical(temporary, input) catch |err| return failure(err);

    if (output.dereference orelse false) {
        input.dereferenced = @backingInt(try lower(self, frame.id, frame.iteration));
        output = entry.executeCanonical(temporary, input) catch |err| return failure(err);
    }

    while (output.next) |next| {
        receipt = try execution.resolve(next);
        input.continuation = next.continuation;
        input.reply = zx.facade.ref(@FieldType(Input, "reply"), &receipt);
        output = entry.executeCanonical(temporary, input) catch |err| return failure(err);
    }

    const expr_id = output.expression orelse return null;

    if (execution.string_appends) |*active| if (active.used) {
        return try wrapStringAppend(self, active, @fromBackingInt(expr_id));
    };

    return @fromBackingInt(expr_id);
}

fn prepareStringAppend(lowering: *Lower, frame: *const Frame) Lower.Error!?Lower.StringAppendLoop {
    const fn_entry = @import("generated_genz_exports").string_append_analyze_loop;
    const Param = @typeInfo(@TypeOf(fn_entry)).@"fn".param_types[1].?;
    const InputView = zx.facade.DerefOne(Param);
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);

    defer scratch.deinit();

    const types = ir.TypeTable.borrow(zx.facade.DerefField(InputView, "types"), lowering.program.types);
    const symbols = zx.columns.borrow(zx.facade.DerefField(InputView, "symbols"), @as(*const @TypeOf(lowering.program.symbols), &lowering.program.symbols));
    const expressions = zx.columns.borrow(zx.facade.DerefField(InputView, "expressions"), @as(*const ir.ExpressionTable, &lowering.program.expressions));
    const input_val: InputView = .{ .types = zx.facade.ref(@FieldType(InputView, "types"), &types), .symbols = zx.facade.ref(@FieldType(InputView, "symbols"), &symbols), .expressions = zx.facade.ref(@FieldType(InputView, "expressions"), &expressions), .expr_id = @backingInt(frame.id) };
    const analyzed = (fn_entry(scratch.allocator(), zx.facade.ref(Param, &input_val)) catch |err| return @import("construction/publication.zig").failure(err)) orelse return null;
    const matches = try lowering.allocator.alloc(Lower.StringAppendMatch, analyzed.matches.len);

    for (analyzed.matches, matches) |src, *dst| dst.* = .{ .template_expr = src.template_expr, .field_index = src.field_index, .buf_slot = src.buf_slot, .first_non_empty = src.first_non_empty };

    const buf_names = try lowering.allocator.alloc([]const u8, analyzed.slots.len);
    const init_names = try lowering.allocator.alloc([]const u8, analyzed.slots.len);

    for (0..analyzed.slots.len) |slot| {
        const suffix = lowering.serial;
        lowering.serial += 1;
        buf_names[slot] = try std.fmt.allocPrint(lowering.allocator, "zx_str_buf_{d}", .{suffix});
        init_names[slot] = try std.fmt.allocPrint(lowering.allocator, "zx_str_init_{d}", .{suffix});
    }

    return .{ .state_symbol = @backingInt(frame.iteration.parameter), .buf_names = buf_names, .init_names = init_names, .matches = matches, .parent = lowering.string_appends };
}

fn wrapStringAppend(self: *Lower, active: *const Lower.StringAppendLoop, loop_expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    const fn_entry = @import("generated_genz_exports").string_append_wrap_buffers;
    const Param = @typeInfo(@TypeOf(fn_entry)).@"fn".param_types[1].?;
    const InputView = zx.facade.DerefOne(Param);
    const publication = @import("construction/publication.zig");
    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    const origin = publication.snapshot(zx.facade.DerefField(InputView, "origin"), self);
    const input_val: InputView = .{ .origin = zx.facade.ref(@FieldType(InputView, "origin"), &origin), .shared_types = self.shared_types, .buf_names = active.buf_names, .init_names = active.init_names, .loop_expr = @backingInt(loop_expr) };
    const out = fn_entry(scratch.allocator(), zx.facade.ref(Param, &input_val)) catch |err| return publication.failure(err);

    return publication.appendAstFragment(self, out);
}
