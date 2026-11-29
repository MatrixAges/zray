const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
const publication = @import("../construction/publication.zig");
const generated = @import("genz_options").generated_analysis;

pub fn lower(self: *Lower, id: ir.ExprId, value: ir.ExpressionRow, items: []const ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    if (!generated) return seedLower(self, id, value, items, layout);

    var body = self.builder.statementSequence(self.workspace);

    defer body.deinit();

    const execute = @import("generated_lower_sequence_elements");
    const Input = std.meta.Child(execute.Input);
    const selected = value.value == .tuple and self.state_active and self.state_plan.selected[@backingInt(value.type_id)];
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .type_id = @backingInt(value.type_id),
        .expression_types = self.program.expressions.types,
        .expression_kinds = zx.columns.slice(@FieldType(Input, "expression_kinds"), self.program.expressions.kinds),
        .types = &types,
        .kind = zx.columns.view(@FieldType(Input, "kind"), self.program.expressions.kinds[@backingInt(id)]),
        .layout = layout,
        .state_active = self.state_active,
        .selected = selected,
        .items = @ptrCast(items),
        .first_item = 0,
        .item_count = items.len,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = execute.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err);

    for (output.spans) |span| try body.append(publication.unpackSpan(span));

    const result = switch (output.result) {
        .Tuple => try self.construct(value.type_id, @fromBackingInt(output.root.?)),
        .LayoutTuple => try @import("../state_value/conversion.zig").Origin.tuple(self, value.type_id, @fromBackingInt(output.root.?)),
        .StaticList, .List, .Template => unreachable,
    };

    return aggregate.finish(self, &body, result);
}

fn seedLower(self: *Lower, id: ir.ExprId, value: ir.ExpressionRow, items: []const ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    _ = id;

    const selected = value.value == .tuple and self.state_active and self.state_plan.selected[@backingInt(value.type_id)];

    if (value.value == .list) {
        if (try @import("../static_list/seed.zig").lower(self, value, items)) |literal| {
            return @import("../state_value/list.zig").wrap(self, value.type_id, literal, false);
        }
    }

    var body: std.ArrayList(node.Statement) = .empty;
    const expressions = try self.allocator.alloc(node.ExpressionId, items.len);

    for (items, 0..) |item, index| {
        const bound = try aggregate.bind(self, &body, try self.expr(item));

        expressions[index] = switch (value.value) {
            .list => try @import("../state_value/element_emission.zig").Elements.write(self, &body, value.type_id, bound),
            .tuple => if (self.state_active and !selected)
                try @import("../state_value/conversion.zig").convert(self, &body, self.program.expression(item).type_id, bound, .pointer)
            else
                bound,
            .template => bound,
            else => unreachable,
        };
    }

    const result = switch (value.value) {
        .tuple => tuple: {
            const tuple = try self.builder.expression(.{ .tuple = expressions });

            break :tuple if (layout) try @import("../state_value/conversion.zig").Origin.tuple(self, value.type_id, tuple) else try self.construct(value.type_id, tuple);
        },
        .list => try @import("../state_value/list.zig").wrap(self, value.type_id, try seedList(self, value.type_id, expressions), false),
        .template => try @import("../templates/seed.zig").lower(self, items, expressions),
        else => unreachable,
    };

    return aggregate.finish(self, &body, result);
}

fn seedList(self: *Lower, type_id: ir.TypeId, values: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const element = try @import("../state_value/element_emission.zig").Elements.typeExpr(self, type_id);
    const array = try self.builder.expression(.{ .array = .{ .element_type = element, .values = values } });
    const address = try self.builder.expression(.{ .address_of = array });

    return if (values.len == 0) address else self.call(try self.field(try self.builder.identifier("allocator"), "dupe"), &.{ element, address }, true);
}
