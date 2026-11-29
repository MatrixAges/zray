const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub const Consumer = struct { symbol: ir.SymbolId, result: ir.ExprId, layout: bool = false };

pub fn lower(self: *Lower, symbol: ir.SymbolId, value: ir.ExprId, result: ir.ExprId, layout: bool) Lower.Error!?node.ExpressionId {
    return @import("iteration_consumer/seed.zig").lower(self, symbol, value, result, layout);
}

pub fn projection(program: ir.Program, result: ir.ExprId, symbol: ir.SymbolId) bool {
    if (!@import("genz_options").generated_analysis) return @import("iteration_consumer/seed.zig").projection(program, result, symbol);

    return Policy.projection(&program, result, symbol);
}

pub fn independent(program: ir.Program, id: ir.ExprId, symbol: ir.SymbolId) bool {
    if (!@import("genz_options").generated_analysis) return @import("iteration_consumer/seed.zig").independent(program, id, symbol);

    return Policy.independent(&program, id, symbol);
}

pub fn read(self: *Lower, consumer: Consumer, id: ir.ExprId, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (@import("genz_options").generated_analysis) return Execution.read(self, consumer.symbol, id, state);

    return readSeed(self, consumer, id, state);
}

fn readSeed(self: *Lower, consumer: Consumer, id: ir.ExprId, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    const expression = self.program.expression(id);

    return switch (expression.value) {
        .reference => |symbol| if (symbol == consumer.symbol) state else unreachable,
        .field, .tuple_field => |field| value: {
            const target = try readSeed(self, consumer, field.target, state);
            const type_id = self.program.expression(field.target).type_id;
            const kind = self.program.typeOf(type_id);
            const name = if (expression.value == .field) kind.object.at(field.index).name else try std.fmt.allocPrint(self.allocator, "{d}", .{field.index});
            const projected = try self.field(target, name);

            if (!self.state_active or self.state_plan.represented(self.program, type_id)) break :value projected;

            break :value fromAbi(self, expression.type_id, projected);
        },
        .index => |item| value: {
            const projected = try @import("intrinsics/seed.zig").index(self, try @import("state_value/list.zig").items(self, self.program.expression(item.target).type_id, try readSeed(self, consumer, item.target, state)), try self.expr(item.index));

            if (!self.state_active or !self.state_plan.represented(self.program, expression.type_id)) break :value projected;

            break :value @import("state_value/element_emission.zig").Elements.expression(self, self.program.expression(item.target).type_id, projected);
        },
        .length => |child| self.cast(try self.typeExpr(expression.type_id), try self.field(try @import("state_value/list.zig").items(self, self.program.expression(child).type_id, try readSeed(self, consumer, child, state)), "len")),
        else => unreachable,
    };
}

fn fromAbi(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!self.state_plan.represented(self.program, id)) return value;
    if (self.program.typeOf(id) == .list and !@import("state_value/element_emission.zig").Elements.inlineStored(self, id)) return @import("state_value/list.zig").borrowed(self, id, value);

    return @import("state_value/conversion.zig").read(self, id, value);
}

pub fn Continuation(comptime Store: type) type {
    return struct {
        const State = std.meta.Child(Store);

        state: State = .{
            .attempt = null,
            .root = null,
            .store_mode = .orchestration,
            .store_count = 0,
            .capture = false,
            .count = 0,
            .metadata = &.{},
            .keys = &.{},
            .values = &.{},
        },
        pub fn commit(self: *@This(), lowering: *Lower, pending: Store) Lower.Error!Store {
            if (pending.attempt) |attempt| {
                const iteration: ir.ExprId = @fromBackingInt(attempt.value);

                const selected: Consumer = .{
                    .symbol = @fromBackingInt(attempt.symbol),
                    .result = @fromBackingInt(attempt.result),
                    .layout = attempt.layout and attempt.mode != .Scalar,
                };

                const next = if (attempt.mode == .Simd)
                    try Execution.simd(lowering, iteration, selected)
                else
                    try @import("iteration.zig").consume(lowering, iteration, selected);

                self.state.root = if (next) |id| @backingInt(id) else null;
            } else {
                const cache = &lowering.cache.state;
                self.state.count = cache.count;
                self.state.metadata = cache.metadata.items;
                self.state.keys = cache.keys.items;
                self.state.values = cache.values.items;
                self.state.store_mode = @fromBackingInt(@backingInt(lowering.program.store_mode));
                self.state.store_count = lowering.program.stores.count();
                self.state.capture = lowering.capture != null;
            }

            return &self.state;
        }
    };
}

