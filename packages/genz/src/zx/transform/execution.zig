const publication = @import("../construction/publication.zig");
const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const entry = zx.facade.Operation(@import("generated_execution_genz_heavy_facade"), "ExecuteTransform", "execute_transform");
const Request = zx.facade.DerefOne(entry.Input);
const Input = zx.facade.DerefField(Request, "source");
const Ast = zx.facade.DerefField(Input, "ast");
const Elements = zx.facade.DerefField(Ast, "elements");
const Conversion = @import("../state_value/conversion.zig").Emission;
const Sort = zx.facade.DerefOptionalField(Input, "sort");
const SortErrors = zx.facade.DerefField(Sort, "error_source");
const Facts = zx.facade.DerefField(Input, "facts");
const Index = zx.facade.DerefField(Input, "index");
const RenewalSource = zx.facade.DerefOptionalField(Input, "renewal_source");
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

    const types = ir.TypeTable.borrow(zx.facade.DerefField(Elements, "types"), self.program.types);
    const elements: Elements = .{ .types = zx.facade.ref(@FieldType(Elements, "types"), &types), .active = self.state_active, .selected = self.state_plan.selected, .element_storage = self.state_plan.element_storage };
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
    const SortErrorFunctions = zx.facade.DerefField(SortErrors, "functions");
    const SortErrorExtField = @FieldType(SortErrorFunctions, "external");
    var sort_error_functions: SortErrorFunctions = undefined;
    var sort_error_functions_ext: zx.facade.DerefOne(SortErrorExtField) = undefined;

    if (is_sort) ir.FunctionTable.bind(SortErrorFunctions, &sort_error_functions, &sort_error_functions_ext, &program.functions);

    const ast_val: Ast = .{
        .writer = zx.columns.pointer(@FieldType(Ast, "writer"), &writer),
        .lower = @ptrCast(self),
        .elements = zx.facade.ref(@FieldType(Ast, "elements"), &elements),
        .conversion = zx.columns.pointer(@FieldType(Ast, "conversion"), &conversion),
        .names = self.names,
        .used = self.used,
    };

    const sort_errors_val: SortErrors = if (is_sort) .{
        .functions = zx.facade.ref(@FieldType(SortErrors, "functions"), &sort_error_functions),
        .contracts = zx.columns.borrow(@FieldType(SortErrors, "contracts"), &program.contracts),
        .known = self.function_errors,
    } else undefined;

    const sort_val: Sort = if (is_sort) .{
        .auxiliary_base = self.task_declarations.count(),
        .environment = @backingInt(transform.initial.?),
        .reusable = self.plan.get(context.id).in_place,
        .error_source = zx.facade.ref(@FieldType(Sort, "error_source"), &sort_errors_val),
        .control = zx.columns.pointer(@FieldType(Sort, "control"), program.body.control),
        .root = if (program.body.root) |root| @backingInt(root) else null,
        .stores = program.stores.count() != 0,
        .worker_writer = zx.columns.pointer(@FieldType(Sort, "worker_writer"), &worker_ast),
        .worker_conversion = zx.columns.pointer(@FieldType(Sort, "worker_conversion"), &worker_conversion),
        .worker_names = worker.names,
        .worker_used = worker.used,
        .worker_state_active = worker.state_active,
    } else undefined;

    const facts_val: Facts = .{
        .symbol_types = program.symbols.types,
        .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
    };

    const index_val = zx.columns.view(Index, previous);

    const input: Input = .{
        .ast = zx.facade.ref(@FieldType(Input, "ast"), &ast_val),
        .sort = if (is_sort) zx.facade.ref(@FieldType(Input, "sort"), &sort_val) else null,
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .facts = zx.facade.ref(@FieldType(Input, "facts"), &facts_val),
        .index = zx.facade.ref(@FieldType(Input, "index"), &index_val),
        .parameters = @import("../../node/view.zig").slice([]const u32, transform.parameters),
        .kind = @fromBackingInt(@backingInt(transform.kind)),
        .id = @backingInt(context.id),
        .target = @backingInt(transform.target),
        .reusable = self.plan.get(context.id).in_place,
        .scratch = self.scratchFor(context.id),
        .body_expr = @backingInt(transform.body),
        .initial = if (transform.initial) |initial| @backingInt(initial) else null,
        .inline_lists = if (self.iteration_value) |iteration| iteration.inline_lists else false,
        .may_grow = self.may_grow,
        .shared = self.shared_types,
        .renewal_source = if (renewal_source) |rs| zx.facade.ref(@FieldType(Input, "renewal_source"), rs) else null,
    };

    const Phase = zx.facade.DerefField(Request, "phase");
    var request: Request = .{ .source = zx.facade.ref(@FieldType(Request, "source"), &input), .phase = .Start };
    var value = try step(temporary, &request);

    switch (value) {
        .SortWorker => |prepared_raw| {
            const prepared = zx.facade.val(prepared_raw);
            const SortValue = zx.facade.DerefField(Phase, "SortValue");
            const SortBody = zx.facade.DerefField(Phase, "SortBody");
            const SortBodyState = zx.facade.DerefField(SortBody, "state");
            const bindings = prepared.worker.bindings;

            defer @import("../scope/reuse.zig").applyNames(self, bindings.restore);

            worker.state_symbols.state = @import("../members.zig").fromSlices(bindings.count, bindings.keys, bindings.buckets);

            for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

            const body_val = @backingInt(try worker.expr(@fromBackingInt(prepared.worker.source.body_expr)));
            const sort_val_req: SortValue = .{ .prepared = prepared.prepared, .worker = prepared.worker, .value = body_val };

            request.phase = .{ .SortValue = zx.facade.ref(@FieldType(Phase, "SortValue"), &sort_val_req) };

            const lowered = zx.facade.val((try step(temporary, &request)).SortLowered);

            const body_state: SortBodyState = .{
                .uses_allocator = worker.uses_allocator,
                .uses_io = worker.uses_io,
                .uses_process = worker.uses_process,
                .used = worker.used,
                .names = worker.names,
                .references = worker.reference_storage.items,
            };

            const sort_body_req: SortBody = .{
                .prepared = prepared.prepared,
                .worker = prepared.worker,
                .lowered = zx.facade.ref(@FieldType(SortBody, "lowered"), &lowered),
                .state = zx.facade.ref(@FieldType(SortBody, "state"), &body_state),
            };

            request.phase = .{ .SortBody = zx.facade.ref(@FieldType(Phase, "SortBody"), &sort_body_req) };
            value = try step(temporary, &request);
        },
        .Scope => |ready_raw| {
            const ready = zx.facade.val(ready_raw);
            const scope_val = zx.facade.val(ready.scope);

            current.* = @import("../members.zig").fromSlices(ready.members.count, ready.members.keys, ready.members.buckets);
            request.phase = .{ .Scope = zx.facade.ref(@FieldType(Phase, "Scope"), &scope_val) };
            value = try step(temporary, &request);
        },
        else => {},
    }

    const Receipt = zx.facade.DerefField(Phase, "Receipt");

    while (value == .Work) {
        const work = zx.facade.val(value.Work);
        const previous_pointer = self.allow_borrowed_pointer;
        self.allow_borrowed_pointer = false;

        const resolved = blk: {
            defer self.allow_borrowed_pointer = previous_pointer;

            break :blk try self.expr(@fromBackingInt(work.child));
        };

        const receipt: Receipt = .{
            .work = zx.facade.ref(@FieldType(Receipt, "work"), &work),
            .value = @backingInt(resolved),
        };

        request.phase = .{ .Receipt = zx.facade.ref(@FieldType(Phase, "Receipt"), &receipt) };
        value = try step(temporary, &request);
    }

    if (value == .Collection) {
        const collection = zx.facade.val(value.Collection);

        self.used[collection.source.element_symbol] = true;
        request.phase = .{ .Collection = zx.facade.ref(@FieldType(Phase, "Collection"), &collection) };
        value = try step(temporary, &request);
    }

    return @fromBackingInt(value.Root);
}

fn step(temporary: std.mem.Allocator, request: *const Request) Error!entry.ValueOutput {
    return entry.executeCanonical(temporary, request.*) catch |err| return publication.failure(err);
}
