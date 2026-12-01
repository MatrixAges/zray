const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const representation = @import("list_seed.zig");

pub fn selected(self: *const Lower, id: ir.TypeId) bool {
    if (!@import("genz_options").generated_analysis) return representation.selected(self, id);

    const generated = @import("generated_state_list_selected");
    const Input = std.meta.Child(generated.Input);
    const index = @backingInt(id);

    const input: Input = .{
        .active = self.state_active,
        .chosen = if (self.state_active) self.state_plan.selected[index] else false,
        .kind = if (self.state_active) self.program.types.kinds[index] else 0,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return @import("zx").columns.invoke(generated.executeValue, fixed.allocator(), &input) catch unreachable;
}

const uses_generated = @import("genz_options").generated_analysis;
pub const tag = representation.tag;
pub const headered = representation.headered;
pub const exclusive = representation.exclusive;
pub const writable = representation.writable;
pub const weakened = representation.weakened;
pub const create = representation.create;
pub const proven = representation.proven;
pub const owned = representation.owned;
pub const borrowed = representation.borrowed;
pub const items = if (uses_generated) Emission.items else representation.items;
pub const wrap = if (uses_generated) Emission.wrap else representation.wrap;
pub const reserve = representation.reserve;

pub fn expression(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return items(self, self.program.expression(id).type_id, try self.expr(id));
}

pub const Emission = struct {
    const view = @import("../../node/view.zig");
    const generated = @import("generated_state_list");
    const Call = std.meta.Child(generated.Input);
    const Query = std.meta.Child(@FieldType(Call, "request"));
    const Operation = @FieldType(Query, "operation");
    pub const Ast = std.meta.Child(@FieldType(Query, "ast"));
    const publication = @import("../construction/publication.zig");

    fn lower(self: *Lower, id: ir.TypeId, operation: Operation, value: node.ExpressionId, flag: bool) Lower.Error!node.ExpressionId {
        const ast = borrow(self);

        const query: Query = .{
            .operation = operation,
            .selected = selected(self, id),
            .value = @backingInt(value),
            .ast = &ast,
        };

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .type_id = @backingInt(id),
            .request = &query,
            .flag = flag,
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

    pub fn items(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        return lower(self, id, .Items, value, false);
    }

    pub fn wrap(self: *Lower, id: ir.TypeId, value: node.ExpressionId, has_header: bool) Lower.Error!node.ExpressionId {
        return lower(self, id, .Wrap, value, has_header);
    }
};
