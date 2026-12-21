const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerFunctionBody", "lower_function_body");
const Execution = zx.facade.DerefOne(entry.Input);
const BodyInput = zx.facade.DerefField(Execution, "source");
const Outcome = zx.facade.DerefOne(entry.Output);
const Reply = zx.facade.DerefField(Execution, "reply");
const PreludeState = zx.facade.DerefOptionalField(Reply, "prelude");
const DispatchReply = zx.facade.DerefOptionalField(Reply, "dispatch");
const StmtSync = zx.facade.DerefOptionalField(Reply, "stmt_sync");
const StmtReceipt = zx.facade.DerefOptionalField(Reply, "stmt_receipt");
const StatementsSource = zx.facade.DerefOptionalField(BodyInput, "statements");
const Transaction = zx.facade.DerefField(BodyInput, "transaction");
const TransactionSource = zx.facade.DerefField(Transaction, "source");
pub const Result = @typeInfo(@FieldType(Outcome, "result")).optional.child;

pub const Request = struct {
    name: []const u8,
    exported: bool = false,
    internal: bool = false,
    prototype_only: bool = false,
    aggregate: bool = false,
    errors: ?[]const []const u8 = null,
    adapter: ?node.ExpressionId = null,
};

pub fn run(self: *Lower, temporary: std.mem.Allocator, request: Request) Error!Result {
    const prior_borrow = self.borrow_input;
    self.borrow_input = false;
    defer self.borrow_input = prior_borrow;

    const program = &self.program;
    const queries = self.state_plan.queries;

    if (!request.aggregate and !request.prototype_only) @import("context.zig").reset(self, .Body);

    const Contracts = zx.facade.DerefField(BodyInput, "contracts");
    const Placement = zx.facade.DerefField(BodyInput, "placement");
    const ErrorSource = zx.facade.DerefField(BodyInput, "error_source");
    const block = program.body.block();
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const types = zx.ir.TypeTable.borrow(zx.facade.DerefField(Placement, "types"), program.types);
    const functions = zx.columns.borrow(zx.facade.DerefField(Placement, "functions"), @as(*const zx.ir.FunctionTable, &program.functions));
    const ErrorFunctions = zx.facade.DerefField(ErrorSource, "functions");
    const ErrorExtField = @FieldType(ErrorFunctions, "external");
    var error_functions: ErrorFunctions = undefined;
    var error_functions_ext: zx.facade.DerefOne(ErrorExtField) = undefined;

    zx.ir.FunctionTable.bind(ErrorFunctions, &error_functions, &error_functions_ext, &program.functions);

    const placement_val: Placement = .{
        .expressions = zx.columns.pointer(@FieldType(Placement, "expressions"), @as(*const zx.ir.ExpressionTable, &program.expressions)),
        .symbols = program.symbols.count(),
        .types = zx.facade.ref(@FieldType(Placement, "types"), &types),
        .externals = program.functions.externals,
        .pure = self.pure_functions,
        .local = self.local_functions,
        .function_errors = self.function_errors,
        .callee_allocates = self.callee_allocates,
        .opaque_types = self.opaque_types,
        .tasks = self.entry_flags.tasks,
        .functions = zx.facade.ref(@FieldType(Placement, "functions"), &functions),
        .current_fn = null,
        .heap_first = self.heap_first,
        .heap_flags = self.heap_flags,
    };

    const contracts_val: Contracts = .{
        .writer = zx.columns.pointer(@FieldType(Contracts, "writer"), &writer),
        .kinds = zx.columns.slice(@FieldType(Contracts, "kinds"), program.contracts.kinds),
        .predicates = program.contracts.predicates,
    };

    const tx_source_val: TransactionSource = .{
        .raw_mode = @fromBackingInt(@backingInt(program.store_mode)),
        .handles = program.stores.handles,
        .paths = program.stores.paths,
        .writable = program.stores.writable,
        .function_files = program.functions.files,
        .symbol_names = program.symbols.names,
    };

    const transaction_val: Transaction = .{
        .source = zx.facade.ref(@FieldType(Transaction, "source"), &tx_source_val),
        .name = self.pending_name,
        .control = zx.columns.pointer(@FieldType(Transaction, "control"), block.control),
        .first = block.first,
        .count = block.len,
        .block = if (program.body.root) |root| @backingInt(root) else null,
    };

    const error_source_val: ErrorSource = .{
        .functions = zx.facade.ref(@FieldType(ErrorSource, "functions"), &error_functions),
        .contracts = zx.columns.borrow(@FieldType(ErrorSource, "contracts"), @as(*const zx.ir.ContractTable, &program.contracts)),
        .known = self.function_errors,
    };

    const stmt_plain = !request.prototype_only and request.adapter == null;
    var stmt_src: StatementsSource = if (stmt_plain) .{ .function_modes = zx.columns.slice(@FieldType(StatementsSource, "function_modes"), program.functions.store_modes), .io_functions = self.io_functions, .modules = self.function_modules, .local_regular = self.local_regular_function, .state_active = self.state_active, .scalar = self.entry_flags.scalar, .symbol_types = program.symbols.types, .symbol_names = program.symbols.names, .selected = self.state_plan.selected, .constructed_outputs = self.constructed_outputs, .value_functions = self.value_functions } else undefined;
    var input: BodyInput = .{ .frame = @ptrCast(self), .writer = zx.columns.pointer(@FieldType(BodyInput, "writer"), &writer), .name = request.name, .input_id = @backingInt(program.input_type), .output_id = @backingInt(program.output_type), .store_count = program.stores.count(), .exported = request.exported, .inlined = self.entry_flags.inlined, .io = self.entry_flags.io, .process = self.entry_flags.process, .parallel = self.entry_flags.parallel, .aggregate = request.aggregate, .internal = request.internal, .state_active = self.state_active, .borrowed = self.state_plan.borrowed, .queries = zx.columns.slice(@FieldType(BodyInput, "queries"), queries), .value = self.value_output, .public_value = self.public_value_output, .thread = self.thread_state, .shared_types = self.shared_types, .placement = zx.facade.ref(@FieldType(BodyInput, "placement"), &placement_val), .contracts = zx.facade.ref(@FieldType(BodyInput, "contracts"), &contracts_val), .transaction = zx.facade.ref(@FieldType(BodyInput, "transaction"), &transaction_val), .error_source = zx.facade.ref(@FieldType(BodyInput, "error_source"), &error_source_val), .selected_function = if (self.self_function) |id| @backingInt(id) else null, .prototype_only = request.prototype_only, .prototype_errors = request.errors, .adapter = if (request.adapter) |adapter| @backingInt(adapter) else null, .names_count = self.names.len, .used_count = self.used.len, .read_count = self.cache_reads.len, .statements = if (stmt_plain) zx.facade.ref(@FieldType(BodyInput, "statements"), &stmt_src) else null };

    defer if (!request.prototype_only) {
        self.placement = .{};
    };

    var value_scope: Value.Scope = .{};

    defer value_scope.close(self);

    const Members = @import("../members.zig");
    var saved_state: @TypeOf(self.state_symbols.current().*) = undefined;
    var saved_stack: @TypeOf(self.stack_symbols.current().*) = undefined;
    var synced_symbols = false;

    defer if (synced_symbols) {
        self.state_symbols.current().* = saved_state;
        self.stack_symbols.current().* = saved_stack;
    };

    var selections: std.ArrayList(@FieldType(Lower, "cache").Binding) = .empty;

    errdefer while (selections.items.len != 0) selections.pop().?.restore();

    const empty: Reply = .{ .statements = 0, .predicate = null, .stmt_sync = null, .stmt_receipt = null, .prelude = null, .dispatch = null, .references = &.{} };
    var reply = empty;
    var req: Execution = .{ .source = zx.facade.ref(@FieldType(Execution, "source"), &input), .state = null, .reply = zx.facade.ref(@FieldType(Execution, "reply"), &reply) };
    var stmt_sync: StmtSync = undefined;
    var stmt_receipt: StmtReceipt = undefined;
    var prelude_state: PreludeState = undefined;
    var dispatch_reply: DispatchReply = undefined;

    while (true) {
        const outcome = entry.executeCanonical(temporary, req) catch |err| return publication.failure(err);

        if (outcome.effects) |eff| {
            self.uses_context = self.uses_context or eff.uses_context;
            self.uses_parallel = self.uses_parallel or eff.uses_parallel;
            self.uses_io = self.uses_io or eff.uses_io;
            self.uses_allocator = self.uses_allocator or eff.uses_parallel;
        }

        if (outcome.result) |result| return result;

        reply = empty;

        if (synced_symbols and outcome.stmt_work == null and outcome.stmt_binding == null) {
            self.state_symbols.current().* = saved_state;
            self.stack_symbols.current().* = saved_stack;

            synced_symbols = false;
        }

        if (outcome.open_value) |value| {
            try value_scope.open(self, value.mode, value.abi_state);
            if (value.reset) @import("context.zig").reset(self, .Body);

            self.borrow_input = value.borrow_input;
            input.state_active = self.state_active;
            input.value = self.value_output;

            if (stmt_plain) {
                stmt_src.state_active = self.state_active;
                input.statements = zx.facade.ref(@FieldType(BodyInput, "statements"), &stmt_src);
            }

            req.source = zx.facade.ref(@FieldType(Execution, "source"), &input);
        } else if (outcome.prepare) |prepare| {
            self.borrow_input = prepare.borrow_input;
            self.placement = .{ .scratch_sites = prepare.placement.sites, .scratch_loops = prepare.placement.iterations, .store_backed = prepare.placement.store_backed, .ephemeral_getters = prepare.placement.ephemeral_getters, .proven_bounds = prepare.proven_bounds };

            for (self.names, prepare.names) |*dst, src| dst.* = try self.allocator.dupe(u8, src);

            @memset(self.used, prepare.used_fill);
            @memset(self.borrowed_symbols, false);
            @memset(self.mutable_symbols, false);
            @memset(self.cache_reads, prepare.read_fill);

            self.allows_allocation = prepare.allows_allocation;

            if (prepare.txn_sym) |sym| self.used[@intCast(sym)] = true;

            if (outcome.state.?.stage == .Statements) {
                saved_state = self.state_symbols.current().*;
                saved_stack = self.stack_symbols.current().*;
                stmt_sync = .{ .names = self.names, .used = self.used, .symbols = Members.readStorage(&self.state_symbols, &self.stack_symbols, @FieldType(StmtSync, "symbols")) };
                reply.stmt_sync = zx.facade.ref(@FieldType(Reply, "stmt_sync"), &stmt_sync);
            }
        } else if (outcome.resolve_dispatch) |disp| {
            const d = try resolveDispatch(self, disp.cid, disp.force_regular);
            const has_stores = disp.cid < program.functions.stores.len and program.functions.stores[disp.cid].count() > 0;
            dispatch_reply = .{ .module = d.mod, .fn_name = d.name, .fn_is_value = d.is_val, .has_stores = has_stores };
            reply.dispatch = zx.facade.ref(@FieldType(Reply, "dispatch"), &dispatch_reply);
        } else if (outcome.stmt_work) |pending| {
            synced_symbols = true;

            Members.installStorage(&self.state_symbols, &self.stack_symbols, pending.symbols);

            stmt_receipt = try @import("../expressions/requests.zig").resolve(self, temporary, pending.work, StmtReceipt);
            stmt_sync = .{ .names = self.names, .used = self.used, .symbols = Members.readStorage(&self.state_symbols, &self.stack_symbols, @FieldType(StmtSync, "symbols")) };
            reply.stmt_receipt = zx.facade.ref(@FieldType(Reply, "stmt_receipt"), &stmt_receipt);
            reply.stmt_sync = zx.facade.ref(@FieldType(Reply, "stmt_sync"), &stmt_sync);
        } else if (outcome.stmt_binding) |binding| {
            if (binding.reference) |ref_id| {
                try selections.ensureUnusedCapacity(temporary, 1);

                selections.appendAssumeCapacity(try self.cache.bind(self.allocator, @fromBackingInt(binding.subject), @fromBackingInt(ref_id)));
            } else selections.pop().?.restore();

            stmt_sync = .{ .names = self.names, .used = self.used, .symbols = Members.readStorage(&self.state_symbols, &self.stack_symbols, @FieldType(StmtSync, "symbols")) };
            reply.stmt_sync = zx.facade.ref(@FieldType(Reply, "stmt_sync"), &stmt_sync);
        } else if (outcome.open_predicate) |predicate| {
            const scope = @import("scope.zig");
            var pred = scope.inherit(self, .Predicate);

            pred.borrow_input = self.borrow_input;

            scope.installPredicate(&pred.program, &program.contracts, @intCast(predicate.row));

            try pred.refreshEntry();
            try scope.reserve(&pred, self.allocator, .Predicate);

            reply.predicate = @backingInt(try pred.expr(@fromBackingInt(predicate.expression)));

            scope.publish(self, &pred, .Predicate);
        } else if (outcome.read_prelude != null) {
            prelude_state = .{
                .shared_types = self.shared_types,
                .uses_allocator = self.uses_allocator,
                .uses_scratch = self.placement.used,
                .loop_scratch = self.placement.scratch_loops.len != 0,
                .uses_io = self.uses_io,
                .uses_process = self.uses_process,
                .uses_context = self.uses_context,
                .used_input = if (self.used.len != 0) self.used[0] else false,
                .auxiliary_base = @intCast(self.task_declarations.count()),
            };

            reply.prelude = zx.facade.ref(@FieldType(Reply, "prelude"), &prelude_state);
        } else if (outcome.publish) |prelude| {
            _ = try self.task_declarations.appendConstants(self.allocator, prelude.declarations, true);
            self.uses_io = prelude.uses_io;
            reply.references = self.reference_storage.items;
        }

        req.reply = zx.facade.ref(@FieldType(Execution, "reply"), &reply);
        req.state = outcome.state;
    }
}

