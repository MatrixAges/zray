const std = @import("std");
const zx = @import("zx");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const AstNative = @import("execution_abi").native.@"zig:ast_rows";

pub fn convertStateValue(allocator: std.mem.Allocator, frame: AstNative.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?AstNative.OwnershipRequest) Lower.Error!AstNative.StateConversion {
    const self = Lower.borrowFrame(frame.sink);
    const expression: node.ExpressionId = @fromBackingInt(value_id);
    const target: ir.TypeId = @fromBackingInt(type_id orelse self.program.expressions.types[ownership.?.origin.?]);

    const value: Ast.StateConversion = if (mode == .Construct)
        .{ .root = @backingInt(try self.construct(target, expression)), .parts = &.{}, .last = 0 }

    else
        try Emission.lower(self, allocator, target, expression, mode, bind, ownership);

    if (@typeInfo(AstNative.StateConversion) == .pointer) {
        const result = try allocator.create(Ast.StateConversion);

        result.* = value;

        return result;
    }

    return value;
}

pub const Emission = struct {
    const emitter = zx.facade.Operation(@import("generated_execution_genz_facade"), "StateConversionEmit", "state_conversion_emit");
    const Call = zx.facade.DerefOne(emitter.Input);
    const Source = zx.facade.DerefField(Call, "source");
    const OriginTable = zx.facade.DerefOptionalField(Call, "origin_table");
    const Projection = zx.facade.DerefOptionalField(Call, "projection");
    pub const Types = zx.facade.DerefField(Source, "types");
    pub const Tables = zx.facade.DerefField(Source, "tables");

    pub fn lower(self: *Lower, allocator: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: Ast.StateValueMode, bind: bool, ownership: ?AstNative.OwnershipRequest) Lower.Error!Ast.StateConversion {
        var scratch = zx.Arena.initSmall(self.expr_scratch.child);

        defer scratch.deinit();

        var buffer: [16 << 10]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());
        var types: Types = undefined;
        var tables: Tables = undefined;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();
        const origin_table: OriginTable = if (mode == .TupleOrigin) publication.borrowExpressionColumns(OriginTable, self) else undefined;

        const projection: Projection = if (mode == .ProjectOwnership) .{
            .ownership = zx.columns.pointer(@FieldType(Projection, "ownership"), ownership.?),
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .names = self.type_names,
            .existing_names = self.task_declarations.functionNames(),
            .key = zx.facade.ref(@FieldType(Projection, "key"), &self.state_plan.keys[@backingInt(id)]),
            .declaration_base = @intCast(self.task_declarations.count()),
        } else undefined;

        const source = borrowSource(self, &writer, &types, &tables);

        const call: Call = .{
            .source = zx.facade.ref(@FieldType(Call, "source"), &source),
            .type_id = @backingInt(id),
            .mode = std.meta.stringToEnum(@FieldType(Call, "mode"), @tagName(mode)) orelse .Value,
            .bind = bind,
            .value = @backingInt(value),
            .state_active = self.state_active,
            .list_items = mode == .ListItems,
            .origin_table = if (mode == .TupleOrigin) zx.facade.ref(@FieldType(Call, "origin_table"), &origin_table) else null,
            .projection = if (mode == .ProjectOwnership) zx.facade.ref(@FieldType(Call, "projection"), &projection) else null,
        };

        const published = emitter.executeCanonical(buffered.allocator(), call) catch |err| return publication.failure(err);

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
            .writer = zx.columns.pointer(@FieldType(Source, "writer"), writer),
            .types = zx.facade.ref(@FieldType(Source, "types"), types),
            .queries = zx.columns.slice(@FieldType(Source, "queries"), self.state_plan.queries),
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .referenced = self.state_plan.borrowed,
            .unboxed = self.state_plan.unboxed,
            .tables = zx.facade.ref(@FieldType(Source, "tables"), tables),
            .shared = self.shared_types,
        };
    }
};
