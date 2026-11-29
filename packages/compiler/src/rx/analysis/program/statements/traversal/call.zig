const State = @import("../../statements.zig").TraversalHost.State;
const Error = @import("../../statements.zig").Error;
const ExprId = @import("zx").ir.ExprId;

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
        .OpenLoop => state.loop = try Link.Loop.open(builder, state.call.argument, effect.name.?),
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

pub const Invocation = struct {
    const zx = @import("zx");
    const ir = zx.ir;
    const Module = @import("../../../module.zig");
    const Builder = @import("../../../program.zig").Builder;

    pub const Import = struct {
        const std = @import("std");
        const frontend = @import("frontend");
        const table = frontend.project.artifact.function_table;
        const Nodes = frontend.ArtifactNodes;
        const Range = @typeInfo(@typeInfo(@TypeOf(table.range)).@"fn".return_type.?).error_union.payload;
        const ImportState = @This();

        const Addition = struct {
            tail: ir.FunctionTable,
            range: Range,
            nodes: Nodes,
        };
        id: ir.FunctionId,
        needs_initializers: bool,
        addition: ?Addition = null,
        pub fn prepare(builder: *const Builder, call: *const Module.Call, output: *ImportState) Builder.Error!void {
            const initializers = call.store_initializers;
            const prefix = builder.base_functions;

            if (call.function_id) |id| {
                const reuse = checkShared(builder, call, id);

                if (reuse == .Invalid) return error.InvalidModule;

                output.* = .{ .id = id, .needs_initializers = reuse == .CheckInitializers };

                return;
            }

            const extension = try table.extend(call.callee.functions, prefix, call.callee_suffix, null);
            const first = std.math.add(usize, prefix.count(), builder.functions.count()) catch return error.OutOfMemory;
            const count = std.math.cast(usize, extension.total) orelse return error.OutOfMemory;
            const range = try table.range(first, count, prefix.count(), builder.types.count(), builder.native_modules.count());

            output.* = .{
                .id = @fromBackingInt(range.root),
                .needs_initializers = initializers.len != 0,
                .addition = .{
                    .tail = extension.tail,
                    .range = range,
                    .nodes = .{
                        .allocator = builder.allocator,
                        .types = .{ .identity = range.types },
                        .functions = .{ .range = .{
                            .first = range.first,
                            .count = range.count,
                            .prefix = range.prefix,
                        } },
                        .native_modules = .{ .range = .{ .first = 0, .count = range.native_modules } },
                    },
                },
            };
        }

        pub fn appendTail(self: *ImportState, builder: *Builder) Builder.Error!void {
            const addition = &self.addition.?;

            addition.nodes.appendFunctions(&builder.functions, addition.tail, builder.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);
        }

        pub fn linkInitializers(self: *const ImportState, builder: *Builder, call: *const Module.Call) Builder.Error!void {
            const range: Builder.InitializerRange = if (self.addition) |*addition| .{
                .first = addition.range.first,
                .count = addition.range.count,
                .prefix = addition.range.prefix,
            } else .{ .count = builder.base_functions.count() + builder.functions.count() };

            try builder.mergeInitializers(call.store_initializers, range);
        }

        pub fn appendEntry(self: *ImportState, builder: *Builder, call: *const Module.Call) Builder.Error!void {
            self.addition.?.nodes.appendProgram(&builder.functions, &call.callee, builder.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);
        }

        const generated_functions = @import("rx_options").generated_graph;
        const rule = if (generated_functions) @import("generated_rx_program_check_function") else void;
        const Reuse = if (generated_functions) rule.Output else enum { Invalid, Checked, CheckInitializers };

        fn checkShared(builder: *const Builder, call: *const Module.Call, id: ir.FunctionId) Reuse {
            const actual = &builder.base_functions;
            const expected = &call.callee;
            const initializers = call.store_initializers;
            const verified = builder.checked_initializers;
            const row = @backingInt(id);
            const same_storage = initializers.ptr == verified.ptr;

            if (comptime !generated_functions) {
                if (call.callee_suffix != null or row >= actual.count() or !seedShared(&actual.at(row), expected)) return .Invalid;

                const checked = initializers.len == 0 or (same_storage and initializers.len <= verified.len);

                return if (checked) .Checked else .CheckInitializers;
            }

            const Input = std.meta.Child(rule.Input);
            const Headers = std.meta.Child(@FieldType(Input, "actual"));
            const Header = std.meta.Child(@FieldType(Input, "expected"));
            const Stores = @FieldType(Header, "stores");
            var scratch = std.heap.FixedBufferAllocator.init(&.{});

            const input: Input = .{
                .actual = &.{
                    .files = actual.files,
                    .input_types = actual.input_types,
                    .output_types = actual.output_types,
                    .ownership = std.mem.sliceAsBytes(actual.ownership),
                    .store_modes = std.mem.sliceAsBytes(actual.store_modes),
                    .stores = zx.columns.slice(@FieldType(Headers, "stores"), actual.stores),
                },
                .expected = &.{
                    .file_name = expected.file_name,
                    .input_type = @backingInt(expected.input_type),
                    .output_type = @backingInt(expected.output_type),
                    .ownership = @backingInt(expected.output_ownership),
                    .store_mode = @backingInt(expected.store_mode),
                    .stores = zx.columns.pointer(Stores, &expected.stores),
                },
                .index = row,
                .has_suffix = call.callee_suffix != null,
                .initializers = &.{ .count = initializers.len, .verified = verified.len, .same_storage = same_storage },
            };

            return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch .Invalid;
        }
        fn seedShared(actual: *const ir.Function, expected: *const ir.Program) bool {
            if (actual.input_type != expected.input_type or actual.output_type != expected.output_type or
                actual.output_ownership != expected.output_ownership or actual.store_mode != expected.store_mode or
                actual.stores.count() != expected.stores.count()) return false;

            if (!std.mem.eql(u8, actual.file_name, expected.file_name)) return false;

            for (0..actual.stores.count()) |index| {
                const left = actual.stores.at(index);
                const right = expected.stores.at(index);

                if (!std.mem.eql(u8, left.path, right.path) or left.type_id != right.type_id or
                    left.readable != right.readable or left.writable != right.writable) return false;
            }

            return true;
        }
    };

    const write_call = Link;
    const generated = @import("rx_options").generated_graph;
    const Self = @This();

    call: *const Module.Call,
    argument: ir.ExprId = undefined,
    stores: []u32 = undefined,
    function: Import = undefined,
    pub fn resolveStores(self: *Self, builder: *Builder) Builder.Error!void {
        const slots = self.call.callee.stores;

        if (comptime generated) {
            self.stores = try write_call.prepare(builder, slots.count());

            try @import("../../../program.zig").StoreBindings.write(builder, slots, self.stores);
        } else {
            self.stores = try builder.allocator.alloc(u32, slots.count());

            for (self.stores, 0..) |*mapped, index| mapped.* = try builder.seedStore(slots.at(index));
        }
    }

    pub fn emit(self: *const Self, builder: *Builder) Builder.Error!ir.ExprId {
        if (comptime !generated) {
            if (self.call.loop) |condition| {
                const name = if (condition == .field) "$loop_condition" else "$in";
                var loop = try write_call.Loop.open(builder, self.argument, name);

                switch (condition) {
                    .field => |field| try loop.readField(builder, field),
                    .predicate => |predicate| try loop.readPredicate(builder, predicate),
                }

                return loop.finish(builder, self.function.id, self.stores);
            }
        }

        return write_call.invoke(builder, self.function.id, self.argument, self.call.callee.output_type, self.stores);
    }
};