pub const Value = struct {
    const state = @import("../state_value/root.zig");
    const argument: zx.ir.SymbolId = @fromBackingInt(0);

    const Scope = struct {
        representation: @typeInfo(@typeInfo(@TypeOf(state.enter)).@"fn".return_type.?).error_union.payload = null,
        output: ?state.Scope.Frame(.Value) = null,
        saved_state: @FieldType(@FieldType(Lower, "state_symbols"), "state") = undefined,
        has_saved_state: bool = false,
        prior_abi_state: bool = false,
        has_abi_state: bool = false,
        fn open(self: *Scope, lowering: *Lower, mode: anytype, abi_state: bool) Error!void {
            self.prior_abi_state = lowering.abi_state;
            self.has_abi_state = true;
            lowering.abi_state = abi_state;

            if (mode.enter) self.representation = try state.enter(lowering);

            if (mode.bind_input) {
                self.saved_state = lowering.state_symbols.current().*;
                self.has_saved_state = true;

                try lowering.state_symbols.put(lowering.allocator, argument, {});
            }

            self.output = state.Scope.activate(lowering, .Value, .{ .value_output = mode.value_output });
        }
        fn close(self: *const Scope, lowering: *Lower) void {
            if (self.has_abi_state) lowering.abi_state = self.prior_abi_state;
            if (self.output) |saved| saved.restore();
            if (self.has_saved_state) lowering.state_symbols.current().* = self.saved_state;
            if (self.representation) |saved| saved.restore();
        }
    };
};

