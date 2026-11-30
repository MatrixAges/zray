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
pub fn expression(self: *const Self, id: ir.ExprId) bool {
    return self.states[@backingInt(id)];
}

pub fn symbol(self: *const Self, id: ir.SymbolId) bool {
    return self.symbols[@backingInt(id)];
}

pub const minimum = @import("projection_seed.zig").minimum;
pub const initial = @import("projection_seed.zig").initial;
pub const restore = @import("projection_seed.zig").restore;
pub const maskBorrowed = @import("projection_seed.zig").maskBorrowed;
pub const qualify = @import("projection_seed.zig").qualify;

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

        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .postcondition = iteration.postcondition,
            .loop = &loop,
            .types = &types,
            .selected = self.state_plan.selected,
            .cached = &cached,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
        };

        const plan = (entry.executeIn(memory.allocator(), &input) catch |err| return failure(err)) orelse return null;
        const layout = plan.layout;

        try body.append(@import("../../construction/publication.zig").unpackSpan(layout.span));
        @import("../../../node/import_payloads.zig").Dense.appendBorrowed(self.allocator, &self.builder.nodes.expressions, layout.expressions) catch |err| return failure(err);

        return .{
            .states = try self.allocator.dupe(bool, plan.states),
            .symbols = try self.allocator.dupe(bool, plan.symbols),
            .borrowed = try self.allocator.dupe(bool, plan.borrowed),
            .type_id = type_id,
            .layout = @fromBackingInt(layout.root),
            .seed = seed,
            .capacity = if (plan.capacity) |capacity| .{ .operation = @fromBackingInt(capacity.operation), .source = capacity.source } else null,
        };
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
};