pub const Link = struct {
    const std = @import("std");
    const zx = @import("zx");
    const ir = zx.ir;
    const Builder = @import("../../../program.zig").Builder;
    const generated = @import("generated_rx_link_call");
    const operands: []const []const u8 = &.{ "call_functions", "call_arguments", "call_store_first", "call_store_count" };

    pub fn invoke(builder: *Builder, function: ir.FunctionId, argument: ir.ExprId, result_type: ir.TypeId, stores: []const u32) Builder.Error!ir.ExprId {
        if (comptime @import("rx_options").generated_graph) return publish(builder, function, argument, result_type, stores.len);

        return builder.seedExpression(.{
            .type_id = result_type,
            .span = builder.expressionSpan(argument),
            .value = .{ .call = .{ .function = function, .argument = argument, .stores = stores } },
        });
    }

    pub fn prepare(builder: *Builder, count: usize) std.mem.Allocator.Error![]u32 {
        const storage = &builder.expressions;

        try storage.reserveHeaders(builder.allocator, 1);
        try storage.reserveColumns(builder.allocator, operands, 1);
        try storage.reserveColumns(builder.allocator, &.{"call_stores"}, count);

        return storage.call_stores.unusedCapacitySlice()[0..count];
    }
    pub fn publish(builder: *Builder, function: ir.FunctionId, argument: ir.ExprId, result_type: ir.TypeId, store_count: usize) Builder.Error!ir.ExprId {
        const storage = &builder.expressions;
        const id: ir.ExprId = @fromBackingInt(@as(u32, @intCast(storage.count())));
        const span = builder.expressionSpan(argument);
        const kind: std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds")) = .Call;
        const Input = std.meta.Child(generated.Input);
        var arena = std.heap.ArenaAllocator.init(builder.allocator);

        defer arena.deinit();

        var bytes: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());

        const input: Input = .{
            .row = &.{
                .metadata = &.{ .type_id = @backingInt(result_type), .span_start = span.start, .span_end = span.end },
                .kind = @backingInt(kind),
                .payload = @intCast(storage.call_functions.items.len),
            },
            .operands = &.{
                .function_id = @backingInt(function),
                .argument = @backingInt(argument),
                .stores = &.{
                    .first = @intCast(storage.call_stores.items.len),
                    .count = store_count,
                },
            },
        };

        const output = zx.columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.IndexOutOfBounds, error.IntegerOverflow => return error.InvalidModule,
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        storage.call_functions.appendAssumeCapacity(output.operands.function_id);
        storage.call_arguments.appendAssumeCapacity(output.operands.argument);
        storage.call_store_first.appendAssumeCapacity(output.operands.stores.first);
        storage.call_store_count.appendAssumeCapacity(output.operands.stores.count);
        storage.call_stores.items.len += output.operands.stores.count;

        const row = output.row;

        _ = storage.appendHeader(@fromBackingInt(@intCast(row.kind)), row.payload, @fromBackingInt(row.type_id), .{
            .start = @intCast(row.start),
            .end = @intCast(row.end),
        });

        return id;
    }
    pub const Loop = struct {
        initial: ir.ExprId,
        span: zx.Span,
        state_type: ir.TypeId,
        condition_parameter: ir.SymbolId,
        condition_reference: ir.ExprId,
        step: ir.SymbolId,
        step_reference: ir.ExprId,
        condition: ir.ExprId = undefined,
        pub fn open(builder: *Builder, initial: ir.ExprId, condition_name: []const u8) Builder.Error!Loop {
            const span = builder.expressionSpan(initial);
            const state_type = builder.expressionType(initial);
            const condition = try parameter(builder, condition_name, state_type, span);
            const step = try parameter(builder, "$loop_state", state_type, span);

            return .{
                .initial = initial,
                .span = span,
                .state_type = state_type,
                .condition_parameter = condition.symbol,
                .condition_reference = condition.reference,
                .step = step.symbol,
                .step_reference = step.reference,
            };
        }

        pub fn readField(self: *Loop, builder: *Builder, field: u32) Builder.Error!void {
            self.condition = try builder.seedExpression(.{
                .type_id = @import("frontend").types.scalarId(.bool),
                .span = self.span,
                .value = .{ .field = .{ .target = self.condition_reference, .index = field } },
            });
        }

        pub fn readPredicate(self: *Loop, builder: *Builder, predicate: *const ir.Program) Builder.Error!void {
            self.condition = try inlineCondition(builder, predicate, self.condition_parameter);
        }

        pub fn finish(self: *const Loop, builder: *Builder, function: ir.FunctionId, stores: []const u32) Builder.Error!ir.ExprId {
            const span = self.span;
            const state_type = self.state_type;

            try builder.expressions.reserveHeaders(builder.allocator, 1);

            const updated = try invoke(builder, function, self.step_reference, state_type, stores);
            const next = try builder.symbol("$loop_state", state_type, span);
            const result = try reference(builder, next, state_type, span);
            const bindings = try builder.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = next, .value = updated }});
            const body = try builder.seedExpression(.{ .type_id = state_type, .span = span, .value = .{ .scope = .{ .bindings = bindings, .result = result } } });

            return builder.seedExpression(.{
                .type_id = state_type,
                .span = span,
                .value = .{ .iteration = .{
                    .initial = self.initial,
                    .condition_parameter = self.condition_parameter,
                    .parameter = self.step,
                    .condition = self.condition,
                    .body = body,
                    .postcondition = false,
                } },
            });
        }
    };

    fn inlineCondition(builder: *Builder, predicate: *const ir.Program, symbol: ir.SymbolId) Builder.Error!ir.ExprId {
        const previous = builder.bindings;
        var active = [_]ir.SymbolId{symbol};

        builder.bindings = @TypeOf(builder.bindings).initBuffer(&active);
        builder.bindings.items.len = active.len;
        defer builder.bindings = previous;

        return @import("../../linking/host.zig").inlineValue(builder, predicate.*, false);
    }
    fn parameter(builder: *Builder, name: []const u8, state_type: ir.TypeId, span: zx.Span) Builder.Error!struct { symbol: ir.SymbolId, reference: ir.ExprId } {
        const symbol = try builder.symbol(name, state_type, span);

        builder.symbols.ownership.items[@backingInt(symbol)] = .Borrowed;

        return .{ .symbol = symbol, .reference = try reference(builder, symbol, state_type, span) };
    }

    fn reference(builder: *Builder, symbol: ir.SymbolId, state_type: ir.TypeId, span: zx.Span) Builder.Error!ir.ExprId {
        return builder.seedExpression(.{ .type_id = state_type, .span = span, .value = .{ .reference = symbol } });
    }
};
