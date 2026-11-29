const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const prelude = @import("prelude/build.zig");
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
    flags: @import("prelude/build.zig").Flags,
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
                            const span = try prelude.lower(body, self.flags);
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

    const contracts: Contracts = .{
        .predicate = @ptrCast(&predicate),
        .writer = @ptrCast(self),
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
        .writer = @ptrCast(self),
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
