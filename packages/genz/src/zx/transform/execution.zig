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

    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Elements, "types")), self.program.types);
    const elements: Elements = .{ .types = &types, .active = self.state_active, .selected = self.state_plan.selected, .element_storage = self.state_plan.element_storage };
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
    const is_sort = transform.kind == .sort;
    const scope = @import("../functions/scope.zig");
    var worker: Lower = if (is_sort) scope.inherit(self, .Sort) else undefined;

    if (is_sort) try scope.reserve(&worker, self.allocator, .Sort);

    const worker_writer = if (is_sort) publication.Writer.init(&worker) else undefined;
    const worker_ast = if (is_sort) worker_writer.bind() else undefined;
    var worker_types: Conversion.Types = undefined;
    var worker_tables: Conversion.Tables = undefined;
    const worker_conversion = if (is_sort) Conversion.borrowSource(&worker, &worker_ast, &worker_types, &worker_tables) else undefined;
    const SortErrorFunctions = std.meta.Child(@FieldType(SortErrors, "functions"));
    const SortErrorExtField = @FieldType(SortErrorFunctions, "external");
    var sort_error_functions: SortErrorFunctions = undefined;
    var sort_error_functions_ext: if (@typeInfo(SortErrorExtField) == .pointer) std.meta.Child(SortErrorExtField) else SortErrorExtField = undefined;

    if (is_sort) ir.FunctionTable.bind(SortErrorFunctions, &sort_error_functions, &sort_error_functions_ext, &program.functions);

    const input: Input = .{
        .ast = &.{
            .writer = @ptrCast(&writer),
            .lower = @ptrCast(self),
            .elements = &elements,
            .conversion = zx.columns.pointer(@FieldType(Ast, "conversion"), &conversion),
            .names = self.names,
            .used = self.used,
        },
        .sort = if (is_sort) &@as(Sort, .{
            .auxiliary_base = self.task_declarations.count(),
            .environment = @backingInt(transform.initial.?),
            .reusable = self.plan.get(context.id).in_place,
            .error_source = &.{
                .functions = &sort_error_functions,
                .contracts = zx.columns.pointer(@FieldType(SortErrors, "contracts"), &program.contracts),
                .known = self.function_errors,
            },
            .control = zx.columns.pointer(@FieldType(Sort, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .stores = program.stores.count() != 0,
            .worker_writer = @ptrCast(&worker_ast),
            .worker_conversion = zx.columns.pointer(@FieldType(Sort, "worker_conversion"), &worker_conversion),
            .worker_names = worker.names,
            .worker_used = worker.used,
            .worker_state_active = worker.state_active,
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

    var request: Request = .{ .source = &input, .scope = null, .collection = null, .sort_value = null, .sort_body = null, .receipt = null };
    var value = try step(temporary, &request);

    if (value.sort_worker) |prepared| {
        const bindings = prepared.worker.bindings;

        defer @import("../scope/reuse.zig").applyNames(self, bindings.restore);

        worker.state_symbols.state = @import("../members.zig").fromSlices(bindings.count, bindings.keys, bindings.buckets);

        for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

        const body_val = @backingInt(try worker.expr(@fromBackingInt(prepared.worker.source.body_expr)));
        request.sort_value = &.{ .prepared = prepared.prepared, .worker = prepared.worker, .value = body_val };

        const lowered = (try step(temporary, &request)).sort_lowered.?;

        request.sort_value = null;

        request.sort_body = &.{
            .prepared = prepared.prepared,
            .worker = prepared.worker,
            .lowered = lowered,
            .state = &.{
                .uses_allocator = worker.uses_allocator,
                .uses_io = worker.uses_io,
                .uses_process = worker.uses_process,
                .used = worker.used,
                .names = worker.names,
                .references = worker.reference_storage.items,
            },
        };

        value = try step(temporary, &request);
        request.sort_body = null;
    } else if (value.members) |members| {
        current.* = @import("../members.zig").fromSlices(members.count, members.keys, members.buckets);
        request.scope = value.scope;
        value = try step(temporary, &request);
    }

    value = try @import("../expressions/evaluate.zig").runExchange(entry, self, temporary, &request, value);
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
