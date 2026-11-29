const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub const Consumer = struct { symbol: ir.SymbolId, result: ir.ExprId, layout: bool = false };

pub fn lower(self: *Lower, symbol: ir.SymbolId, value: ir.ExprId, result: ir.ExprId, layout: bool) Lower.Error!?node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("iteration_consumer/seed.zig").lower(self, symbol, value, result, layout);

    return Execution.lower(self, .{ .symbol = symbol, .result = result, .layout = layout }, value);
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
            const projected = try @import("intrinsics.zig").index(self, try @import("state_value/list.zig").items(self, self.program.expression(item.target).type_id, try readSeed(self, consumer, item.target, state)), try self.expr(item.index));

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

pub const Execution = struct {
    const zx = @import("zx");
    const publication = @import("construction/publication.zig");
    const entry = @import("generated_lower_loop_consumer");
    const reader = @import("generated_consumer_read");
    const ReadInput = std.meta.Child(reader.Input);
    const ReadSource = std.meta.Child(@FieldType(ReadInput, "source"));
    const Input = std.meta.Child(entry.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const Facts = std.meta.Child(@FieldType(Input, "facts"));
    const Cache = std.meta.Child(@FieldType(Facts, "cache"));
    const Phase = @FieldType(Input, "phase");
    const Output = std.meta.Child(entry.Output);

    pub fn lower(self: *Lower, selected: Consumer, iteration: ir.ExprId) Lower.Error!?node.ExpressionId {
        const program: *const ir.Program = &self.program;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "types")), program.types);

        const source: Source = .{
            .types = &types,
            .table = zx.columns.pointer(@FieldType(Source, "table"), &program.expressions),
            .symbol = @backingInt(selected.symbol),
            .value = @backingInt(iteration),
            .result = @backingInt(selected.result),
        };

        var phase: Phase = .Initial;

        while (true) {
            const output = try decide(self, &source, phase);

            switch (output.decision) {
                .None => return null,
                .Simd => {
                    if (try @import("simd/emission.zig").lower(self, iteration, selected)) |id| return id;

                    phase = .AfterSimd;
                },
                .Scalar => return @import("iteration.zig").consume(self, iteration, .{
                    .symbol = selected.symbol,
                    .result = selected.result,
                    .layout = false,
                }),
                .Layout => {
                    const result = try @import("iteration.zig").consume(self, iteration, selected);

                    if (result != null or !output.retry) return result;

                    phase = .AfterLayout;
                },
            }
        }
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

        const input: ReadInput = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(self),
            .source = &source,
            .state = @backingInt(state),
        };

        const output = reader.executeIn(scratch.allocator(), &input) catch |err| return publication.failure(err);

        return @fromBackingInt(output);
    }
    fn decide(self: *const Lower, source: *const Source, phase: Phase) Lower.Error!Output {
        const cache = self.cache.view(Cache);
        const facts: Facts = .{ .cache = &cache, .transaction = self.transaction(), .capture = self.capture != null };
        const input: Input = .{ .source = source, .facts = &facts, .phase = phase };
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const output = entry.executeIn(scratch.allocator(), &input) catch |err| return publication.failure(err);

        return output.*;
    }
};

pub const Policy = struct {
    const zx = @import("zx");

    pub fn projection(program: *const ir.Program, result: ir.ExprId, symbol: ir.SymbolId) bool {
        const query = @import("generated_consumer_projection");
        const Arguments = std.meta.Child(query.Input);

        const input: Arguments = .{
            .table = zx.columns.pointer(@FieldType(Arguments, "table"), &program.expressions),
            .result = @backingInt(result),
            .symbol = @backingInt(symbol),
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

        return zx.columns.invoke(query.executeValue, fixed.allocator(), input) catch @panic("invalid iteration consumer projection");
    }
};
