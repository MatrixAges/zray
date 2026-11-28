const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const rows = @import("../construction/publication.zig");
const entry = @import("generated_consumer_read");
const Input = std.meta.Child(entry.Input);
const Source = std.meta.Child(@FieldType(Input, "source"));

pub fn lower(self: *Lower, symbol: ir.SymbolId, root: ir.ExprId, state: node.ExpressionId) Lower.Error!node.ExpressionId {
    var arena = std.heap.ArenaAllocator.init(self.workspace);
    var storage: [1024]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&storage, arena.allocator());

    defer arena.deinit();

    const program: *const ir.Program = &self.program;
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "types")), program.types);

    const source: Source = .{
        .table = zx.columns.pointer(@FieldType(Source, "table"), &program.expressions),
        .types = &types,
        .selected = self.state_plan.selected,
        .queries = zx.columns.slice(@FieldType(Source, "queries"), self.state_plan.queries),
        .element_storage = self.state_plan.element_storage,
        .active = self.state_active,
        .root = @backingInt(root),
        .symbol = @backingInt(symbol),
    };

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .source = &source,
        .state = @backingInt(state),
    };

    const output = entry.executeIn(scratch.allocator(), &input) catch |err| return rows.failure(err);

    return @fromBackingInt(output);
}
