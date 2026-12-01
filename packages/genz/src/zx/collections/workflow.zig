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
const Conversion = std.meta.Child(@FieldType(Input, "conversion"));
const ConversionSource = std.meta.Child(@FieldType(Conversion, "source"));
const element_emission = @import("../state_value/element_emission.zig");
const Error = Lower.Error;
const Work = @import("branch.zig");
const generated = @import("genz_options").generated_analysis;
const ComparisonRows = if (generated) std.meta.Child(@FieldType(entry.zx_pending, "store_1")) else void;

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
    work: *Work,
    allocator: std.mem.Allocator,
    store_0: *Work.View,
    store_1: *const ComparisonRows,
    pub fn commit(self: Host, pending: anytype) Error!void {
        try self.work.runCollectionWork(self.store_0, pending.store_0);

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

    const input: Input = .{
        .id = @backingInt(id),
        .ast = &.{
            .lower = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .elements = &element_source,
        },
        .rows = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "rows")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .loop_fields = if (self.loop_fields != null) &loop else null,
        .store_backed = self.placement.store_backed,
        .conversion = &.{
            .source = &.{
                .types = element_source.types,
                .queries = zx.columns.slice(@FieldType(ConversionSource, "queries"), self.state_plan.queries),
                .selected = self.state_plan.selected,
                .element_storage = self.state_plan.element_storage,
            },
            .resources = &.{
                .frame = @ptrCast(self),
                .writer = @ptrCast(&writer),
                .types = &.{
                    .abi_types = @ptrCast(self.abi_types),
                    .abi_layouts = @ptrCast(self.abi_layouts),
                    .state_types = @ptrCast(self.state_types),
                    .state_layouts = @ptrCast(self.state_layouts),
                    .views = @ptrCast(self.view_types),
                },
                .table = element_source.types,
                .referenced = self.state_plan.borrowed,
            },
            .shared = self.shared_types,
        },
        .shared = self.shared_types,
        .removed_only = removed_only,
        .named = self.type_names != null,
        .layout = if (layout) |target| @backingInt(target) else null,
    };

    const comparisons = self.comparisons;
    const comparison_view: ComparisonRows = &comparisons.view;
    var work: Work = .{ .lowering = self };
    var work_view: Work.View = &work.state;

    const host: Host = .{
        .owner = comparisons,
        .work = &work,
        .allocator = self.allocator,
        .store_0 = &work_view,
        .store_1 = &comparison_view,
    };

    return @fromBackingInt(entry.executeIn(memory.allocator(), &input, host) catch |err| return publication.failure(err));
}