fn resolveDispatch(self: *Lower, cid: u32, force_regular: bool) Error!struct { mod: ?[]const u8, name: []const u8, is_val: bool } {
    const is_val = !force_regular and cid < self.value_functions.len and self.value_functions[cid];
    const mod = if (self.function_modules) |mods| mods[cid] else null;
    const name = if (self.function_modules != null) (if (is_val) "callValue" else "call") else if (is_val) try std.fmt.allocPrint(self.allocator, "function_{d}_value", .{cid}) else try std.fmt.allocPrint(self.allocator, "function_{d}", .{cid});

    if (self.function_modules == null) {
        const req_facade = @import("generated_requests_facade");
        const Req = @typeInfo(@TypeOf(req_facade.executeState)).@"fn".param_types[1].?;
        const Push = @typeInfo(@FieldType(Req, "function_requests_push")).optional.child;
        const pushed = req_facade.executeState(self.allocator, zx.columns.zeroInit(Req, .{ .op = .FunctionRequestsPush, .state = self.function_requests.*, .function_requests_push = Push{ .id = cid, .variant = @fromBackingInt(@intCast(@intFromBool(is_val))) } })) catch |err| return publication.failure(err);

        self.function_requests.* = pushed.state;
    }

    return .{ .mod = mod, .name = name, .is_val = is_val };
}

pub fn effectiveMode(program: *const zx.ir.Program) zx.ir.StoreMode {
    if (program.store_mode != .transaction) return program.store_mode;

    for (program.stores.paths, program.stores.writable) |p, w| {
        if (w and !std.mem.startsWith(u8, p, "$ref.") and !std.mem.startsWith(u8, p, "$lref.")) return .transaction;
    }

    return .orchestration;
}

pub fn atomicMask(alloc: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error![]const bool {
    const out = try alloc.alloc(bool, paths.len);

    for (paths, out) |p, *b| b.* = std.mem.startsWith(u8, p, "$lref.");

    return out;
}
