const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");

pub fn convert(self: *Context, id: ir.TypeId, value: node.ExpressionId, output: bool) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("conversion_seed.zig").convert(self, id, value, output);

    return Emission.lower(self, id, value, output);
}

const Emission = struct {
    const std = @import("std");
    const zx = @import("zx");

    pub fn lower(context: *Context, id: ir.TypeId, value: node.ExpressionId, output: bool) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const preparation = @import("generated_conversion_emit");
        const Prepare = std.meta.Child(preparation.Input);
        const PlanInput = std.meta.Child(@FieldType(Prepare, "source"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), self.program.types);

        const request: PlanInput = .{
            .types = &types,
            .layouts = zx.columns.slice(@FieldType(PlanInput, "layouts"), self.layout_types),
            .root = @backingInt(id),
            .inline_lists = context.inline_lists,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const prepare: Prepare = .{
            .source = &request,
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .value = @backingInt(value),
            .returned = if (output) &.{
                .active = self.state_active,
                .selected = self.state_plan.selected,
                .borrowed = self.state_plan.borrowed,
            } else null,
        };

        const published = prepared: {
            var resources: Context.Resources = undefined;

            resources.push(context);
            defer resources.pop();

            break :prepared (preparation.executeIn(buffered.allocator(), &prepare) catch |err|
                return @import("../construction/publication.zig").failure(err)) orelse return value;
        };

        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try context.declarations.append(unpackSpan(published.span));

        return @fromBackingInt(published.root);
    }
};
