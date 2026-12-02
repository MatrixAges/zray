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
        var body: std.ArrayList(node.Statement) = .empty;
        const value = try aggregate.bind(lowering, &body, input);
        const type_id: ir.TypeId = @fromBackingInt(lowering.program.expressions.types[@backingInt(id)]);

        return aggregate.finish(lowering, &body, try @import("conversion_seed.zig").convert(self, type_id, value, false));
    }
};

pub const Literals = struct {
    const zx = @import("zx");
    const entry = @import("generated_iteration_literals");
    const Input = std.meta.Child(entry.Input);

    pub fn lower(context: *Self, id: ir.ExprId, row: ir.ExpressionRow) Lower.Error!node.ExpressionId {
        const self = context.lowering;
        const Source = std.meta.Child(@FieldType(Input, "source"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "types")), self.program.types);
        const table: *const ir.ExpressionTable = &self.program.expressions;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const source: Source = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .types = &types,
            .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "expressions")), table),
            .id = @backingInt(id),
        };

        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const keys = if (row.value == .object) row.value.object.evaluation else &.{};
        const saved = try context.cache.snapshot(scratch.allocator(), keys);

        defer context.cache.restore(self.allocator, keys, saved);

        const allocator = scratch.allocator();
        const publication = @import("../construction/publication.zig");
        var request: Input = .{ .source = &source, .prepare = null, .operands = null, .receipt = null, .publication = null, .reads = null };
        const opened = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);
        request.prepare = opened.prepare;

        const operands = try @import("../expression_map.zig").lowerOperands(entry, self, allocator, request);
        const values = try @import("../expressions/exchange.zig").run(entry, self, allocator, &request, operands);
        const Reads = std.meta.Child(@typeInfo(@FieldType(Input, "reads")).optional.child);
        const index = context.reads.indexView(std.meta.Child(@FieldType(Reads, "index")));

        request.publication = values.publication;
        request.reads = &.{ .index = &index, .values = context.reads.state.values.items };

        const result = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);

        return @fromBackingInt(result.root.?);
    }
};
