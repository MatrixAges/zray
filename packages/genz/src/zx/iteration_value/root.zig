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

        context.reads.backing = lower.workspace;
        entry.* = .{ .context = context, .previous = lower.iteration_resources };
        lower.iteration_resources = entry;
    }
    pub fn pop(entry: *const Resources) void {
        const context = entry.context;
        const lowering = context.lowering;

        context.reads.deinit(lowering.allocator);

        lowering.iteration_resources = entry.previous;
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
    const Reads = std.meta.Child(@typeInfo(@FieldType(Input, "reads")).optional.child);
    const Index = std.meta.Child(@FieldType(Reads, "index"));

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
        var index: Index = .{ .count = 0, .keys = &.{}, .buckets = &.{} };
        const reads = try publishReads(allocator, &context.reads, values.publication.?.evaluation, &index);

        request.publication = values.publication;
        request.reads = &.{ .index = &index, .values = reads };

        const result = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);

        return @fromBackingInt(result.root.?);
    }

    // The generated literal publisher still takes sparse counter columns.
    fn publishReads(allocator: std.mem.Allocator, reads: *const @import("read_counter.zig"), keys: []const u32, index: *Index) Lower.Error![]const u64 {
        if (keys.len == 0 or reads.values.items.len == 0) return &.{};

        const capacity = std.math.mul(usize, keys.len, 2) catch return error.OutOfMemory;
        const buckets = try allocator.alloc(u32, capacity);
        const values = try allocator.alloc(u64, keys.len);
        const empty_bucket = std.math.maxInt(u32);
        var count: u64 = 0;

        @memset(buckets, empty_bucket);

        for (keys, values, 0..) |key, *value, row| {
            value.* = reads.get(@fromBackingInt(key)) orelse 0;

            if (value.* == 0) continue;

            const widened: u64 = key;
            const hash = std.hash.Wyhash.hash(0, std.mem.asBytes(&widened));
            var bucket: usize = @intCast(hash % capacity);

            while (buckets[bucket] != empty_bucket and keys[buckets[bucket]] != key) {
                bucket = (bucket + 1) % capacity;
            }

            if (buckets[bucket] == empty_bucket) {
                buckets[bucket] = @intCast(row);
                count += 1;
            }
        }

        index.* = .{ .count = count, .keys = keys, .buckets = buckets };

        return values;
    }
};
