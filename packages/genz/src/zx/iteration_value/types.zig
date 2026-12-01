const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");

const CacheHost = struct {
    owner: *Context,
    pub fn commit(self: *CacheHost, pending: anytype) Lower.Error!void {
        const entries = pending.store_0 orelse return;
        const apply = @import("generated_iteration_type_cache_apply");
        const Input = std.meta.Child(apply.Input);
        const cache = &self.owner.types;
        const state = cache.view(std.meta.Child(@FieldType(Input, "state")));
        const input: Input = .{ .state = &state, .types = entries.types, .values = entries.values };

        const updated = apply.executeIn(self.owner.lowering.allocator, &input) catch |err|
            return @import("../construction/publication.zig").failure(err);

        cache.state = zx.columns.borrow(@TypeOf(cache.state), updated);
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

    const ast_writer = AstWriterStorage.init(lowering);
    const writer = ast_writer.bind();

    const call: Prepare = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .source = &request,
    };

    var host: CacheHost = .{ .owner = self };

    const published = preparation.executeIn(buffered.allocator(), &call, &host) catch |err|
        return @import("../construction/publication.zig").failure(err);

    try self.declarations.append(@import("../construction/publication.zig").unpackSpan(published.span));

    return @fromBackingInt(published.root);
}
