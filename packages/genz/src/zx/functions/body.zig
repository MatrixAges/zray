const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const prelude = @import("prelude/build.zig");
const borrow = @import("../expressions/evaluate.zig").borrow;
const publication = @import("../construction/publication.zig");
const Error = Lower.Error;
const entry = @import("generated_lower_function_body");
const Transition = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

const Predicates = struct {
    parent: *Lower,
    predicate: *Lower,
    store_0: *Transition,
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        const scope = @import("../contracts.zig");
        const transition = pending.store_0 orelse return;

        if (transition.row) |row| {
            try scope.open(self.parent, self.predicate, row);
        } else {
            scope.publish(self.parent, self.predicate);
        }

        self.store_0.* = transition;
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

    var transition: Transition = &.{ .row = null };
    var predicates: Predicates = .{ .parent = self, .predicate = &predicate, .store_0 = &transition };
    const output = entry.executeIn(memory.allocator(), &input, &predicates) catch |err| return publication.failure(err);

    return .{ .function = .{
        .name = output.name,
        .parameters = @import("../../node/import_fields.zig").materializeBorrowingText(self.allocator, output.parameters) catch |err| return publication.failure(err),
        .return_type = @fromBackingInt(output.return_type),
        .body = .{ .start = output.start, .len = output.count },
        .exported = output.exported,
        .inlined = output.inlined,
    } };
}

pub fn prepareFunctionBody(frame: *anyopaque) Error!?[]const []const u8 {
    const self = borrow(frame);
    const errors = try @import("../error_effects.zig").program(self);

    try @import("context.zig").prepare(self, errors);

    return errors;
}

pub fn lowerFunctionStatements(frame: *anyopaque) Error!u64 {
    const self = borrow(frame);

    return publication.packSpan(try self.statements(self.program.body.block()));
}

const PreludeSection = @import("../expressions/evaluate.zig").Api.PreludeSection;

pub fn lowerFunctionPrelude(allocator: std.mem.Allocator, frame: *anyopaque, exported: bool, io: bool, process: bool) Error!*const PreludeSection {
    const self = borrow(frame);
    const span = try prelude.lower(self, .{ .exported = exported, .io = io, .process = process });
    const section = try allocator.create(PreludeSection);

    section.* = .{ .span = publication.packSpan(span), .references = self.reference_storage.items };

    return section;
}
