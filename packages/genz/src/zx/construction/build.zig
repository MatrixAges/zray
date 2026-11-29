const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("publication.zig");
const preparation = @import("generated_prepare_construction");
const generated = @import("generated_construction");

pub fn lower(self: *Lower, id: ir.TypeId, value: node.ExpressionId, layout: ?node.ExpressionId) Lower.Error!node.ExpressionId {
    const Preparation = std.meta.Child(preparation.Input);
    const index = @backingInt(id);
    const selected = self.state_active and self.state_plan.selected[index];
    const target = if (layout) |item| @backingInt(item) else null;
    const Borrow = std.meta.Child(@FieldType(Preparation, "borrow"));
    const Functions = std.meta.Child(@FieldType(Borrow, "functions"));
    const program: *const ir.Program = &self.program;
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Borrow, "types")), program.types);
    const nodes = self.builder.nodes;

    const functions: Functions = .{
        .output_types = program.functions.output_types,
        .native_modules = program.functions.native_modules,
        .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), program.functions.expressions),
        .stores = zx.columns.slice(@FieldType(Functions, "stores"), program.functions.stores),
        .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), program.functions.contracts),
    };

    const borrow: Borrow = .{
        .types = &types,
        .functions = &functions,
        .expressions = zx.columns.pointer(@FieldType(Borrow, "expressions"), &program.expressions),
        .stores = zx.columns.pointer(@FieldType(Borrow, "stores"), &program.stores),
        .contracts = zx.columns.pointer(@FieldType(Borrow, "contracts"), &program.contracts),
        .output_type = @backingInt(program.output_type),
        .function_limit = if (self.self_function) |function| @backingInt(function) else program.functions.count(),
        .value_kind = zx.columns.view(@FieldType(Borrow, "value_kind"), nodes.expressions.tags.items[@backingInt(value)]),
        .iteration = self.iteration_value != null or self.loop_fields != null,
        .referenced = self.state_plan.referenced(id),
    };

    const request: Preparation = .{
        .frame = @ptrCast(self),
        .id = index,
        .active = self.state_active,
        .selected = selected,
        .borrow = &borrow,
        .target = target,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const serial = self.serial;
    const declarations = self.task_declarations.count();
    const statements = self.builder.nodes.statements.tags.items.len;
    const references = self.referenceBatches();
    const temporary = buffered.allocator();
    const resources = preparation.executeValue(temporary, &request) catch |err| return publication.failure(err);
    const CallRequest = std.meta.Child(generated.Input);
    const Request = std.meta.Child(@FieldType(CallRequest, "request"));
    const Input = std.meta.Child(@FieldType(Request, "construction"));
    const kind = self.program.typeOf(id);
    const ast = @import("publication.zig").borrowExpressionColumns(std.meta.Child(@FieldType(Input, "ast")), self);

    std.debug.assert(serial == self.serial and declarations == self.task_declarations.count());
    std.debug.assert(statements == self.builder.nodes.statements.tags.items.len and references == self.referenceBatches());

    const construction: Input = .{
        .mode = @fromBackingInt(@backingInt(resources.mode)),
        .ast = &ast,
        .value = @backingInt(value),
        .layout = resources.layout,
        .type_expr = resources.type_expr,
        .storage_layout = resources.storage_layout,
        .is_tuple = kind == .tuple,
        .arity = if (kind == .tuple) kind.tuple.len else 0,
        .capture = if (self.capture) |capture| &.{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) } else null,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .serial = self.serial,
    };

    const request_body: Request = .{ .construction = &construction, .target = target, .origin = selected };
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const call: CallRequest = .{ .frame = @ptrCast(self), .writer = @ptrCast(&writer), .request = &request_body };
    const root = generated.executeIn(temporary, &call) catch |err| return publication.failure(err);

    return @fromBackingInt(root);
}
