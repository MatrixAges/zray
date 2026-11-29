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

    return &.{ .command = null, .errors = null, .span = 0, .references = &.{} };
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
        .contracts = &contracts,
        .transaction = &transaction,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    var first = initial("store_0");
    var second = initial("store_1");
    var host: Host = .{ .parent = self, .predicate = &predicate, .flags = .{ .exported = exported, .io = self.entry_flags.io, .process = self.entry_flags.process }, .arena = temporary, .store_0 = &first, .store_1 = &second };
    const output = entry.executeIn(temporary, &input, &host) catch |err| return publication.failure(err);

    return .{ .function = .{
        .name = output.name,
        .parameters = @import("../../node/import_fields.zig").materializeBorrowingText(self.allocator, output.parameters) catch |err| return publication.failure(err),
        .return_type = @fromBackingInt(output.return_type),
        .body = .{ .start = output.start, .len = output.count },
        .exported = output.exported,
        .inlined = output.inlined,
    } };
}

pub const Prelude = struct {
    const view = @import("../../node/view.zig");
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
        const task_type = if (needs_task) try @import("../allocator.zig").lower(self, true) else null;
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

        const expressions = view.join(result.expressions.*, result.forms.*);
        const statements = view.join(result.statements.*, result.variables.*);
        @import("../../node/import_rows.zig").appendBorrowingText(self.allocator, &self.builder.nodes.expressions, &expressions) catch |err| return publication.failure(err);
        _ = @import("../../node/import_fields.zig").appendBorrowingText(self.allocator, &self.builder.nodes.field_columns, result.fields) catch |err| return publication.failure(err);

        const statement_rows = &self.builder.nodes.statements;
        const start: u32 = @intCast(statement_rows.tags.items.len);
        @import("../../node/import_rows.zig").appendBorrowingText(self.allocator, statement_rows, &statements) catch |err| return publication.failure(err);
        _ = try self.task_declarations.appendConstants(self.allocator, result.declarations, true);
        self.uses_io = result.uses_io;

        return .{ .start = start, .len = @intCast(statements.tags.len) };
    }
};
