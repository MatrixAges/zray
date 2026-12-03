const std = @import("std");
const zx = @import("zx");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Self = @This();
pub const Statements = @import("../../node/blocks.zig").Sequence;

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
pub const Literals = struct {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "IterationLiterals", "iteration_literals");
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
