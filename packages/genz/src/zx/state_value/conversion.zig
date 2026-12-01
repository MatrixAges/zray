const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
pub const Mode = enum { value, value_layout, row_value, pointer, layout, row_layout, borrow, view_value, view_layout };

const Ast = @import("execution_abi").layouts.@"zig:ast_rows";

pub fn convertStateValue(allocator: std.mem.Allocator, frame: *const Ast.AstWriter, type_id: ?u32, value_id: u32, mode: Ast.StateValueMode, bind: bool, ownership: ?*const Ast.OwnershipRequest) Lower.Error!*const Ast.StateConversion {
    const self = @import("../expressions/evaluate.zig").borrow(frame.sink);
    const expression: node.ExpressionId = @fromBackingInt(value_id);
    const target: ir.TypeId = if (type_id) |id| @fromBackingInt(id) else self.program.expression(@fromBackingInt(ownership.?.origin.?)).type_id;
    const result = try allocator.create(Ast.StateConversion);

    if (mode == .ProjectOwnership) {
        const request = ownership.?;
        const origin: ir.ExprId = @fromBackingInt(request.origin orelse std.math.maxInt(u32));

        const output = try @import("ownership.zig").Projection.publish(
            self,
            origin,
            target,
            expression,
            request.slot orelse 0,
            request.slot != null,
        );

        const parts = try allocator.dupe(u64, &.{output.binding});

        result.* = .{ .root = output.root, .parts = parts, .last = output.body };

        return result;
    }

    var scratch = self.builder.statementSequence(allocator);

    errdefer scratch.deinit();

    const value = switch (mode) {
        .Construct => try self.construct(target, expression),
        .ListWrap => try @import("list.zig").wrap(self, target, expression, false),
        .ListItems => try @import("list.zig").items(self, target, expression),
        .TupleOrigin => try Origin.tuple(self, target, expression),
        .IterationInput, .IterationOutput, .IterationCall => value: {
            const context = if (mode == .IterationCall) self.iteration_value.? else self.iteration_resources.?.context;

            break :value try @import("../iteration_value/conversion.zig").convert(context, target, expression, mode == .IterationOutput);
        },
        else => try Emission.lower(self, &scratch, target, expression, mode, bind),
    };

    result.* = .{ .root = @backingInt(value), .parts = scratch.parts.items, .last = scratch.last };

    return result;
}

pub const convert = @import("conversion_seed.zig").convert;

pub fn read(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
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

    pub fn lower(self: *Lower, body: *@import("../../node/blocks.zig").Sequence, id: ir.TypeId, value: node.ExpressionId, mode: Ast.StateValueMode, bind: bool) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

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

        const published = emitter.executeIn(buffered.allocator(), &call) catch |err| return @import("../construction/publication.zig").failure(err);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        if (published.prefix != 0) try body.append(unpackSpan(published.prefix));
        try body.append(unpackSpan(published.binding));
        try body.append(unpackSpan(published.body));

        return @fromBackingInt(published.root);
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
