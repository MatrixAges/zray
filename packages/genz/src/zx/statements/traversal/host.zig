const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const rows = @import("../../construction/publication.zig");
const execute = zx.facade.Operation(@import("generated_execution_genz_heavy_facade"), "ExecuteStatementTraversal", "execute_statement_traversal");
const Registered = @import("../../value_call/locals.zig").Registered;
const Binding = @FieldType(Lower, "cache").Binding;
const Request = zx.facade.DerefOne(execute.Input);
const Execution = zx.facade.DerefField(Request, "Start");
const FlatRequest = zx.facade.DerefField(Request, "Flat");
const FlatRowsRequest = zx.facade.DerefField(Request, "FlatRows");
const WalkReceipt = zx.facade.DerefField(Request, "WalkReceipt");
const WalkStack = zx.facade.DerefField(Request, "WalkStack");
const Stack = zx.facade.DerefField(FlatRequest, "stack");
const Checkpoint = zx.facade.DerefField(FlatRowsRequest, "stack");
const Receipt = zx.facade.DerefField(FlatRowsRequest, "receipt");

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

    const Context = zx.facade.DerefField(Execution, "context");
    const Control = zx.facade.DerefField(Context, "control");
    const Types = zx.facade.DerefField(Context, "types");
    const References = zx.facade.DerefField(Context, "references");
    const control = zx.columns.borrow(Control, control_source);
    const types = ir.TypeTable.borrow(Types, self.program.types);
    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();

    const refs_val: References = .{
        .modules = self.function_modules,
        .self_function = if (self.self_function) |function| @backingInt(function) else null,
        .local_regular = self.local_regular_function,
    };

    const context: Context = .{
        .frame = @ptrCast(self),
        .writer = zx.columns.pointer(@FieldType(Context, "writer"), &writer),
        .control = zx.facade.ref(@FieldType(Context, "control"), &control),
        .expressions = zx.columns.pointer(@FieldType(Context, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .types = zx.facade.ref(@FieldType(Context, "types"), &types),
        .function_modes = zx.columns.slice(@FieldType(Context, "function_modes"), self.program.functions.store_modes),
        .function_inputs = self.program.functions.input_types,
        .function_outputs = self.program.functions.output_types,
        .io_functions = self.io_functions,
        .pending_name = self.pending_name,
        .references = zx.facade.ref(@FieldType(Context, "references"), &refs_val),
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
        .context = zx.facade.ref(@FieldType(Execution, "context"), &context),
        .first = @intCast(values.first),
        .count = @intCast(values.len),
    };

    var request: Request = .{ .Start = zx.facade.ref(@FieldType(Request, "Start"), &source) };
    var receipt: Receipt = undefined;
    var stack: Stack = undefined;
    var checkpoint_val: Checkpoint = undefined;

    while (true) {
        const outcome = execute.executeCanonical(scratch, request) catch |err| return rows.failure(err);

        switch (outcome) {
            .Result => |done| {
                if (done.close) |checkpoint| {
                    (Registered{ .state = checkpoint.state_base, .stack = checkpoint.stack_base }).release(self);
                }

                self.uses_context = self.uses_context or done.result.uses_context;
                self.uses_parallel = self.uses_parallel or done.result.uses_parallel;
                self.uses_io = self.uses_io or done.result.uses_io;
                self.uses_allocator = self.uses_allocator or done.result.uses_parallel;

                return rows.unpackSpan(done.result.span orelse return error.OutOfMemory);
            },
            .FlatOpen => |open| {
                stack = try host.openScope(open.open);

                request = .{ .Flat = .{
                    .flat = open.flat,
                    .stack = zx.facade.ref(@FieldType(FlatRequest, "stack"), &stack),
                } };
            },
            .FlatWork => |flat_work| {
                receipt = try @import("../../expressions/requests.zig").resolve(self, scratch, flat_work.work, Receipt);
                checkpoint_val = .{ .state_base = stack.state_base, .stack_base = stack.stack_base };

                request = .{ .FlatRows = .{
                    .flat = flat_work.flat,
                    .stack = zx.facade.ref(@FieldType(FlatRowsRequest, "stack"), &checkpoint_val),
                    .rows = flat_work.rows,
                    .receipt = zx.facade.ref(@FieldType(FlatRowsRequest, "receipt"), &receipt),
                } };
            },
            .Walk => |walk_out| {
                switch (walk_out.pause) {
                    .Work => |work| {
                        receipt = try @import("../../expressions/requests.zig").resolve(self, scratch, work, Receipt);

                        request = .{ .WalkReceipt = .{
                            .walk = walk_out.walk,
                            .receipt = zx.facade.ref(@FieldType(WalkReceipt, "receipt"), &receipt),
                        } };
                    },
                    .Open => |range| {
                        stack = try host.openScope(range);

                        request = .{ .WalkStack = .{
                            .walk = walk_out.walk,
                            .stack = zx.facade.ref(@FieldType(WalkStack, "stack"), &stack),
                        } };
                    },
                    .Close => |checkpoint| {
                        (Registered{ .state = checkpoint.state_base, .stack = checkpoint.stack_base }).release(self);
                        request = .{ .Walk = walk_out.walk };
                    },
                    .Binding => |binding| {
                        try host.bindSelection(binding);

                        request = .{ .Walk = walk_out.walk };
                    },
                }
            },
        }
    }
}
