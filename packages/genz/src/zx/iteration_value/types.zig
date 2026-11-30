const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");

const CacheHost = struct {
    owner: *Context,
    store_0: *Record,
    const Emit = @import("generated_iteration_types_emit");
    const Record = std.meta.Child(@FieldType(Emit.zx_pending, "store_0"));

    pub fn commit(self: *CacheHost, pending: anytype) Lower.Error!void {
        const entry = pending.store_0 orelse return;

        try self.owner.types.put(
            self.owner.lowering.allocator,
            @fromBackingInt(entry.type_id),
            @fromBackingInt(entry.value),
        );

        self.store_0.* = entry;
    }
};

pub fn get(self: *Context, id: ir.TypeId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("types_seed.zig").get(self, id);
    if (self.types.get(id)) |value| return value;

    const lowering = self.lowering;
    const preparation = @import("generated_iteration_types_emit");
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

    var resources: Context.Resources = undefined;

    resources.push(self);
    defer resources.pop();

    const ast_writer = AstWriterStorage.init(lowering);
    const writer = ast_writer.bind();

    const call: Prepare = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .source = &request,
    };

    var record: CacheHost.Record = &.{ .type_id = 0, .value = 0 };
    var host: CacheHost = .{ .owner = self, .store_0 = &record };

    const published = preparation.executeIn(buffered.allocator(), &call, &host) catch |err|
        return @import("../construction/publication.zig").failure(err);

    try self.declarations.append(@import("../construction/publication.zig").unpackSpan(published.span));

    return @fromBackingInt(published.root);
}

pub fn element(lowering: *Lower, id: ir.TypeId) Lower.Error!node.ExpressionId {
    if (lowering.iteration_value) |context| if (context.inline_lists and @import("../iteration_layout.zig").represented(lowering, id)) return get(context, id);

    return try lowering.typeExpr(id);
}
