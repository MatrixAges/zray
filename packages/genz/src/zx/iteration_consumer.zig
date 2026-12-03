const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
pub const Consumer = struct { symbol: ir.SymbolId, result: ir.ExprId, layout: bool = false };

pub const Execution = struct {
    const publication = @import("construction/publication.zig");
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteSimd", "execute_simd");
    const Request = std.meta.Child(entry.Input);
    const Progress = std.meta.Child(@typeInfo(@FieldType(Request, "consumer")).optional.child);
    const Facts = std.meta.Child(@FieldType(Progress, "facts"));
    const Resolved = std.meta.Child(@typeInfo(@FieldType(Progress, "resolved")).optional.child);
    pub const Source = @FieldType(Progress, "source");

    pub fn consume(self: *Lower, allocator: std.mem.Allocator, source: Source) Lower.Error!?u32 {
        var resolved: ?*const Resolved = null;
        var progress: Resolved = undefined;

        while (true) {
            const cache = &self.cache.state;

            const facts: Facts = .{
                .count = cache.count,
                .metadata = cache.metadata.items,
                .keys = cache.keys.items,
                .values = cache.values.items,
                .store_mode = @fromBackingInt(@backingInt(self.program.store_mode)),
                .store_count = self.program.stores.count(),
                .capture = self.capture != null,
            };

            const response = entry.executeIn(allocator, &.{ .simd = null, .receipt = null, .consumer = &.{
                .source = source,
                .facts = &facts,
                .resolved = resolved,
            } }) catch |err| return publication.failure(err);

            const outcome = response.consumer.?;
            const pending = outcome.pending orelse return outcome.root;
            const attempt = pending.attempt;
            const id: ir.ExprId = @fromBackingInt(attempt.value);

            const selected: Consumer = .{
                .symbol = @fromBackingInt(attempt.symbol),
                .result = @fromBackingInt(attempt.result),
                .layout = attempt.layout,
            };

            const result = if (attempt.simd)
                try simd(self, id, selected)
            else
                try @import("iteration.zig").consume(self, id, selected);

            progress = .{ .cursor = pending.cursor, .choice = pending.choice, .root = if (result) |value| @backingInt(value) else null };
            resolved = &progress;
        }
    }
    fn simd(self: *Lower, id: ir.ExprId, consumer: Consumer) Lower.Error!?node.ExpressionId {
        const Input = std.meta.Child(@typeInfo(@FieldType(Request, "simd")).optional.child);
        const Analysis = std.meta.Child(@FieldType(Input, "analysis"));
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        const owner = scratch.allocator();
        const program: *const ir.Program = &self.program;
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Analysis, "types")), program.types);
        const result_type = program.expressions.types[@backingInt(id)];

        const analysis: Analysis = .{
            .types = &types,
            .expressions = zx.columns.pointer(@FieldType(Analysis, "expressions"), &program.expressions),
            .subject = @backingInt(id),
            .consumer = &.{ .symbol = @backingInt(consumer.symbol), .result = @backingInt(consumer.result) },
        };

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .analysis = &analysis,
            .result_type = result_type,
            .list_selection = &.{ .active = false, .chosen = false, .kind = 0 },
        };

        var request: Request = .{ .simd = &input, .consumer = null, .receipt = null };
        const result = try @import("expressions/exchange.zig").run(entry, self, owner, &request, null);

        return if (result.root) |value| @fromBackingInt(value) else null;
    }
};
