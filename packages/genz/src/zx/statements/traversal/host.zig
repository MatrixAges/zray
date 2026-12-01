const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const rows = @import("../../construction/publication.zig");
const execute = @import("generated_execute_statement_traversal");
const Registered = @import("../../value_call/locals.zig").Registered;
const Binding = @FieldType(Lower, "cache").Binding;

fn Store(comptime field: []const u8) type {
    return std.meta.Child(@FieldType(execute.zx_pending, field));
}

fn storeSlot(comptime field: []const u8) []const u8 {
    inline for (@typeInfo(execute.zx_pending).@"struct".field_names) |slot| {
        if (@hasField(std.meta.Child(Store(slot)), field)) return slot;
    }

    unreachable;
}

const locals_slot = storeSlot("open");
const effects_slot = storeSlot("uses_context");
const selection_slot = storeSlot("reference");
const continuation_slot = storeSlot("attempt");
const launch_slot = storeSlot("task");
const requests_slot = storeSlot("regular");
const Operand = @import("../../invocation/execute.zig").BorrowedArgument.Receipt(execute);
const Launch = @import("../../tasks/worker.zig").Launch(Store(launch_slot));
const Continuation = @import("../../iteration_consumer.zig").Continuation(Store(continuation_slot));

const StoreHost = struct {
    lowering: *Lower,
    allocator: std.mem.Allocator,
    operand: Operand = .{},
    selections: std.ArrayList(Binding) = .empty,
    scopes: std.ArrayList(Registered) = .empty,
    locals_view: std.meta.Child(Store(locals_slot)) = undefined,
    continuation: Continuation = .{},
    launch: Launch = .{},
    store_0: *Store("store_0") = undefined,
    store_1: *Store("store_1") = undefined,
    store_2: *Store("store_2") = undefined,
    store_3: *Store("store_3") = undefined,
    store_4: *Store("store_4") = undefined,
    store_5: *Store("store_5") = undefined,
    store_6: *Store("store_6") = undefined,
    pub fn commit(self: *StoreHost, pending: anytype) Lower.Error!void {
        if (@field(pending, locals_slot)) |next| {
            if (next.open) {
                try self.openScope(next);
            } else {
                self.scopes.pop().?.release(self.lowering);
                @field(self, locals_slot).* = next;
            }
        }

        if (@field(pending, effects_slot)) |next| {
            @field(self, effects_slot).* = next;
        }

        if (@field(pending, selection_slot)) |next| {
            if (next.reference) |value| {
                try self.selections.ensureUnusedCapacity(self.allocator, 1);

                const binding = try self.lowering.cache.bind(
                    self.lowering.allocator,
                    @fromBackingInt(next.subject),
                    @fromBackingInt(value),
                );

                self.selections.appendAssumeCapacity(binding);
            } else {
                self.popSelection();
            }
        }

        if (@field(pending, continuation_slot)) |next| {
            @field(self, continuation_slot).* = try self.continuation.commit(self.lowering, next);
        }

        if (@field(pending, launch_slot)) |next| {
            @field(self, launch_slot).* = try self.launch.commit(self.lowering, next);
        }

        if (@field(pending, Operand.slot)) |next| {
            @field(self, Operand.slot).* = try self.operand.publish(self.allocator, self.lowering, next);
        }

        if (@field(pending, requests_slot)) |next| {
            try self.lowering.function_requests.add(self.lowering.allocator, @fromBackingInt(next.id), if (next.regular) .regular else .value);
        }
    }
    fn openScope(self: *StoreHost, next: Store(locals_slot)) Lower.Error!void {
        const lowering = self.lowering;

        try self.scopes.ensureUnusedCapacity(self.allocator, 1);

        const registered: Registered = if (next.count != 0)
            try @import("../../value_call/locals.zig").register(lowering, .{
                .control = lowering.program.body.control,
                .first = next.first,
                .len = next.count,
            })

        else
            .{ .state = lowering.state_symbols.checkpoint(), .stack = lowering.stack_symbols.checkpoint() };

        self.scopes.appendAssumeCapacity(registered);

        const stack = lowering.stack_symbols.current();

        self.locals_view = next.*;
        self.locals_view.keys = stack.keys.items;
        self.locals_view.buckets = stack.buckets.items;

        @field(self, locals_slot).* = &self.locals_view;
    }

    fn popSelection(self: *StoreHost) void {
        self.selections.pop().?.restore();
    }
};

pub fn lower(self: *Lower, values: ir.Block) Lower.Error!node.Block {
    var arena = std.heap.ArenaAllocator.init(self.workspace);
    var inline_memory: [4096]u8 = undefined;
    var buffer = std.heap.BufferFirstAllocator.init(&inline_memory, arena.allocator());

    defer arena.deinit();

    const scratch = buffer.allocator();
    const control_source: *const zx.ir.ControlTable = values.control;

    const baseline: Registered = .{
        .state = self.state_symbols.checkpoint(),
        .stack = self.stack_symbols.checkpoint(),
    };

    errdefer baseline.release(self);

    var locals: Store(locals_slot) = &.{ .open = false, .first = 0, .count = 0, .keys = &.{}, .buckets = &.{} };
    var effects: Store(effects_slot) = &.{ .uses_context = false, .uses_parallel = false };

    var host: StoreHost = .{
        .lowering = self,
        .allocator = scratch,
    };

    var consumer: Store(continuation_slot) = &host.continuation.state;

    @field(host, locals_slot) = &locals;
    @field(host, effects_slot) = &effects;

    var launch: Store(launch_slot) = &host.launch.state;

    @field(host, continuation_slot) = &consumer;
    @field(host, launch_slot) = &launch;

    var operand: Operand.State = &host.operand.record;

    @field(host, Operand.slot) = &operand;
    errdefer while (host.selections.items.len != 0) host.popSelection();

    const Execution = std.meta.Child(execute.Input);
    const Context = std.meta.Child(@FieldType(Execution, "context"));
    const Control = std.meta.Child(@FieldType(Context, "control"));
    const Types = std.meta.Child(@FieldType(Context, "types"));
    const control = zx.columns.borrow(Control, control_source);
    const types = ir.TypeTable.borrow(Types, self.program.types);
    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();

    const context: Context = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .control = &control,
        .expressions = zx.columns.pointer(@FieldType(Context, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .types = &types,
        .function_modes = zx.columns.slice(@FieldType(Context, "function_modes"), self.program.functions.store_modes),
        .function_inputs = self.program.functions.input_types,
        .function_outputs = self.program.functions.output_types,
        .references = &.{
            .modules = self.function_modules,
            .self_function = if (self.self_function) |function| @backingInt(function) else null,
            .local_regular = self.local_regular_function,
        },
        .output_type = @backingInt(self.program.output_type),
        .store_mode = @fromBackingInt(@backingInt(self.program.store_mode)),
        .store_count = self.program.stores.count(),
        .names = self.names,
        .used = self.used,
        .symbol_types = self.program.symbols.types,
        .value_output = self.value_output,
        .state_active = self.state_active,
        .public_value_output = self.public_value_output,
    };

    const request: Execution = .{
        .context = &context,
        .first = @intCast(values.first),
        .count = @intCast(values.len),
    };

    const result = execute.executeIn(scratch, &request, &host) catch |err|
        return rows.failure(err);

    self.uses_context = self.uses_context or result.uses_context;
    self.uses_parallel = self.uses_parallel or result.uses_parallel;
    self.uses_allocator = self.uses_allocator or result.uses_parallel;

    return rows.unpackSpan(result.span orelse return error.OutOfMemory);
}
