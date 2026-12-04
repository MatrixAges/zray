const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");

pub fn get(self: *Context, id: ir.TypeId) Lower.Error!node.ExpressionId {
    if (self.types.get(id)) |value| return value;

    const lowering = self.lowering;
    const preparation = zx.facade.Operation(@import("generated_execution_genz_facade"), "IterationTypesEmit", "iteration_types_emit");
    const Prepare = std.meta.Child(preparation.Input);
    const PlanInput = std.meta.Child(@FieldType(Prepare, "source"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), lowering.program.types);
    const cached = self.types.view(std.meta.Child(@FieldType(PlanInput, "cached")));

    const request: PlanInput = .{
        .types = &types,
        .cached = &cached,
        .root = @backingInt(id),
        .inline_lists = self.inline_lists,
    };

    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const ast_writer = AstWriterStorage.init(lowering);
    const writer = ast_writer.bind();

    const call: Prepare = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .source = &request,
    };

    const published = preparation.executeIn(buffered.allocator(), &call) catch |err| return publication.failure(err);

    if (published.types.len != 0) {
        try self.types.reserveKeys(lowering.allocator, published.types);

        for (published.types, published.values) |type_id, value| {
            try self.types.put(lowering.allocator, @fromBackingInt(type_id), @fromBackingInt(value));
        }
    }

    try self.declarations.append(publication.unpackSpan(published.span));

    return @fromBackingInt(published.root);
}
