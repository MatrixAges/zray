const publication = @import("../construction/publication.zig");
const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteTransform", "execute_transform");
const Request = std.meta.Child(entry.Input);
const Input = std.meta.Child(@FieldType(Request, "source"));
const Ast = std.meta.Child(@FieldType(Input, "ast"));
const Elements = std.meta.Child(@FieldType(Ast, "elements"));
const Conversion = @import("../state_value/conversion.zig").Emission;
const Sort = std.meta.Child(std.meta.Child(@FieldType(Input, "sort")));
const SortErrors = std.meta.Child(@FieldType(Sort, "error_source"));
const Facts = std.meta.Child(@FieldType(Input, "facts"));
const Index = std.meta.Child(@FieldType(Input, "index"));
const RenewalSource = std.meta.Child(std.meta.Child(@FieldType(Input, "renewal_source")));
const RenewalWorkspace = @import("../growth.zig").RenewalWorkspace;
const Error = Lower.Error;

const Context = struct {
    lowering: *Lower,
    id: ir.ExprId,
    transform: ir.Transform,
};

pub fn lower(self: *Lower, id: ir.ExprId, transform: ir.Transform) Error!node.ExpressionId {
    var context: Context = .{
        .lowering = self,
        .id = id,
        .transform = transform,
    };

    if (transform.kind == .reduce and self.plan.renewals.keys.len != 0) {
        const type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(id)]);

        return RenewalWorkspace.run(&context, RenewalSource, .{ .type_id = type_id, .roots = &.{} }, execute);
    }

    var arena = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    return execute(&context, scratch.allocator(), null);
}

fn execute(context: *Context, temporary: std.mem.Allocator, renewal_source: ?*const RenewalSource) Error!node.ExpressionId {
    const self = context.lowering;
    const transform = context.transform;

    comptime @import("../../node/view.zig").compatible(@FieldType(ir.Transform, "kind"), @FieldType(Input, "kind"));

    var types: std.meta.Child(@FieldType(Elements, "types")) = undefined;
    const elements = @import("../state_value/element_emission.zig").borrowSource(Elements, self, &types);
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    var conversion_types: Conversion.Types = undefined;
    var conversion_tables: Conversion.Tables = undefined;
    const conversion = Conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);
    const current = self.state_symbols.current();
    const previous = current.*;

    defer if (transform.kind != .sort) {
        current.* = previous;
    };

    const program: *const ir.Program = &self.program;

    const input: Input = .{
        .ast = &.{
            .writer = @ptrCast(&writer),
            .lower = @ptrCast(self),
            .elements = &elements,
            .conversion = zx.columns.pointer(@FieldType(Ast, "conversion"), &conversion),
            .names = self.names,
            .used = self.used,
        },
        .sort = if (transform.kind == .sort) &@as(Sort, .{
            .auxiliary_base = self.task_declarations.count(),
            .environment = @backingInt(transform.initial.?),
            .reusable = self.plan.get(context.id).in_place,
            .error_source = &.{
                .functions = &zx.columns.borrow(std.meta.Child(@FieldType(SortErrors, "functions")), &program.functions),
                .contracts = zx.columns.pointer(@FieldType(SortErrors, "contracts"), &program.contracts),
                .known = self.function_errors,
            },
            .control = zx.columns.pointer(@FieldType(Sort, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .stores = program.stores.count() != 0,
        }) else null,
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .facts = &.{
            .symbol_types = program.symbols.types,
            .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
        },
        .index = &zx.columns.view(Index, previous),
        .parameters = @import("../../node/view.zig").slice([]const u32, transform.parameters),
        .kind = @fromBackingInt(@backingInt(transform.kind)),
        .id = @backingInt(context.id),
        .target = @backingInt(transform.target),
        .scratch = self.scratchFor(context.id),
        .body_expr = @backingInt(transform.body),
        .initial = if (transform.initial) |initial| @backingInt(initial) else null,
        .inline_lists = if (self.iteration_value) |iteration| iteration.inline_lists else false,
        .may_grow = self.may_grow,
        .shared = self.shared_types,
        .renewal_source = renewal_source,
    };

    var request: Request = .{ .source = &input, .scope = null, .collection = null, .sorting = null, .receipt = null };
    var value = try step(temporary, &request);

    if (value.comparator) |prepared| {
        const result = try @import("../tasks/worker.zig").lowerComparator(self, prepared.source.id, prepared.child, prepared.source.errors);

        request.sorting = &.{
            .source = prepared.source,
            .name = prepared.name,
            .child = prepared.child,
            .comparator = &.{ .declaration = result.declaration, .io = result.io, .process = result.process },
        };

        value = try step(temporary, &request);
    } else if (value.members) |members| {
        current.* = .{
            .count = members.count,
            .keys = .{ .items = members.keys, .storage = .plain },
            .buckets = .{ .items = members.buckets, .storage = .plain },
        };

        request.scope = value.scope;
        value = try step(temporary, &request);
    }

    value = try @import("../expressions/exchange.zig").run(entry, self, temporary, &request, value);
    request.receipt = null;

    if (value.collection) |collection| {
        self.used[collection.source.element_symbol] = true;
        request.collection = collection;
        value = try step(temporary, &request);
    }

    return @fromBackingInt(value.root.?);
}

fn step(temporary: std.mem.Allocator, request: *const Request) Error!entry.Output {
    return entry.executeIn(temporary, request) catch |err| return publication.failure(err);
}
