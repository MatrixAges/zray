const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
pub const Mode = enum { value, value_layout, row_value, pointer, layout, row_layout, borrow, view_value, view_layout };

const Ast = @import("execution_abi").layouts.@"zig:ast_rows";

pub fn convertStateValue(allocator: std.mem.Allocator, frame: *const Ast.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?*const Ast.OwnershipRequest) Lower.Error!*const Ast.StateConversion {
    const self = @import("../expressions/evaluate.zig").borrow(frame.sink);
    const result = try allocator.create(Ast.StateConversion);

    if (mode == .ProjectOwnership) {
        const output = try @import("ownership.zig").Projection.publish(self, type_id, value_id, ownership.?);
        const parts = try allocator.dupe(u64, &.{output.binding});

        result.* = .{ .root = output.root, .parts = parts, .last = output.body };

        return result;
    }

    const expression: node.ExpressionId = @fromBackingInt(value_id);
    const target: ir.TypeId = @fromBackingInt(type_id orelse self.program.expressions.types[ownership.?.origin.?]);

    const value = switch (mode) {
        .Construct => try self.construct(target, expression),
        .ListItems => try @import("list.zig").items(self, target, expression),
        .TupleOrigin => try Origin.tuple(self, target, expression),
        else => {
            result.* = try Emission.lower(self, allocator, target, expression, mode, bind);

            return result;
        },
    };

    result.* = .{ .root = @backingInt(value), .parts = &.{}, .last = 0 };

    return result;
}

pub const convert = @import("conversion_seed.zig").convert;

pub fn convertPointer(self: *Lower, id: ir.TypeId, expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (@import("genz_options").generated) {
        const conv = try Emission.lower(self, self.allocator, id, expr, .Pointer, true);

        if (conv.parts.len == 0 and conv.last == 0) return @fromBackingInt(conv.root);

        var seq: @import("../../node/blocks.zig").Sequence = .{ .storage = self.builder.nodes, .scratch = self.allocator, .last = conv.last };

        try seq.parts.appendSlice(self.allocator, conv.parts);

        const span = try seq.finish(self.allocator);

        return @import("../aggregate.zig").finishStored(self, span, @fromBackingInt(conv.root), null);
    }

    var body: std.ArrayList(node.Statement) = .empty;
    const bound = try @import("../aggregate.zig").bind(self, &body, expr);
    const conv = try convert(self, &body, id, bound, .pointer);

    return @import("../aggregate.zig").finish(self, &body, conv);
}

pub fn read(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const aggregate = @import("../aggregate.zig");
    var body: std.ArrayList(node.Statement) = .empty;
    const source = try aggregate.bind(self, &body, value);
    const converted = try convert(self, &body, id, source, .value);

    return aggregate.finish(self, &body, converted);
}

pub const Emission = struct {
    const zx = @import("zx");
    const failure = @import("../construction/publication.zig").failure;
    const emitter = @import("generated_state_conversion_emit");
    const Call = std.meta.Child(emitter.Input);
    const Source = std.meta.Child(@FieldType(Call, "source"));
    pub const Types = std.meta.Child(@FieldType(Source, "types"));
    pub const Tables = std.meta.Child(@FieldType(Source, "tables"));

    pub fn lower(self: *Lower, allocator: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: Ast.StateValueMode, bind: bool) Lower.Error!Ast.StateConversion {
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var types: Types = undefined;
        var tables: Tables = undefined;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .source = &borrowSource(self, &writer, &types, &tables),
            .type_id = @backingInt(id),
            .mode = std.meta.stringToEnum(@FieldType(Call, "mode"), @tagName(mode)).?,
            .bind = bind,
            .value = @backingInt(value),
        };

        const published = emitter.executeIn(buffered.allocator(), &call) catch |err| return failure(err);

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

pub const Origin = struct {
    pub const name = @import("origin_seed.zig").name;

    pub fn tuple(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        if (!@import("genz_options").generated_analysis) return @import("origin_seed.zig").tuple(self, id, value);

        const entry = @import("generated_tuple_origin");
        const Input = std.meta.Child(entry.Input);
        const ast = @import("../construction/publication.zig").borrowExpressionColumns(std.meta.Child(@FieldType(Input, "table")), self);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const input: Input = .{
            .writer = @ptrCast(&writer),
            .table = &ast,
            .types = &types,
            .value = @backingInt(value),
            .type_id = @backingInt(id),
            .active = self.state_active,
            .selected = self.state_plan.selected,
        };

        return @import("../expressions/evaluate.zig").invokeBuffered(self, entry, &input, std.heap.page_size_min);
    }
};