pub const Execution = struct {
    const zx = @import("zx");
    const publication = @import("construction/publication.zig");
    const reader = @import("generated_consumer_read");
    const ReadInput = std.meta.Child(reader.Input);
    const ReadSource = std.meta.Child(@FieldType(ReadInput, "source"));

    const SimdHost = struct {
        lowering: *Lower,
        pub fn commit(self: SimdHost, pending: anytype) Lower.Error!void {
            const state = pending.store_0 orelse return;

            try publication.commitFragment(self.lowering, state);
        }
    };
    fn simd(self: *Lower, id: ir.ExprId, consumer: Consumer) Lower.Error!?node.ExpressionId {
        const entry = @import("generated_execute_simd");
        const Input = std.meta.Child(entry.Input);
        const Analysis = std.meta.Child(@FieldType(Input, "analysis"));
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        const owner = scratch.allocator();
        const program: *const ir.Program = &self.program;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Analysis, "types")), program.types);
        const result_type = program.expressions.types[@backingInt(id)];

        const analysis: Analysis = .{
            .types = &types,
            .expressions = zx.columns.pointer(@FieldType(Analysis, "expressions"), &program.expressions),
            .subject = @backingInt(id),
            .consumer = &.{ .symbol = @backingInt(consumer.symbol), .result = @backingInt(consumer.result) },
        };

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .analysis = &analysis,
            .result_type = result_type,
            .list_selection = &.{
                .active = self.state_active,
                .chosen = self.state_active and self.state_plan.selected[result_type],
                .kind = if (self.state_active) program.types.kinds[result_type] else 0,
            },
        };

        const result = entry.executeIn(owner, &input, SimdHost{ .lowering = self }) catch |err| return publication.failure(err);

        return if (result) |value| @fromBackingInt(value) else null;
    }
    fn read(self: *Lower, symbol: ir.SymbolId, root: ir.ExprId, state: node.ExpressionId) Lower.Error!node.ExpressionId {
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var storage: [1024]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&storage, arena.allocator());

        defer arena.deinit();

        const program: *const ir.Program = &self.program;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(ReadSource, "types")), program.types);

        const source: ReadSource = .{
            .table = zx.columns.pointer(@FieldType(ReadSource, "table"), &program.expressions),
            .types = &types,
            .selected = self.state_plan.selected,
            .queries = zx.columns.slice(@FieldType(ReadSource, "queries"), self.state_plan.queries),
            .element_storage = self.state_plan.element_storage,
            .active = self.state_active,
            .root = @backingInt(root),
            .symbol = @backingInt(symbol),
        };

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: ReadInput = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .source = &source,
            .state = @backingInt(state),
        };

        const output = reader.executeIn(scratch.allocator(), &input) catch |err| return publication.failure(err);

        return @fromBackingInt(output);
    }
};

pub const Policy = struct {
    const zx = @import("zx");

    pub fn projection(program: *const ir.Program, result: ir.ExprId, symbol: ir.SymbolId) bool {
        const query = @import("generated_consumer_projection");
        const Arguments = std.meta.Child(query.Input);

        const input: Arguments = .{
            zx.columns.pointer(@FieldType(Arguments, "0"), &program.expressions),
            @backingInt(symbol),
            @backingInt(result),
        };

        return invoke(query, &input);
    }

    pub fn independent(program: *const ir.Program, id: ir.ExprId, symbol: ir.SymbolId) bool {
        const query = @import("generated_consumer_independent");
        const Arguments = std.meta.Child(query.Input);

        const input: Arguments = .{
            .table = zx.columns.pointer(@FieldType(Arguments, "table"), &program.expressions),
            .id = @backingInt(id),
            .symbol = @backingInt(symbol),
        };

        return invoke(query, &input);
    }
    fn invoke(comptime query: type, input: anytype) bool {
        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        return query.executeIn(fixed.allocator(), input) catch @panic("invalid iteration consumer projection");
    }
};
