const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const aggregate = @import("aggregate.zig");
const intrinsics = @import("intrinsics/seed.zig");

/// Writes one element: in place when the plan proves the target unique, into a copy otherwise, which keeps the header of
/// a headered target.
pub fn lower(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const update = self.program.expression(id).value.list_update;
    var body: std.ArrayList(node.Statement) = .empty;
    const type_id = self.program.expression(update.target).type_id;
    const selected = @import("state_value/list.zig").selected(self, type_id);
    const plan = bufferPlan(self, id, update.target, selected);
    const lists = @import("state_value/list.zig");
    const source_value = try aggregate.bind(self, &body, try self.expr(update.target));
    const source = try @import("state_value/list.zig").items(self, type_id, source_value);
    const index = try aggregate.bind(self, &body, try self.expr(update.index));

    try intrinsics.failIf(self, &body, try intrinsics.binary(self, .greater_equal, index, try self.field(source, "len")), "IndexOutOfBounds");

    const evaluated = try aggregate.bind(self, &body, try self.expr(update.value));
    const value = try @import("state_value/element_emission.zig").Elements.write(self, &body, type_id, evaluated);
    const element = try @import("state_value/element_emission.zig").Elements.typeExpr(self, type_id);

    const buffer = if (plan.in_place and !plan.deferred)
        try aggregate.bind(self, &body, try self.builtin(.constCast, &.{source}))

    else if (selected) chosen: {
        var copied: std.ArrayList(node.Statement) = .empty;

        const private = if (plan.deferred)
            try @import("growth.zig").copy(self, &copied, element, source, !self.may_grow)
        else
            try @import("growth.zig").reserve(self, &copied, element, source, try self.field(source, "len"), false);

        const allocated = if (plan.deferred or plan.grow)
            try aggregate.finish(self, &copied, private)

        else split: {
            var plain: std.ArrayList(node.Statement) = .empty;
            const duplicated = try aggregate.bind(self, &plain, try self.call(try self.field(try self.builder.identifier("allocator"), "dupe"), &.{ element, source }, true));

            break :split try self.builder.expression(.{ .conditional = .{
                .condition = try lists.headered(self, source_value),
                .yes = try aggregate.finish(self, &copied, private),
                .no = try aggregate.finish(self, &plain, duplicated),
            } });
        };

        const storage = if (plan.transfer) try self.builder.expression(.{ .conditional = .{
            .condition = try lists.writable(self, source_value),
            .yes = try self.builtin(.constCast, &.{source}),
            .no = allocated,
        } }) else allocated;

        break :chosen try aggregate.bind(self, &body, storage);
    } else if (plan.grow)
        try @import("growth.zig").reserve(self, &body, element, source, try self.field(source, "len"), false)
    else
        try aggregate.bind(self, &body, try self.call(try self.field(try self.builder.identifier("allocator"), "dupe"), &.{ element, source }, true));

    const slot = try self.builder.expression(.{ .index = .{ .target = buffer, .index = try self.builtin(.intCast, &.{index}) } });

    try body.append(self.allocator, .{ .assignment = .{ .target = slot, .value = value } });

    const result = if (selected) result: {
        const headered = if (plan.grow or plan.deferred)
            (if (plan.transfer)
                try intrinsics.binary(self, .not_equal, try self.field(source_value, "storage"), try lists.tag(self, .owned))
            else
                try self.builder.expression(.{ .boolean = true }))
        else
            try lists.headered(self, source_value);

        break :result try lists.owned(self, type_id, buffer, headered);
    } else buffer;

    return aggregate.finish(self, &body, result);
}

const BufferPlan = struct { deferred: bool, in_place: bool, transfer: bool, grow: bool };

fn bufferPlan(self: *const Lower, id: ir.ExprId, target: ir.ExprId, represented: bool) BufferPlan {
    const flags = self.plan.get(id);
    const deferred = represented and self.deferred_lists;

    if (flags.in_place and !deferred) return .{ .deferred = false, .in_place = true, .transfer = false, .grow = false };

    const transfer = @import("state_value/ownership.zig").eligible(self, target, 0);
    // A dynamic literal has its own writable buffer even when carried lists defer their first copy.
    const fresh = transfer and freshBuffer(self, target);

    return .{
        .deferred = deferred and !fresh,
        .in_place = flags.in_place or fresh,
        .transfer = represented and transfer,
        .grow = flags.grow and !fresh,
    };
}

fn freshBuffer(self: *const Lower, target: ir.ExprId) bool {
    if (self.iteration_value != null or self.loop_fields != null) return false;

    var id = target;

    while (!self.cache.contains(id)) {
        const row = self.program.expression(id);

        switch (row.value) {
            .list => |items| return items.len != 0 and !staticList(self, row.type_id, items),
            .field => |field| {
                if (self.cache.contains(field.target)) return false;

                const source = self.program.expression(field.target).value;

                if (source != .object) return false;

                for (0..source.object.fields.len) |index| {
                    const member = source.object.fields.at(index);

                    if (member.index != field.index) continue;

                    id = member.value;

                    break;
                } else return false;
            },
            .tuple_field => |field| {
                if (self.cache.contains(field.target)) return false;

                const source = self.program.expression(field.target).value;

                if (source != .tuple) return false;

                id = source.tuple[field.index];
            },
            else => return false,
        }
    }

    return false;
}

fn staticList(self: *const Lower, type_id: ir.TypeId, items: []const ir.ExprId) bool {
    switch (self.program.typeOf(self.program.typeOf(type_id).list)) {
        .scalar, .enumeration, .error_set => {},
        else => return false,
    }

    for (items) |item| switch (self.program.expression(item).value) {
        .integer, .negative_integer, .float, .string, .boolean, .unit, .enum_value, .error_value => {},
        else => return false,
    };

    return true;
}
