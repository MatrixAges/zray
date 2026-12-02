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
const Representation = if (generated) std.meta.Child(Store("store_0")) else void;
pub const Initial = if (generated) std.meta.Child(std.meta.Child(@FieldType(Representation, "initial_plan"))) else void;
pub const Projection = if (generated) std.meta.Child(@typeInfo(@FieldType(std.meta.Child(Store("store_2")), "fields")).optional.child) else Frame.SeedProjection;

fn Store(comptime field: []const u8) type {
    return std.meta.Child(@FieldType(entry.zx_pending, field));
}

const StoreHost = if (generated) struct {
    const State = std.meta.Child(Store("store_2"));
    const Cache = std.meta.Child(@typeInfo(@FieldType(State, "fields_cache")).optional.child);

    frame: *Frame,
    store_2: *Store("store_2"),
    store_3: *Store("store_3"),
    drained_parts: std.ArrayList(u64) = .empty,
    span_state: State = undefined,
    cache_state: State = undefined,
    fields_cache: Cache = undefined,
    projection_keys: []const u32 = &.{},
    resources: @import("iteration_value/root.zig").Resources = undefined,
    resources_open: bool = false,
    pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
        const frame = self.frame;

        if (pending.store_1) |next| {
            if (next.guard_name) |name| {
                const slot = &frame.lowering.names[@backingInt(frame.iteration.condition_parameter)];

                frame.guard_name = slot.*;
                slot.* = name;
                frame.initial_scope = @import("state_value/root.zig").Scope.activate(frame.lowering, .Iteration, .{ .iteration_value = null });
            } else {
                prepare.setLoopInitialScope(frame, next.active);
                frame.restoreGuardName();
            }
        }

        if (pending.store_0) |next| {
            if (next.initial_plan) |plan| {
                frame.initial = plan.*;
                frame.type_id = @fromBackingInt(frame.lowering.program.expressions.types[@backingInt(frame.id)]);
                frame.context = .{ .lowering = frame.lowering, .declarations = &frame.body, .inline_lists = plan.buffered };

                self.resources.push(&frame.context);

                self.resources_open = true;
            } else if (next.active) {
                try prepare.enterLoopRepresentation(frame);
            }
        }

        if (pending.store_2) |next| {
            if (next.prepare_fields orelse false) {
                self.fields_cache = frame.lowering.cache.view(Cache);
                self.cache_state = next.*;
                self.cache_state.prepare_fields = null;
                self.cache_state.fields_cache = &self.fields_cache;
                self.store_2.* = &self.cache_state;
            } else if (next.publication) |publication| {
                const target = &frame.body;
                self.span_state = next.*;
                self.span_state.publication = null;

                if (publication.drain orelse false) {
                    std.mem.swap(std.ArrayList(u64), &self.drained_parts, &target.parts);

                    self.span_state.parts = self.drained_parts.items;
                    self.span_state.last = target.last;

                    target.clearRetainingCapacity();
                } else {
                    const unpackSpan = @import("construction/publication.zig").unpackSpan;

                    for (publication.spans) |span| try target.append(unpackSpan(span));
                    if (publication.last) |span| try target.append(unpackSpan(span));
                }

                self.store_2.* = &self.span_state;
            } else {
                if (next.fields) |fields| frame.fields = fields;

                self.store_2.* = next;
            }
        }

        if (pending.store_3) |next| {
            if (next.projections) |keys| {
                if (keys.len == 0) frame.lowering.cache.removeKeys(self.projection_keys);

                self.projection_keys = keys;
            }

            self.store_3.* = next;
        }

        if (pending.store_4) |next| {
            try frame.lowering.cache.put(frame.lowering.allocator, @fromBackingInt(next.id), @fromBackingInt(next.value));
        }

        if (pending.store_5) |next| {
            frame.parameters.flags = .{
                next.active,
                next.remove_state_condition,
                next.remove_state_step,
                next.remove_stack_condition,
                next.remove_stack_step,
            };

            frame.parameters.previous = .{ next.previous_condition, next.previous_step };

            self.rename(next.name);

            if (frame.initial.parameters != .Plain) {
                try prepare.addLoopParameterMembers(frame, next.add_condition, next.add_step);
            }

            if (frame.initial.parameters == .Deep) prepare.openLoopParameterContext(frame);
        }

        if (pending.store_6) |next| {
            if (next.name) |name| self.rename(name);
        }

        if (pending.store_7) |next| {
            if (next.projected) |projected| {
                frame.openUpdate(if (projected) .Projected else .Ordinary, next.delayed);
            } else {
                frame.restoreUpdate();
            }
        }

        inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
            if (comptime @hasField(std.meta.Child(std.meta.Child(@FieldType(@TypeOf(pending), slot))), "variant")) {
                if (@field(pending, slot)) |request| {
                    try frame.lowering.function_requests.add(frame.lowering.allocator, @fromBackingInt(request.id), @enumFromInt(request.variant));
                }
            }
        }
    }
    fn rename(self: @This(), name: []const u8) void {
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

    comptime std.debug.assert(@typeInfo(node.ExpressionId).@"enum".tag_type == u32);

    var state: Store("store_2") = &std.mem.zeroes(std.meta.Child(Store("store_2")));
    var history: Store("store_3") = &std.mem.zeroes(std.meta.Child(Store("store_3")));
    var host: StoreHost = .{ .frame = frame, .store_2 = &state, .store_3 = &history };

    defer host.drained_parts.deinit(self.workspace);
    defer if (host.resources_open) host.resources.pop();
    defer self.cache.removeKeys(host.projection_keys);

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

    const input: Input = .{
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

    const output = entry.executeIn(temporary, &input, &host) catch |err| return @import("construction/publication.zig").failure(err);

    return if (output.expression) |expression| @fromBackingInt(expression) else null;
}
