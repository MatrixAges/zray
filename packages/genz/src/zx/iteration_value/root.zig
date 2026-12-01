const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const layouts = @import("../iteration_layout/types_seed.zig");
const generated = @import("genz_options").generated_analysis;
const Self = @This();

pub const Statements = if (generated)
    @import("../../node/blocks.zig").Sequence

else
    std.ArrayList(node.Statement);

pub const Resources = struct {
    context: *Self,
    previous: ?*const Resources,
    pub fn push(entry: *Resources, context: *Self) void {
        const lower = context.lowering;

        entry.* = .{ .context = context, .previous = lower.iteration_resources };
        lower.iteration_resources = entry;
    }
    pub fn pop(entry: *const Resources) void {
        entry.context.lowering.iteration_resources = entry.previous;
    }
};

lowering: *Lower,
declarations: *Statements,

inline_lists: bool = false,
types: @import("../expression_map.zig").Map(ir.TypeId) = .empty,
symbols: @import("../members.zig") = .empty,
cache: @import("../expression_map.zig").Map(ir.ExprId) = .empty,
reads: @import("../expression_map.zig").ReadCounter = .empty,
argument: ?struct { id: ir.ExprId, value: node.ExpressionId } = null,
argument_binding: ?@import("../expression_map.zig").Map(ir.ExprId).Binding = null,
pub fn represented(self: *const Self, id: ir.TypeId) bool {
    return layouts.represented(self.lowering.program, id) or self.buffered(id);
}

pub fn buffered(self: *const Self, id: ir.TypeId) bool {
    return self.inline_lists and self.lowering.program.typeOf(id) == .list;
}

pub const Evaluation = struct {
    const aggregate = @import("../aggregate.zig");

    pub fn unpack(self: *Self, id: ir.ExprId, input: node.ExpressionId) Lower.Error!node.ExpressionId {
        const lowering = self.lowering;

        var body: Statements = if (generated) lowering.builder.statementSequence(lowering.workspace) else .empty;

        defer if (generated) body.deinit();

        const value = try aggregate.bind(lowering, &body, input);
        const type_id: ir.TypeId = @fromBackingInt(lowering.program.expressions.types[@backingInt(id)]);

        return aggregate.finish(lowering, &body, try @import("conversion_seed.zig").convert(self, type_id, value, false));
    }
};

pub const Literals = struct {
    const zx = @import("zx");
    const entry = @import("generated_iteration_literals");
    const Input = std.meta.Child(entry.Input);
    const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

    const Publisher = struct {
        lowering: *Lower,
        store_0: *Store,
        observation: @import("../expression_map.zig").Observation(Store) = .{},
        pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
            const operand = pending.store_0 orelse return;

            self.store_0.* = try self.observation.commit(self.lowering, operand);
        }
    };
    pub fn lower(context: *Self, id: ir.ExprId, row: ir.ExpressionRow) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const table: *const ir.ExpressionTable = &self.program.expressions;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .types = &types,
            .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), table),
            .id = @backingInt(id),
        };

        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const keys = if (row.value == .object) row.value.object.evaluation else &.{};
        const saved = try context.cache.snapshot(scratch.allocator(), keys);

        defer context.cache.restore(self.allocator, keys, saved);

        var state: Store = undefined;
        var publisher: Publisher = .{ .lowering = self, .store_0 = &state };
        state = &publisher.observation.state;
        const result = entry.executeIn(scratch.allocator(), &input, &publisher) catch |err| return @import("../construction/publication.zig").failure(err);

        return @fromBackingInt(result);
    }
};
