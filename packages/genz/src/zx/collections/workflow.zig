const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "RunCollectionOperation", "run_collection_operation");
const Request = std.meta.Child(entry.Input);
const Input = std.meta.Child(std.meta.Child(@FieldType(Request, "operation")));
const Ast = std.meta.Child(@FieldType(Input, "ast"));
const Elements = std.meta.Child(@FieldType(Ast, "elements"));
const element_emission = @import("../state_value/element_emission.zig");
const ElementConversion = @import("../state_value/conversion.zig").Emission;
const Error = Lower.Error;

pub const Comparisons = struct {
    rows: std.ArrayList(ir.TypeId) = .empty,
    pub fn append(self: *Comparisons, allocator: std.mem.Allocator, child: ir.TypeId) Error!void {
        try self.rows.append(allocator, child);
    }
};

pub fn run(self: *Lower, id: ir.ExprId, layout: ?node.ExpressionId, removed_only: bool) Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const element_source = element_emission.borrowSource(Elements, self, &types);
    const Loop = std.meta.Child(std.meta.Child(@FieldType(Input, "loop_fields")));

    const loop: Loop = if (self.loop_fields) |fields| .{
        .type_id = fields.type_id,
        .seed = fields.seed,
        .capacity = if (fields.capacity) |limit| &.{ .operation = limit.operation, .source = limit.source } else null,
    } else undefined;

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    var conversion_types: ElementConversion.Types = undefined;
    var conversion_tables: ElementConversion.Tables = undefined;
    const conversion = ElementConversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);

    const input: Input = .{
        .id = @backingInt(id),
        .ast = &.{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .conversion = zx.columns.pointer(@FieldType(Ast, "conversion"), &conversion),
            .elements = &element_source,
        },
        .rows = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "rows")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .loop_fields = if (self.loop_fields != null) &loop else null,
        .store_backed = self.placement.store_backed,
        .shared = self.shared_types,
        .removed_only = removed_only,
        .named = self.type_names != null,
        .layout = if (layout) |target| @backingInt(target) else null,
    };

    const allocator = memory.allocator();
    var request: Request = .{ .operation = &input, .comparison = null, .receipt = null };
    const result = try @import("../expressions/exchange.zig").run(entry, self, allocator, &request, null);

    if (result.comparison) |child| {
        const comparisons = self.comparisons;

        const registration = entry.executeIn(allocator, &.{
            .operation = null,
            .receipt = null,
            .comparison = &.{ .registered = @ptrCast(comparisons.rows.items), .child = child },
        }) catch |err| return publication.failure(err);

        if (registration.comparison) |next| try comparisons.append(self.allocator, @fromBackingInt(next));
    }

    return @fromBackingInt(result.root.?);
}
