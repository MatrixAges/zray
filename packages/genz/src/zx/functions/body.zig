const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerFunctionBody", "lower_function_body");
const Execution = std.meta.Child(entry.Input);
const BodyInput = std.meta.Child(@FieldType(Execution, "source"));
const Outcome = std.meta.Child(entry.Output);
const Reply = std.meta.Child(@FieldType(Execution, "reply"));
const PreludeState = std.meta.Child(@typeInfo(@FieldType(Reply, "prelude")).optional.child);
pub const Result = @typeInfo(@FieldType(Outcome, "result")).optional.child;

pub const Request = struct {
    name: []const u8,
    exported: bool = false,
    prototype_only: bool = false,
    aggregate: bool = false,
    errors: ?[]const []const u8 = null,
    adapter: ?node.ExpressionId = null,
};

pub fn run(self: *Lower, temporary: std.mem.Allocator, request: Request) Error!Result {
    const program = &self.program;
    const queries = self.state_plan.queries;
    const value_mode: @FieldType(BodyInput, "value_mode") = if (request.aggregate) &.{ .input = @fromBackingInt(@backingInt(queries[@backingInt(program.input_type)])), .output = @fromBackingInt(@backingInt(queries[@backingInt(program.output_type)])), .kinds = program.types.kinds, .first = program.types.first, .output_type = @backingInt(program.output_type), .state_active = self.state_active, .public_value = self.public_value_output } else null;

    if (!request.aggregate and !request.prototype_only) @import("context.zig").reset(self, .Body);

    const Contracts = std.meta.Child(@FieldType(BodyInput, "contracts"));
    const Transaction = std.meta.Child(@FieldType(BodyInput, "transaction"));
    const Placement = std.meta.Child(@FieldType(BodyInput, "placement"));
    const ErrorSource = std.meta.Child(@FieldType(BodyInput, "error_source"));
    const block = program.body.block();
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Placement, "types")), program.types);
    const functions = zx.columns.borrow(std.meta.Child(@FieldType(Placement, "functions")), @as(*const zx.ir.FunctionTable, &program.functions));
    const ErrorFunctions = std.meta.Child(@FieldType(ErrorSource, "functions"));
    const ErrorExtField = @FieldType(ErrorFunctions, "external");
    var error_functions: ErrorFunctions = undefined;
    var error_functions_ext: if (@typeInfo(ErrorExtField) == .pointer) std.meta.Child(ErrorExtField) else ErrorExtField = undefined;

    zx.ir.FunctionTable.bind(ErrorFunctions, &error_functions, &error_functions_ext, &program.functions);

    const input: BodyInput = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .name = request.name,
        .input_id = @backingInt(program.input_type),
        .output_id = @backingInt(program.output_type),
        .store_count = program.stores.count(),
        .exported = request.exported,
        .inlined = self.entry_flags.inlined,
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .value = self.value_output,
        .value_mode = value_mode,
        .public_value = self.public_value_output,
        .thread = self.thread_state,
        .placement = &.{ .expressions = zx.columns.pointer(@FieldType(Placement, "expressions"), @as(*const zx.ir.ExpressionTable, &program.expressions)), .symbols = program.symbols.count(), .types = &types, .externals = program.functions.externals, .pure = self.pure_functions, .tasks = self.entry_flags.tasks, .functions = &functions },
        .contracts = &.{ .writer = @ptrCast(&writer), .kinds = zx.columns.slice(@FieldType(Contracts, "kinds"), program.contracts.kinds), .predicates = program.contracts.predicates },
        .transaction = &.{ .mode = @fromBackingInt(@backingInt(program.store_mode)), .name = self.pending_name, .control = zx.columns.pointer(@FieldType(Transaction, "control"), block.control), .first = block.first, .count = block.len, .block = if (program.body.root) |root| @backingInt(root) else null },
        .error_source = &.{ .functions = &error_functions, .contracts = zx.columns.pointer(@FieldType(ErrorSource, "contracts"), @as(*const zx.ir.ContractTable, &program.contracts)), .known = self.function_errors },
        .selected_function = if (self.self_function) |id| @backingInt(id) else null,
        .prototype_only = request.prototype_only,
        .prototype_errors = request.errors,
        .adapter = if (request.adapter) |adapter| @backingInt(adapter) else null,
        .names_count = self.names.len,
        .used_count = self.used.len,
        .read_count = self.cache_reads.len,
    };

    defer if (!request.prototype_only) {
        self.placement = .{};
    };

    var value_scope: Value.Scope = .{};

    defer value_scope.close(self);

    const empty: Reply = .{ .statements = 0, .predicate = null, .prelude = null, .references = &.{} };
    var reply = empty;
    var req: Execution = .{ .source = &input, .state = null, .reply = &reply };
    var prelude_state: PreludeState = undefined;

    while (true) {
        const outcome = entry.executeIn(temporary, &req) catch |err| return publication.failure(err);

        if (outcome.result) |result| return result;

        reply = empty;

        if (outcome.open_value) |value| {
            try value_scope.open(self, value.mode);
            if (value.reset) @import("context.zig").reset(self, .Body);
        } else if (outcome.prepare) |prepare| {
            self.placement = .{ .scratch_sites = prepare.placement.sites, .scratch_loops = prepare.placement.iterations, .store_backed = prepare.placement.store_backed, .ephemeral_getters = prepare.placement.ephemeral_getters };

            for (self.names, prepare.names) |*dst, src| dst.* = try self.allocator.dupe(u8, src);

            @memset(self.used, prepare.used_fill);
            @memset(self.cache_reads, prepare.read_fill);

            self.allows_allocation = prepare.allows_allocation;
            reply.statements = publication.packSpan(try self.statements(program.body.block()));
        } else if (outcome.open_predicate) |predicate| {
            const scope = @import("scope.zig");
            var pred = scope.inherit(self, .Predicate);

            scope.installPredicate(&pred.program, &program.contracts, @intCast(predicate.row));

            try pred.refreshEntry();
            try scope.reserve(&pred, self.allocator, .Predicate);

            reply.predicate = @backingInt(try pred.expr(@fromBackingInt(predicate.expression)));

            scope.publish(self, &pred, .Predicate);
        } else if (outcome.read_prelude != null) {
            prelude_state = .{ .uses_allocator = self.uses_allocator, .uses_scratch = self.placement.used, .loop_scratch = self.placement.scratch_loops.len != 0, .uses_io = self.uses_io, .uses_process = self.uses_process, .uses_context = self.uses_context, .used_input = self.used[0], .auxiliary_base = @intCast(self.task_declarations.count()) };
            reply.prelude = &prelude_state;
        } else if (outcome.publish) |prelude| {
            _ = try self.task_declarations.appendConstants(self.allocator, prelude.declarations, true);
            self.uses_io = prelude.uses_io;
            reply.references = self.reference_storage.items;
        }

        req.state = outcome.state;
    }
}

pub const Value = struct {
    const state = @import("../state_value/root.zig");
    const argument: zx.ir.SymbolId = @fromBackingInt(0);

    const Scope = struct {
        representation: @typeInfo(@typeInfo(@TypeOf(state.enter)).@"fn".return_type.?).error_union.payload = null,
        output: ?state.Scope.Frame(.Value) = null,
        fn open(self: *Scope, lowering: *Lower, mode: anytype) Error!void {
            if (mode.enter) self.representation = try state.enter(lowering);
            if (mode.bind_input) try lowering.state_symbols.put(lowering.allocator, argument, {});

            self.output = state.Scope.activate(lowering, .Value, .{ .value_output = mode.value_output });
        }
        fn close(self: *const Scope, lowering: *Lower) void {
            if (self.output) |saved| {
                saved.restore();

                _ = lowering.state_symbols.remove(argument);
            }

            if (self.representation) |saved| saved.restore();
        }
    };
};
