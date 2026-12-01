const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const entry = @import("generated_run_collection_operation");
const Input = std.meta.Child(entry.Input);
const Ast = std.meta.Child(@FieldType(Input, "ast"));
const Elements = std.meta.Child(@FieldType(Ast, "elements"));
const element_emission = @import("../state_value/element_emission.zig");
const ElementConversion = @import("../state_value/conversion.zig").Emission;
const Error = Lower.Error;
const generated = @import("genz_options").generated_analysis;
const ComparisonRows = if (generated) std.meta.Child(@FieldType(entry.zx_pending, "store_1")) else void;
const Sequence = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

pub const Comparisons = struct {
    rows: std.ArrayList(ir.TypeId) = .empty,
    view: if (generated) std.meta.Child(ComparisonRows) else void = if (generated) .{
        .types = &.{},
        .next = null,
    } else {},
    pub fn append(self: *Comparisons, allocator: std.mem.Allocator, child: ir.TypeId) Error!void {
        try self.rows.append(allocator, child);
        if (generated) self.view.types = @ptrCast(self.rows.items);
    }
};

const Host = struct {
    owner: *Comparisons,
    allocator: std.mem.Allocator,
    store_0: *Sequence,
    store_1: *const ComparisonRows,
    pub fn commit(self: Host, pending: anytype) Error!void {
        if (pending.store_0) |next| self.store_0.* = next;

        const rows = pending.store_1 orelse return;

        if (rows.next) |child| try self.owner.append(self.allocator, @fromBackingInt(child));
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
        .type_id = @backingInt(fields.type_id),
        .seed = @backingInt(fields.seed),
        .capacity = if (fields.capacity) |limit| &.{ .operation = @backingInt(limit.operation), .source = limit.source } else null,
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

    const comparisons = self.comparisons;
    const comparison_view: ComparisonRows = &comparisons.view;
    var sequence: Sequence = &.{ .parts = &.{}, .last = 0 };

    const host: Host = .{
        .owner = comparisons,
        .allocator = self.allocator,
        .store_0 = &sequence,
        .store_1 = &comparison_view,
    };

    return @fromBackingInt(entry.executeIn(memory.allocator(), &input, host) catch |err| return publication.failure(err));
}
