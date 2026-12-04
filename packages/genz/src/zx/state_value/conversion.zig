const std = @import("std");
const zx = @import("zx");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const view = @import("../../node/view.zig");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";

pub fn convertStateValue(allocator: std.mem.Allocator, frame: *const Ast.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?*const Ast.OwnershipRequest) Lower.Error!*const Ast.StateConversion {
    const self = Lower.borrowFrame(frame.sink);
    const result = try allocator.create(Ast.StateConversion);
    const expression: node.ExpressionId = @fromBackingInt(value_id);
    const target: ir.TypeId = @fromBackingInt(type_id orelse self.program.expressions.types[ownership.?.origin.?]);

    if (mode == .Construct) {
        result.* = .{ .root = @backingInt(try self.construct(target, expression)), .parts = &.{}, .last = 0 };

        return result;
    }

    result.* = try Emission.lower(self, allocator, target, expression, mode, bind, ownership);

    return result;
}

pub fn convertPointer(self: *Lower, id: ir.TypeId, expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    const conv = try Emission.lower(self, self.allocator, id, expr, .Pointer, true, null);

    if (conv.parts.len == 0 and conv.last == 0) return @fromBackingInt(conv.root);

    var seq: @import("../../node/blocks.zig").Sequence = .{ .storage = self.builder.nodes, .scratch = self.allocator, .last = conv.last };

    try seq.parts.appendSlice(self.allocator, conv.parts);

    const span = try seq.finish(self.allocator);

    return @import("../aggregate.zig").finishStored(self, span, @fromBackingInt(conv.root));
}

pub const Emission = struct {
    const emitter = zx.facade.Operation(@import("generated_execution_genz_facade"), "StateConversionEmit", "state_conversion_emit");
    const Call = std.meta.Child(emitter.Input);
    const Source = std.meta.Child(@FieldType(Call, "source"));
    const ListAst = std.meta.Child(std.meta.Child(@FieldType(Call, "list_ast")));
    const OriginTable = std.meta.Child(std.meta.Child(@FieldType(Call, "origin_table")));
    const Projection = std.meta.Child(std.meta.Child(@FieldType(Call, "projection")));
    pub const Types = std.meta.Child(@FieldType(Source, "types"));
    pub const Tables = std.meta.Child(@FieldType(Source, "tables"));

    pub fn lower(self: *Lower, allocator: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: Ast.StateValueMode, bind: bool, ownership: ?*const Ast.OwnershipRequest) Lower.Error!Ast.StateConversion {
        var scratch = zx.Arena.initSmall(self.expr_scratch.child);

        defer scratch.deinit();

        var buffer: [16 << 10]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());
        var types: Types = undefined;
        var tables: Tables = undefined;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const rows = &self.builder.nodes.expressions;
        const object = &rows.payloads.object.fields.fields.fields;
        const fields = &self.builder.nodes.field_columns.fields;

        const list_ast: ListAst = if (mode == .ListItems) .{
            .tags = view.slice(@FieldType(ListAst, "tags"), rows.tags.items),
            .offsets = rows.offsets.items,
            .boolean = rows.payloads.boolean.values.items,
            .object_start = object.start.values.items,
            .object_count = object.len.values.items,
            .field_name = view.slice(@FieldType(ListAst, "field_name"), fields.name.values.items),
            .field_value = view.slice(@FieldType(ListAst, "field_value"), fields.value.values.items),
        } else undefined;

        const origin_table: OriginTable = if (mode == .TupleOrigin) publication.borrowExpressionColumns(OriginTable, self) else undefined;

        const projection: Projection = if (mode == .ProjectOwnership) .{
            .ownership = zx.columns.pointer(@FieldType(Projection, "ownership"), ownership.?),
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = &self.state_plan.keys[@backingInt(id)],
            .declaration_base = @intCast(self.task_declarations.count()),
        } else undefined;

        const call: Call = .{
            .source = &borrowSource(self, &writer, &types, &tables),
            .type_id = @backingInt(id),
            .mode = std.meta.stringToEnum(@FieldType(Call, "mode"), @tagName(mode)) orelse .Value,
            .bind = bind,
            .value = @backingInt(value),
            .state_active = self.state_active,
            .list_ast = if (mode == .ListItems) &list_ast else null,
            .origin_table = if (mode == .TupleOrigin) &origin_table else null,
            .projection = if (mode == .ProjectOwnership) &projection else null,
        };

        const published = emitter.executeIn(buffered.allocator(), &call) catch |err| return publication.failure(err);

        return .{ .root = published.root, .parts = try allocator.dupe(u64, published.parts), .last = published.last };
    }
    pub fn borrowSource(self: *Lower, writer: *const Ast.AstWriter, types: *Types, tables: *Tables) Source {
        types.* = ir.TypeTable.borrow(Types, self.program.types);

        tables.* = .{
            .abi_types = @ptrCast(self.abi_types),
            .abi_layouts = @ptrCast(self.abi_layouts),
            .state_types = @ptrCast(self.state_types),
            .state_layouts = @ptrCast(self.state_layouts),
            .views = @ptrCast(self.view_types),
        };

        return .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(writer),
            .types = types,
            .queries = zx.columns.slice(@FieldType(Source, "queries"), self.state_plan.queries),
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .referenced = self.state_plan.borrowed,
            .unboxed = self.state_plan.unboxed,
            .tables = tables,
            .shared = self.shared_types,
        };
    }
};
