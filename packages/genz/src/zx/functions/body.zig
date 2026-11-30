const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const prelude = Prelude;
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = @import("generated_lower_function_body");

fn Store(comptime name: []const u8) type {
    return std.meta.Child(@FieldType(entry.zx_pending, name));
}

fn initial(comptime name: []const u8) Store(name) {
    if (comptime @hasField(std.meta.Child(Store(name)), "row")) return &.{ .row = null };

    return &.{ .command = null, .errors = null, .span = 0, .references = &.{}, .scratch_sites = &.{}, .scratch_loops = &.{}, .store_backed = &.{}, .ephemeral_getters = &.{} };
}

const Host = struct {
    parent: *Lower,
    predicate: *Lower,
    flags: Prelude.Flags,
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
                            const errors = try @import("../error_effects.zig").program(body);

                            try @import("context.zig").prepare(body, errors);

                            receipt.errors = errors;
                        },
                        .Statements => receipt.span = publication.packSpan(try body.statements(body.program.body.block())),
                        .Prelude => {
                            const span = try prelude.emit(body, self.flags);
                            receipt.span = publication.packSpan(span);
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
    const Input = std.meta.Child(entry.Input);
    const Contracts = std.meta.Child(@FieldType(Input, "contracts"));
    const Transaction = std.meta.Child(@FieldType(Input, "transaction"));
    const body = self.program.body;
    const block = body.block();
    var predicate: Lower = undefined;
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const Placement = std.meta.Child(@FieldType(Input, "placement"));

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
            .expressions = zx.columns.pointer(@FieldType(Placement, "expressions"), @as(*const zx.ir.ExpressionTable, &self.program.expressions)), .symbols = self.program.symbols.count(),
            .types = &zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Placement, "types")), self.program.types),
            .native_modules = self.program.functions.native_modules, .pure = self.pure_functions, .tasks = self.entry_flags.tasks,
            .functions = &zx.columns.borrow(std.meta.Child(@FieldType(Placement, "functions")), @as(*const zx.ir.FunctionTable, &self.program.functions)),
        },
        .contracts = &contracts,
        .transaction = &transaction,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    defer self.placement = .{};

    const temporary = memory.allocator();
    var first = initial("store_0");
    var second = initial("store_1");
    var host: Host = .{ .parent = self, .predicate = &predicate, .flags = .{ .exported = exported, .io = self.entry_flags.io, .process = self.entry_flags.process }, .arena = temporary, .store_0 = &first, .store_1 = &second };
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

pub fn prototype(self: *Lower, name: []const u8, exported: bool, errors: ?[]const []const u8) Lower.Error!node.Function {
    if (!@import("genz_options").generated_analysis) return @import("../signature/seed.zig").build(self, name, exported, errors);

    const selection = @import("generated_function_signature_mode");
    const ModeInput = std.meta.Child(selection.Input);
    const mode_input: ModeInput = .{ .public_value = self.public_value_output, .value = self.value_output };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const mode = zx.columns.invoke(selection.executeValue, fixed.allocator(), &mode_input) catch unreachable;
    const input_type = try typeExpression(self, self.program.input_type, mode.input);
    const output_type = try typeExpression(self, self.program.output_type, mode.output);
    const signature = @import("generated_function_signature");
    const Input = std.meta.Child(signature.Input);

    const bases: std.meta.Child(@FieldType(Input, "bases")) = .{
        .capture = null,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
    };

    const input: Input = .{
        .name = name,
        .input_type = @backingInt(input_type),
        .output_type = @backingInt(output_type),
        .store_count = self.program.stores.count(),
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .errors = errors,
        .exported = exported,
        .inlined = self.entry_flags.inlined,
        .bases = &bases,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = signature.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err);

    return publication.publishPrototype(self, result, false);
}

fn typeExpression(self: *Lower, id: zx.ir.TypeId, representation: anytype) Lower.Error!node.ExpressionId {
    return switch (representation) {
        .Abi => self.typeExpr(id),
        .Layout => self.layoutExpr(id),
        .View => @import("../types.zig").get(self, self.view_types, id),
    };
}

pub const Prelude = struct {
    pub const Flags = struct { exported: bool, io: bool, process: bool };

    pub fn emit(self: *Lower, flags: Flags) Lower.Error!node.Block {
        if (!@import("genz_options").generated_analysis) {
            var body: std.ArrayList(node.Statement) = .empty;

            try @import("prelude/seed.zig").append(self, &body, flags);

            return self.builder.statements(body.items);
        }

        const required = @import("generated_function_task_allocator");
        const Request = std.meta.Child(required.Input);
        const request: Request = .{ .exported = flags.exported, .uses_allocator = self.uses_allocator, .tasks = self.entry_flags.tasks };
        var fixed = std.heap.FixedBufferAllocator.init(&.{});
        const needs_task = zx.columns.invoke(required.executeValue, fixed.allocator(), &request) catch unreachable;
        const task_type = if (needs_task) try publication.appendAllocator(self, true) else null;
        const prelude_entry = @import("generated_function_prelude");
        const Input = std.meta.Child(prelude_entry.Input);

        const bases: std.meta.Child(@FieldType(Input, "bases")) = .{
            .capture = null,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .serial = self.serial,
        };

        const input: Input = .{
            .exported = flags.exported,
            .uses_allocator = self.uses_allocator,
            .uses_scratch = self.placement.used,
            .loop_scratch = self.placement.scratch_loops.len != 0,
            .tasks = self.entry_flags.tasks,
            .needs_io = flags.io,
            .uses_io = self.uses_io,
            .needs_process = flags.process,
            .uses_process = self.uses_process,
            .uses_context = self.uses_context,
            .used_input = self.used[0],
            .store_count = self.program.stores.count(),
            .store_mode = @fromBackingInt(@backingInt(self.program.store_mode)),
            .task_type = if (task_type) |id| @backingInt(id) else null,
            .auxiliary_base = @intCast(self.task_declarations.count()),
            .bases = &bases,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const result = prelude_entry.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err);

        if (!result.valid) return error.OutOfMemory;

        @import("../../node/import_payloads.zig").Dense.appendBorrowingText(self.allocator, &self.builder.nodes.expressions, result.expressions) catch |err| return publication.failure(err);
        _ = @import("../../node/import_payloads.zig").Plain.appendFields(self.allocator, &self.builder.nodes.field_columns, result.fields, true) catch |err| return publication.failure(err);

        const statement_rows = &self.builder.nodes.statements;
        const start: u32 = @intCast(statement_rows.tags.items.len);
        @import("../../node/import_payloads.zig").Dense.appendBorrowingText(self.allocator, statement_rows, result.statements) catch |err| return publication.failure(err);
        _ = try self.task_declarations.appendConstants(self.allocator, result.declarations, true);
        self.uses_io = result.uses_io;

        return .{ .start = start, .len = @intCast(result.statements.tags.len) };
    }
};

pub const Value = struct {
    const state = @import("../state_value/root.zig");
    const Scope = state.Scope;
    const Representation = @typeInfo(@typeInfo(@TypeOf(state.enter)).@"fn".return_type.?).error_union.payload;
    const execute = @import("generated_lower_value_function");
    const Phase = std.meta.Child(@FieldType(execute.zx_pending, "store_0"));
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
        store_0: *Phase,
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

            self.store_0.* = phase;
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
        var phase: Phase = &.{ .step = null };
        const host: ValueHost = .{ .frame = &frame, .store_0 = &phase };
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [256]u8 = undefined;
        var allocator = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();
        execute.executeIn(allocator.allocator(), &input, host) catch |err| return publication.failure(err);

        return frame.result;
    }
};
