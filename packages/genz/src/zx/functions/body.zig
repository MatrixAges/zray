const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = @import("generated_lower_function_body");
const Execution = std.meta.Child(entry.Input);
const BodyInput = std.meta.Child(@FieldType(Execution, "source"));
const Outcome = std.meta.Child(entry.Output);
const Reply = std.meta.Child(@FieldType(Execution, "reply"));
const PreludeState = std.meta.Child(@typeInfo(@FieldType(Reply, "prelude")).optional.child);

const Host = struct {
    parent: *Lower,
    predicate: *Lower,
    value_scope: Value.Scope = .{},
    fn run(self: *@This(), arena: std.mem.Allocator, input: *const BodyInput) Error!Result {
        const body = self.parent;
        const empty: Reply = .{ .statements = 0, .predicate = null, .prelude = null, .references = &.{} };
        var reply = empty;
        var request: Execution = .{ .source = input, .state = null, .reply = &reply };
        var prelude_state: PreludeState = undefined;

        while (true) {
            const outcome = entry.executeIn(arena, &request) catch |err| return publication.failure(err);

            if (outcome.result) |result| return result;

            reply = empty;

            if (outcome.open_value) |value| {
                try self.value_scope.open(body, value.mode);
                if (value.reset) @import("context.zig").reset(body, .Body);
            } else if (outcome.prepare) |prepare| {
                const placement = prepare.placement;

                body.placement = .{
                    .scratch_sites = placement.sites,
                    .scratch_loops = placement.iterations,
                    .store_backed = placement.store_backed,
                    .ephemeral_getters = placement.ephemeral_getters,
                };

                try @import("context.zig").prepare(body, prepare.errors);
            } else if (outcome.statements != null) {
                reply.statements = publication.packSpan(try body.statements(body.program.body.block()));
            } else if (outcome.open_predicate) |predicate| {
                try self.predicateScope(predicate.row);

                reply.predicate = @backingInt(try self.predicate.expr(@fromBackingInt(predicate.expression)));
            } else if (outcome.close_predicate != null) {
                try self.predicateScope(null);
            } else if (outcome.read_prelude != null) {
                prelude_state = .{
                    .uses_allocator = body.uses_allocator,
                    .uses_scratch = body.placement.used,
                    .loop_scratch = body.placement.scratch_loops.len != 0,
                    .uses_io = body.uses_io,
                    .uses_process = body.uses_process,
                    .uses_context = body.uses_context,
                    .used_input = body.used[0],
                    .auxiliary_base = @intCast(body.task_declarations.count()),
                };

                reply.prelude = &prelude_state;
            } else if (outcome.publish) |prelude| {
                _ = try body.task_declarations.appendConstants(body.allocator, prelude.declarations, true);
                body.uses_io = prelude.uses_io;
                reply.references = body.reference_storage.items;
            }

            request.state = outcome.state;
        }
    }
    fn predicateScope(self: *@This(), index: ?u64) Error!void {
        const scope = @import("scope.zig");

        if (index) |row| {
            const predicate = self.predicate;
            const parent = self.parent;

            predicate.* = scope.inherit(parent, .Predicate);

            scope.installPredicate(&predicate.program, &parent.program.contracts, @intCast(row));

            try predicate.refreshEntry();
            try scope.reserve(predicate, parent.allocator, .Predicate);
        } else {
            scope.publish(self.parent, self.predicate, .Predicate);
        }
    }
};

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

    const value_mode: @FieldType(BodyInput, "value_mode") = if (request.aggregate) &.{
        .input = @fromBackingInt(@backingInt(queries[@backingInt(program.input_type)])),
        .output = @fromBackingInt(@backingInt(queries[@backingInt(program.output_type)])),
        .kinds = program.types.kinds,
        .first = program.types.first,
        .output_type = @backingInt(program.output_type),
        .state_active = self.state_active,
        .public_value = self.public_value_output,
    } else null;

    if (!request.aggregate and !request.prototype_only) @import("context.zig").reset(self, .Body);

    const Input = BodyInput;
    const Contracts = std.meta.Child(@FieldType(Input, "contracts"));
    const Transaction = std.meta.Child(@FieldType(Input, "transaction"));
    const body = self.program.body;
    const block = body.block();
    var predicate: Lower = undefined;
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const Placement = std.meta.Child(@FieldType(Input, "placement"));
    const ErrorSource = std.meta.Child(@FieldType(Input, "error_source"));

    const contracts: Contracts = .{
        .writer = @ptrCast(&writer),
        .kinds = zx.columns.slice(@FieldType(Contracts, "kinds"), self.program.contracts.kinds),
        .predicates = self.program.contracts.predicates,
    };

    const transaction: Transaction = .{
        .mode = @fromBackingInt(@backingInt(self.program.store_mode)),
        .name = self.pending_name,
        .control = zx.columns.pointer(@FieldType(Transaction, "control"), block.control),
        .first = block.first,
        .count = block.len,
        .block = if (body.root) |root| @backingInt(root) else null,
    };

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .name = request.name,
        .input_id = @backingInt(self.program.input_type),
        .output_id = @backingInt(self.program.output_type),
        .store_count = self.program.stores.count(),
        .exported = request.exported,
        .inlined = self.entry_flags.inlined,
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .value = self.value_output,
        .value_mode = value_mode,
        .public_value = self.public_value_output,
        .thread = self.thread_state,
        .placement = &.{
            .expressions = zx.columns.pointer(@FieldType(Placement, "expressions"), @as(*const zx.ir.ExpressionTable, &self.program.expressions)),
            .symbols = self.program.symbols.count(),
            .types = &zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Placement, "types")), self.program.types),
            .native_modules = self.program.functions.native_modules,
            .pure = self.pure_functions,
            .tasks = self.entry_flags.tasks,
            .functions = &zx.columns.borrow(std.meta.Child(@FieldType(Placement, "functions")), @as(*const zx.ir.FunctionTable, &self.program.functions)),
        },
        .contracts = &contracts,
        .transaction = &transaction,
        .error_source = &.{
            .functions = &zx.columns.borrow(std.meta.Child(@FieldType(ErrorSource, "functions")), @as(*const zx.ir.FunctionTable, &self.program.functions)),
            .contracts = zx.columns.pointer(@FieldType(ErrorSource, "contracts"), @as(*const zx.ir.ContractTable, &self.program.contracts)),
            .known = self.function_errors,
        },
        .selected_function = if (self.self_function) |id| @backingInt(id) else null,
        .prototype_only = request.prototype_only,
        .prototype_errors = request.errors,
        .adapter = if (request.adapter) |adapter| @backingInt(adapter) else null,
    };

    defer if (!request.prototype_only) {
        self.placement = .{};
    };

    var host: Host = .{ .parent = self, .predicate = &predicate };

    defer host.value_scope.close(self);

    return host.run(temporary, &input);
}

pub fn prototype(self: *Lower, name: []const u8, exported: bool) Error!node.Function {
    const errors = try zx.error_effects.programWith(self.allocator, self.program, self.function_errors);

    return @import("../signature/seed.zig").build(self, name, exported, errors);
}

pub const Prelude = struct {
    pub const Flags = struct { exported: bool, io: bool, process: bool };

    pub fn emit(self: *Lower, flags: Flags) Lower.Error!node.Block {
        var body: std.ArrayList(node.Statement) = .empty;

        try @import("prelude/seed.zig").append(self, &body, flags);

        return self.builder.statements(body.items);
    }
};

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
    pub fn lower(self: *Lower, name: []const u8, signature: bool) Error!node.Declaration {
        var scope: Scope = .{};

        defer scope.close(self);

        try scope.open(self, @import("../value_call/seed.zig").functionMode(self));

        return if (signature) .{ .function = try self.prototype(name, false) } else self.function(name, false);
    }
};
