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

pub fn lower(self: *Lower, name: []const u8, exported: bool) Error!node.Declaration {
    return build(self, name, exported, false, null, null);
}

pub fn lowerAdapter(self: *Lower, result: node.ExpressionId, errors: ?[]const []const u8) Error!node.Declaration {
    return build(self, "call", false, true, errors, @backingInt(result));
}

fn build(self: *Lower, name: []const u8, exported: bool, prototype_only: bool, errors: ?[]const []const u8, adapter: ?u32) Error!node.Declaration {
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
        .name = name,
        .input_id = @backingInt(self.program.input_type),
        .output_id = @backingInt(self.program.output_type),
        .store_count = self.program.stores.count(),
        .exported = exported,
        .inlined = self.entry_flags.inlined,
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .value = self.value_output,
        .public_value = self.public_value_output,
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
        .prototype_only = prototype_only,
        .prototype_errors = errors,
        .adapter = adapter,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    defer if (!prototype_only) {
        self.placement = .{};
    };

    const temporary = memory.allocator();
    var first = initial("store_0");
    var second = initial("store_1");
    var host: Host = .{ .parent = self, .predicate = &predicate, .arena = temporary, .store_0 = &first, .store_1 = &second };
    const output = entry.executeIn(temporary, &input, &host) catch |err| return publication.failure(err);

    return .{ .function = .{
        .name = output.name,
        .parameters = @import("../../node/storage.zig").materializeFields(self.allocator, output.parameters) catch |err| return publication.failure(err),
        .return_type = @fromBackingInt(output.return_type),
        .body = .{ .start = output.start, .len = output.count },
        .exported = output.exported,
        .inlined = output.inlined,
    } };
}

pub fn prototype(self: *Lower, name: []const u8, exported: bool) Lower.Error!node.Function {
    if (!@import("genz_options").generated_analysis) {
        const errors = try zx.error_effects.programWith(self.allocator, self.program, self.function_errors);

        return @import("../signature/seed.zig").build(self, name, exported, errors);
    }

    return (try build(self, name, exported, true, null, null)).function;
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
    const Scope = state.Scope;
    const Representation = @typeInfo(@typeInfo(@TypeOf(state.enter)).@"fn".return_type.?).error_union.payload;
    const execute = @import("generated_lower_value_function");
    const argument: zx.ir.SymbolId = @fromBackingInt(0);

    const Frame = struct {
        lowering: *Lower,
        name: []const u8,
        representation: Representation = null,
        argument_scope: bool = false,
        output: ?Scope.Frame(.Value) = null,
        result: node.Declaration = undefined,
        fn close(self: *Frame) void {
            if (self.output) |saved| saved.restore();
            if (self.argument_scope) _ = self.lowering.state_symbols.remove(argument);
            if (self.representation) |saved| saved.restore();
        }
        fn bind(self: *Frame, bind_argument: bool) Error!void {
            if (bind_argument) try self.lowering.state_symbols.put(self.lowering.allocator, argument, {});

            self.argument_scope = true;
        }

        fn configureOutput(self: *Frame, value: bool) void {
            self.output = Scope.activate(self.lowering, .Value, .{ .value_output = value });
        }

        fn emit(self: *Frame, signature: bool) Error!void {
            self.result = if (signature)
                .{ .function = try self.lowering.prototype(self.name, false) }

            else
                try self.lowering.function(self.name, false);
        }
    };
    const ValueHost = struct {
        frame: *Frame,
        pub fn commit(self: ValueHost, pending: anytype) Error!void {
            const phase = pending.store_0 orelse return;
            const frame = self.frame;

            switch (phase.step.?) {
                .Enter => frame.representation = try state.enter(frame.lowering),
                .Bind => try frame.bind(true),
                .Open => try frame.bind(false),
                .Value => frame.configureOutput(true),
                .Abi => frame.configureOutput(false),
                .Prototype => try frame.emit(true),
                .Body => try frame.emit(false),
            }
        }
    };
    pub fn lower(self: *Lower, name: []const u8, signature: bool) Error!node.Declaration {
        var frame: Frame = .{ .lowering = self, .name = name };

        defer frame.close();

        if (!@import("genz_options").generated_analysis) {
            const mode = @import("../value_call/seed.zig").functionMode(self);

            if (mode.enter) frame.representation = try state.enter(self);
            try frame.bind(mode.bind_input);

            frame.configureOutput(mode.value_output);

            try frame.emit(signature);

            return frame.result;
        }

        const Input = std.meta.Child(execute.Input);
        const Mode = std.meta.Child(@FieldType(Input, "mode"));
        const program = &self.program;
        const queries = self.state_plan.queries;

        const request: Mode = .{
            .input = @fromBackingInt(@backingInt(queries[@backingInt(program.input_type)])),
            .output = @fromBackingInt(@backingInt(queries[@backingInt(program.output_type)])),
            .kinds = program.types.kinds,
            .first = program.types.first,
            .output_type = @backingInt(program.output_type),
            .state_active = self.state_active,
            .public_value = self.public_value_output,
        };

        const input: Input = .{ .signature = signature, .mode = &request };
        const host: ValueHost = .{ .frame = &frame };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [256]u8 = undefined;
        var allocator = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();
        execute.executeIn(allocator.allocator(), &input, host) catch |err| return publication.failure(err);

        return frame.result;
    }
};
