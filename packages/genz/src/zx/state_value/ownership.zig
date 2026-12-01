const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
pub const eligible = @import("ownership/query_seed.zig").eligible;

pub fn clip(self: *Lower, body: anytype, id: ir.ExprId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const type_id = self.program.expression(id).type_id;

    return projected(self, body, id, type_id, value, 0);
}

pub fn needsClip(self: *const Lower, id: ir.ExprId) bool {
    return needed(self, id, self.program.expression(id).type_id, 0);
}

pub fn carries(self: *const Lower, type_id: ir.TypeId) bool {
    return needed(self, @fromBackingInt(std.math.maxInt(u32)), type_id, 0);
}

pub fn erase(self: *Lower, body: anytype, type_id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    return projected(self, body, @fromBackingInt(std.math.maxInt(u32)), type_id, value, 0);
}

pub const projected = @import("ownership/projected_seed.zig").lower;

pub fn count(self: *const Lower, id: ir.TypeId) u32 {
    return if (@backingInt(id) < self.slot_counts.len) self.slot_counts[@backingInt(id)] else 0;
}

pub const needed = @import("ownership/query_seed.zig").needed;

pub const Projection = struct {
    const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
    const emitter = @import("generated_ownership_projection");

    pub fn publish(self: *Lower, type_id: ?u32, value: u32, ownership: *const Ast.OwnershipRequest) Lower.Error!Ast.ConvertedValue {
        const Request = std.meta.Child(emitter.Input);
        const Facts = std.meta.Child(@FieldType(Request, "facts"));
        const target = type_id orelse self.program.expressions.types[ownership.origin.?];
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);
        const facts = Query.borrowFacts(Facts, self, &types);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const request: Request = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .ownership = @import("zx").columns.pointer(@FieldType(Request, "ownership"), ownership),
            .type_id = target,
            .facts = &facts,
            .referenced = self.state_plan.borrowed,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = &self.state_plan.keys[target],
            .layouts = @ptrCast(self.state_layouts),
            .value = value,
            .declaration_base = @intCast(self.task_declarations.count()),
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const published = emitter.executeIn(buffered.allocator(), &request) catch |err|
            return @import("../construction/publication.zig").failure(err);

        return .{ .root = published.root, .binding = published.binding, .body = published.body };
    }
};

pub const Query = struct {
    pub fn borrowFacts(comptime Facts: type, self: *const Lower, types: @FieldType(Facts, "types")) Facts {
        return .{
            .types = types,
            .selected = self.state_plan.selected,
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
        };
    }
};
