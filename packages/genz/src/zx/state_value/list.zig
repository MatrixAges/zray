const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
pub const items = Emission.items;

pub const Emission = struct {
    const view = @import("../../node/view.zig");
    const generated = zx.facade.Operation(@import("generated_execution_genz_facade"), "StateList", "state_list");
    const Call = std.meta.Child(generated.Input);
    const Query = std.meta.Child(@FieldType(Call, "request"));
    pub const Ast = std.meta.Child(@FieldType(Query, "ast"));
    const publication = @import("../construction/publication.zig");

    pub fn items(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const ast = borrow(self);
        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .type_id = @backingInt(id),
            .request = &.{ .operation = .Items, .value = @backingInt(value), .ast = &ast },
            .state_active = self.state_active,
            .represented = self.state_plan.selected,
            .type_kinds = self.program.types.kinds,
            .flag = false,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        return @fromBackingInt(generated.executeIn(buffered.allocator(), &call) catch |err| return publication.failure(err));
    }
    pub fn borrow(self: *const Lower) Ast {
        const rows = &self.builder.nodes.expressions;
        const object = &rows.payloads.object.fields.fields.fields;
        const fields = &self.builder.nodes.field_columns.fields;

        return .{
            .tags = view.slice(@FieldType(Ast, "tags"), rows.tags.items),
            .offsets = rows.offsets.items,
            .boolean = rows.payloads.boolean.values.items,
            .object_start = object.start.values.items,
            .object_count = object.len.values.items,
            .field_name = view.slice(@FieldType(Ast, "field_name"), fields.name.values.items),
            .field_value = view.slice(@FieldType(Ast, "field_value"), fields.value.values.items),
        };
    }
};
