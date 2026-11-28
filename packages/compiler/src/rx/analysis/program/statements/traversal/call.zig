const Invocation = @import("../invocation.zig");
const State = @import("host.zig").State;
const Error = @import("../../statements.zig").Error;
const ExprId = @import("zx").ir.ExprId;
const emit = @import("../../linking/call/host.zig");

pub fn apply(state: *State, effect: anytype, reply: anytype) Error!void {
    const statements = state.statements;
    const builder = statements.builder;

    switch (effect.step) {
        .PrepareCall => {
            const call = prepare(state, effect.item.?);

            if (call.input_omitted) {
                const span = call.argument.symbols.at(0).span;
                reply.argument_start = span.start;
                reply.argument_end = span.end;
            }

            reply.explicit_input = !call.input_omitted;
            reply.loop_call = call.loop != null;
            reply.field_condition = if (call.loop) |condition| condition == .field else false;
        },
        .BindGetters => try statements.bindGetters(state.writer, state.call.call),
        .EvaluateArgument => state.call.argument = try statements.evaluateArgument(state.call.call),
        .CreateUnit => {
            const unit = effect.unit.?;
            const storage = &builder.expressions;

            try storage.reserveHeaders(builder.allocator, 1);

            state.call.argument = @fromBackingInt(storage.appendHeader(
                @fromBackingInt(@backingInt(unit.kind)),
                unit.payload,
                @fromBackingInt(unit.type_id),
                .{ .start = @intCast(unit.start), .end = @intCast(unit.end) },
            ));
        },
        .ResolveStores => {
            statements.restoreBindings(state.call_binding_count);

            try state.call.resolveStores(builder);
        },
        .PrepareImport => {
            const function = &state.call.function;

            try Invocation.Import.prepare(builder, state.call.call, function);

            reply.addition = function.addition != null;
            reply.needs_initializers = function.needs_initializers;
        },
        .AppendTail => try state.call.function.appendTail(builder),
        .LinkInitializers => try state.call.function.linkInitializers(builder, state.call.call),
        .AppendEntry => try state.call.function.appendEntry(builder, state.call.call),
        .EmitCall => reply.id = @backingInt(try state.call.emit(builder)),
        .OpenLoop => state.loop = try emit.Loop.open(builder, state.call.argument, effect.name.?),
        .FieldCondition => try state.loop.readField(builder, state.call.call.loop.?.field),
        .PredicateCondition => try state.loop.readPredicate(builder, state.call.call.loop.?.predicate),
        .EmitLoop => reply.id = @backingInt(try state.loop.finish(builder, state.call.function.id, state.call.stores)),
        .RegisterResult => reply.optional_id = try registerResult(state, effect.value.?, effect.parallel.?),
        else => unreachable,
    }
}

fn prepare(state: *State, item: u32) *const @import("../../../module.zig").Call {
    const call = &state.statements.calls[item];

    state.call = .{ .call = call };
    state.call_binding_count = state.statements.builder.bindings.items.len;

    return call;
}

fn registerResult(state: *State, value: u32, parallel: bool) Error!?u32 {
    const call = state.call.call;
    const name = call.out orelse return null;
    const builder = state.statements.builder;
    const id = @as(ExprId, @fromBackingInt(value));
    const output = if (parallel) builder.expressionType(id) else call.callee.output_type;

    return @backingInt(try builder.symbol(name, output, builder.expressionSpan(id)));
}
