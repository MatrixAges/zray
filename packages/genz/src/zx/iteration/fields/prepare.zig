const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const Context = @import("root.zig");

pub fn prepare(self: *Lower, iteration: ir.Iteration, type_id: ir.TypeId, body: anytype, seed: node.ExpressionId) Lower.Error!?Context {
    if (!@import("genz_options").generated_analysis) return @import("prepare_seed.zig").prepare(self, iteration, type_id, body, seed);
    if (self.loop_fields != null or self.iteration_value != null or self.capture != null) return null;
    if (self.program.typeOf(type_id) != .object) return null;

    const fields = self.program.typeOf(type_id).object;

    if (fields.len < 2) return null;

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
        .field_count = fields.len,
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

    const layout_input: Layout = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .types = &layout_types,
        .type_id = @backingInt(type_id),
        .borrowed = plan.borrowed,
    };

    const layout = layout_entry.executeIn(memory.allocator(), &layout_input) catch |err| return failure(err);

    try body.append(@import("../../construction/publication.zig").unpackSpan(layout.span));
    @import("../../../node/import_rows.zig").appendBorrowed(self.allocator, &self.builder.nodes.expressions, layout.expressions) catch |err| return failure(err);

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
