const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const rows = @import("../../construction/publication.zig");
const execute = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteStatementTraversal", "execute_statement_traversal");
const Registered = @import("../../value_call/locals.zig").Registered;
const Binding = @FieldType(Lower, "cache").Binding;
const Request = std.meta.Child(execute.Input);
const Execution = std.meta.Child(@FieldType(Request, "source"));
const Stack = std.meta.Child(@typeInfo(@FieldType(Request, "stack")).optional.child);

const ScopeBindings = struct {
    lowering: *Lower,
    allocator: std.mem.Allocator,
    selections: std.ArrayList(Binding) = .empty,
    fn openScope(self: *ScopeBindings, range: anytype) Lower.Error!Stack {
        const lowering = self.lowering;

        const registered: Registered = if (range.count != 0)
            try @import("../../value_call/locals.zig").register(lowering, .{
                .control = lowering.program.body.control,
                .first = range.first,
                .len = range.count,
            })

        else
            .{ .state = lowering.state_symbols.checkpoint(), .stack = lowering.stack_symbols.checkpoint() };

        const stack = lowering.stack_symbols.current();

        return .{
            .state_base = registered.state,
            .stack_base = registered.stack,
            .keys = zx.columns.listSlice(@FieldType(Stack, "keys"), stack.keys),
            .buckets = zx.columns.listSlice(@FieldType(Stack, "buckets"), stack.buckets),
        };
    }
    fn bindSelection(self: *ScopeBindings, next: anytype) Lower.Error!void {
        const value = next.reference orelse return self.popSelection();

        try self.selections.ensureUnusedCapacity(self.allocator, 1);

        const binding = try self.lowering.cache.bind(
            self.lowering.allocator,
            @fromBackingInt(next.subject),
            @fromBackingInt(value),
        );

        self.selections.appendAssumeCapacity(binding);
    }

    fn popSelection(self: *ScopeBindings) void {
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

    var host: ScopeBindings = .{
        .lowering = self,
        .allocator = scratch,
    };

    errdefer while (host.selections.items.len != 0) host.popSelection();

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
        .io_functions = self.io_functions,
        .pending_name = self.pending_name,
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
        .thread = self.thread_state,
    };

    const source: Execution = .{
        .context = &context,
        .first = @intCast(values.first),
        .count = @intCast(values.len),
    };

    var request: Request = .{ .source = &source, .flat = null, .rows = null, .walk = null, .receipt = null, .stack = null };
    const Receipt = std.meta.Child(@typeInfo(@FieldType(Request, "receipt")).optional.child);
    var receipt: Receipt = undefined;
    var stack: Stack = undefined;

    while (true) {
        const outcome = execute.executeIn(scratch, &request) catch |err| return rows.failure(err);

        if (outcome.close) |checkpoint| {
            (Registered{ .state = checkpoint.state_base, .stack = checkpoint.stack_base }).release(self);
        }

        if (outcome.binding) |binding| try host.bindSelection(binding);

        if (outcome.result) |result| {
            self.uses_context = self.uses_context or result.uses_context;
            self.uses_parallel = self.uses_parallel or result.uses_parallel;
            self.uses_io = self.uses_io or result.uses_io;
            self.uses_allocator = self.uses_allocator or result.uses_parallel;

            return rows.unpackSpan(result.span orelse return error.OutOfMemory);
        }

        request.receipt = if (outcome.work) |work| reply: {
            receipt = try @import("../../expressions/requests.zig").resolve(self, scratch, work, Receipt);

            break :reply &receipt;
        } else null;

        request.stack = if (outcome.open) |range| reply: {
            stack = try host.openScope(range);

            break :reply &stack;
        } else if (outcome.rows != null) request.stack else null;

        request.flat = outcome.flat;
        request.rows = outcome.rows;
        request.walk = outcome.walk;
    }
}
