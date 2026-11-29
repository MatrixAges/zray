const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
const generated = @import("genz_options").generated_analysis;
const Statements = if (generated) @import("../../node/blocks.zig").Sequence else std.ArrayList(node.Statement);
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
        else => value: {
            const source = if (bind) try aggregate.bind(self, &scratch, expression) else expression;

            const conversion_mode: Mode = switch (mode) {
                .Borrow => .borrow,
                .Value => .value,
                .ValueLayout => .value_layout,
                .Layout => .layout,
                .Pointer => .pointer,
                .ViewLayout => .view_layout,
                .ViewValue => .view_value,
                .Construct, .IterationInput, .IterationOutput, .IterationCall, .TupleOrigin, .ListItems, .ListWrap, .ProjectOwnership => unreachable,
            };

            break :value try convert(self, &scratch, target, source, conversion_mode);
        },
    };

    result.* = .{ .root = @backingInt(value), .parts = scratch.parts.items, .last = scratch.last };

    return result;
}

pub fn convert(self: *Lower, body: anytype, id: ir.TypeId, value: node.ExpressionId, mode: Mode) Lower.Error!node.ExpressionId {
    if (!generated) return @import("conversion_seed.zig").convert(self, body, id, value, mode);
    if (!self.state_plan.represented(self.program, id)) return value;

    return Emission.lower(self, body, id, value, mode);
}

pub fn read(self: *Lower, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    var body: Statements = if (generated) self.builder.statementSequence(self.workspace) else .empty;

    defer if (generated) body.deinit();

    const source = try aggregate.bind(self, &body, value);
    const converted = try convert(self, &body, id, source, .value);

    return aggregate.finish(self, &body, converted);
}

pub const Emission = struct {
    const zx = @import("zx");
    const runner = @import("generated_prepare_state_conversion");
    const Request = std.meta.Child(runner.Input);
    const View = std.meta.Child(@FieldType(Request, "view"));
    const Source = std.meta.Child(@FieldType(View, "source"));
    const Conversion = std.meta.Child(@FieldType(Source, "source"));
    const Resources = std.meta.Child(@FieldType(Request, "resources"));
    const emitter = @import("generated_state_conversion_emit");
    const Call = std.meta.Child(emitter.Input);
    pub const Input = std.meta.Child(@FieldType(Call, "conversion"));
    pub const Capture = std.meta.Child(std.meta.Child(@FieldType(Input, "capture")));
    pub const PlanningMode = @FieldType(Conversion, "mode");

    pub fn lower(self: *Lower, body: anytype, id: ir.TypeId, value: node.ExpressionId, mode: Mode) Lower.Error!node.ExpressionId {
        return lowerWithStorage(self, body, body, id, value, mode);
    }
    pub fn lowerWithStorage(self: *Lower, borrow_storage: anytype, body: anytype, id: ir.TypeId, value: node.ExpressionId, mode: Mode) Lower.Error!node.ExpressionId {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = buffered.allocator();
        var boundary: Capture = undefined;
        const capture = captureBoundary(self, &boundary);
        const input = (try prepare(self, temporary, id, value, planningMode(mode), capture, true)) orelse return value;
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const call: Call = .{
            .writer = @ptrCast(&writer),
            .conversion = &input,
        };

        const published = emitter.executeIn(temporary, &call) catch |err| return failure(err);
        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try borrow_storage.append(unpackSpan(published.binding));
        try body.append(unpackSpan(published.body));

        return @fromBackingInt(published.root);
    }
    pub fn prepareMode(self: *Lower, temporary: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: PlanningMode, capture: ?*const Capture) Lower.Error!Input {
        return (try prepare(self, temporary, id, value, mode, capture, false)).?;
    }

    fn planningMode(mode: Mode) PlanningMode {
        return switch (mode) {
            inline else => |kind| @field(PlanningMode, @import("../../node/view.zig").pascal(@tagName(kind))),
        };
    }
    pub fn captureBoundary(self: *const Lower, storage: *Capture) ?*const Capture {
        const captured = self.capture orelse return null;
        storage.* = .{ .name = captured.name, .label = captured.label, .failure = @backingInt(captured.failure) };

        return storage;
    }
    fn prepare(self: *Lower, temporary: std.mem.Allocator, id: ir.TypeId, value: node.ExpressionId, mode: PlanningMode, capture: ?*const Capture, check_view: bool) Lower.Error!?Input {
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Conversion, "types")), self.program.types);

        const conversion: Conversion = .{
            .types = &types,
            .queries = zx.columns.slice(@FieldType(Conversion, "queries"), self.state_plan.queries),
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .root = @backingInt(id),
            .mode = mode,
        };

        const source: Source = .{ .source = &conversion, .states = @ptrCast(self.state_types), .views = @ptrCast(self.view_types) };
        const view: View = .{ .frame = @ptrCast(self), .source = &source };

        const tables: std.meta.Child(@FieldType(Resources, "types")) = .{
            .abi_types = @ptrCast(self.abi_types),
            .abi_layouts = @ptrCast(self.abi_layouts),
            .state_types = source.states,
            .state_layouts = @ptrCast(self.state_layouts),
            .views = source.views,
        };

        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const resources: Resources = .{
            .frame = view.frame,
            .writer = @ptrCast(&writer),
            .types = &tables,
            .table = zx.columns.pointer(@FieldType(Resources, "table"), &types),
            .referenced = self.state_plan.borrowed,
        };

        const serial = self.serial;
        const declarations = self.task_declarations.count();
        const request: Request = .{ .view = &view, .resources = &resources, .check_view = check_view };
        const prepared = (runner.executeIn(temporary, &request) catch |err| return failure(err)) orelse return null;

        std.debug.assert(serial == self.serial and declarations == self.task_declarations.count());

        return .{
            .plan = zx.columns.pointer(@FieldType(Input, "plan"), prepared.plan),
            .layouts = prepared.layouts,
            .targets = prepared.targets,
            .elements = prepared.elements,
            .origins = prepared.origins,
            .referenced = self.state_plan.borrowed,
            .value = @backingInt(value),
            .shared = self.shared_types,
            .capture = capture,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .serial = self.serial,
        };
    }

    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid state conversion"),
        };
    }
};

pub const Origin = struct {
    pub fn name(self: *const Lower, id: ir.TypeId) Lower.Error![]const u8 {
        if (!@import("genz_options").generated_analysis) return @import("origin_seed.zig").name(self, id);

        const origin_name = @import("generated_origin_name");
        const Input = std.meta.Child(origin_name.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        const input: Input = .{ .types = &types, .id = @backingInt(id) };

        return @import("zx").columns.invoke(origin_name.executeValue, self.allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }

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
