const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = @import("generated_lower_function_body");
const BodyInput = std.meta.Child(entry.Input);

fn Store(comptime name: []const u8) type {
    return std.meta.Child(@FieldType(entry.zx_pending, name));
}

fn initial(comptime name: []const u8) Store(name) {
    if (comptime @hasField(std.meta.Child(Store(name)), "row")) return &.{ .row = null };

    return &.{
        .command = null,
        .value_scope = null,
        .errors = null,
        .span = 0,
        .references = &.{},
        .publication = null,
        .scratch_sites = &.{},
        .scratch_loops = &.{},
        .store_backed = &.{},
        .ephemeral_getters = &.{},
        .uses_allocator = false,
        .uses_scratch = 0,
        .loop_scratch = false,
        .uses_io = false,
        .uses_process = false,
        .uses_context = false,
        .used_input = false,
        .auxiliary_base = 0,
    };
}

const Host = struct {
    parent: *Lower,
    predicate: *Lower,
    arena: std.mem.Allocator,
    value_scope: Value.Scope = .{},
    store_0: *Store("store_0"),
    store_1: *Store("store_1"),
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        inline for (.{ "store_0", "store_1" }) |name| {
            if (@field(pending, name)) |next| {
                if (comptime @hasField(std.meta.Child(@TypeOf(next)), "row")) {
                    try self.predicateScope(next.row);

                    @field(self, name).* = next;
                } else {
                    const receipt = try self.arena.create(std.meta.Child(@TypeOf(next)));
                    receipt.* = next.*;

                    const body = self.parent;

                    switch (next.command.?) {
                        .Prepare => {
                            body.placement = .{ .scratch_sites = next.scratch_sites, .scratch_loops = next.scratch_loops, .store_backed = next.store_backed, .ephemeral_getters = next.ephemeral_getters };

                            try @import("context.zig").prepare(body, next.errors);
                        },
                        .OpenValue => {
                            const value = next.value_scope.?;

                            try self.value_scope.open(body, value.mode);
                            if (value.reset) @import("context.zig").reset(body, .Body);
                        },
                        .Statements => receipt.span = publication.packSpan(try body.statements(body.program.body.block())),
                        .Prelude => {
                            receipt.uses_allocator = body.uses_allocator;
                            receipt.uses_scratch = body.placement.used;
                            receipt.loop_scratch = body.placement.scratch_loops.len != 0;
                            receipt.uses_io = body.uses_io;
                            receipt.uses_process = body.uses_process;
                            receipt.uses_context = body.uses_context;
                            receipt.used_input = body.used[0];
                            receipt.auxiliary_base = @intCast(body.task_declarations.count());
                        },
                        .PublishPrelude => {
                            const prelude = next.publication.?;

                            _ = try body.task_declarations.appendConstants(body.allocator, prelude.declarations, true);
                            body.uses_io = prelude.uses_io;
                            receipt.references = body.reference_storage.items;
                        },
                    }

                    @field(self, name).* = receipt;
                }
            }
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

pub const Request = struct {
    name: []const u8,
    exported: bool = false,
    prototype_only: bool = false,
    aggregate: bool = false,
    errors: ?[]const []const u8 = null,
    adapter: ?node.ExpressionId = null,
};

pub fn run(self: *Lower, temporary: std.mem.Allocator, request: Request) Error!entry.Output {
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
        .predicate = @ptrCast(&predicate),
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

    var first = initial("store_0");
    var second = initial("store_1");
    var host: Host = .{ .parent = self, .predicate = &predicate, .arena = temporary, .store_0 = &first, .store_1 = &second };

    defer host.value_scope.close(self);

    return entry.executeIn(temporary, &input, &host) catch |err| return publication.failure(err);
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
