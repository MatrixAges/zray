const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = @import("generated_lower_parallel");
const value_entry = @import("generated_lower_value");
const iteration_entry = @import("generated_execute_iteration_mutation");
const binary_entry = @import("generated_lower_binary");

pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";

pub inline fn borrow(frame: *anyopaque) *Lower {
    return @ptrCast(@alignCast(frame));
}

pub const CachePublisher = struct {
    lowering: *Lower,
    pub fn commit(self: CachePublisher, pending: anytype) Lower.Error!void {
        const entry = pending.store_0 orelse return;

        try self.lowering.cache.put(self.lowering.allocator, @fromBackingInt(entry.id), @fromBackingInt(entry.value));
    }
};

const RegularStore = std.meta.Child(@FieldType(regular_entry.zx_pending, "store_0"));
const RegularLaunch = @import("../tasks/worker.zig").Launch(RegularStore);

const RegularHost = struct {
    lowering: *Lower,
    launch: RegularLaunch = .{},
    store_0: *RegularStore,
    pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
        const request = pending.store_0 orelse return;

        self.store_0.* = try self.launch.commit(self.lowering, request);
    }
};

pub fn regular(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(regular_entry.Input);
    const Store = std.meta.Child(@FieldType(Input, "store"));
    const Projection = std.meta.Child(@FieldType(Input, "projection"));
    const Splice = std.meta.Child(@FieldType(Input, "splice"));
    const ActiveCache = std.meta.Child(@typeInfo(@FieldType(Splice, "iteration")).optional.child);
    const Storage = std.meta.Child(@FieldType(Projection, "storage"));
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Parallel = std.meta.Child(@FieldType(Input, "parallel"));
    const row = @backingInt(id);
    const table: *const ir.ExpressionTable = &self.program.expressions;
    const expressions = zx.columns.borrow(Expressions, table);
    const types = ir.TypeTable.borrow(Types, self.program.types);

    const store: Store = .{
        .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries),
        .active = self.state_active,
        .count = self.program.stores.count(),
        .mode = switch (self.program.store_mode) {
            .transaction => .transaction,
            .orchestration => .orchestration,
        },
    };

    const storage: Storage = .{
        .kinds = self.program.types.kinds,
        .first = self.program.types.first,
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
    };

    const Anchors = std.meta.Child(@FieldType(Projection, "anchors"));

    const anchors: Anchors = .{
        .kinds = zx.columns.slice(@FieldType(Anchors, "kinds"), table.kinds),
        .payloads = table.payloads,
        .call_functions = table.call_functions,
        .value_functions = self.value_functions,
    };

    const Path = std.meta.Child(@FieldType(Projection, "path"));
    const cache = self.cache.view(std.meta.Child(@FieldType(Path, "cache")));
    const queries = zx.columns.slice(@FieldType(Projection, "queries"), self.state_plan.queries);

    const path: Path = .{
        .kinds = anchors.kinds,
        .types = table.types,
        .payloads = table.payloads,
        .projection_targets = table.projection_targets,
        .projection_indices = table.projection_indices,
        .index_targets = table.index_targets,
        .index_values = table.index_values,
        .type_kinds = storage.kinds,
        .type_first = storage.first,
        .field_names = self.program.types.field_names,
        .queries = queries,
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .cache = &cache,
    };

    const projection: Projection = .{
        .anchors = &anchors,
        .path = &path,
        .storage = &storage,
        .queries = queries,
        .active = self.state_active,
        .iteration = self.iteration_value != null,
        .loop_fields = if (self.loop_fields) |fields| &.{
            .states = fields.states,
            .borrowed = fields.borrowed,
        } else null,
    };

    const parallel: Parallel = if (table.kinds[row] == .Parallel) prepare: {
        const payload = self.program.expression(id).value.parallel;
        const output_type = self.program.typeOf(@fromBackingInt(table.types[row]));

        break :prepare .{
            .tasks = payload.tasks,
            .fields = payload.fields,
            .object_names = if (output_type == .object) output_type.object.names else null,
        };
    } else .{ .tasks = &.{}, .fields = &.{}, .object_names = null };

    const References = std.meta.Child(@FieldType(Input, "references"));
    const members_view = Environment(References).init(self);
    const references = members_view.borrow(self);

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .store = &store,
        .projection = &projection,
        .splice = &.{
            .regular = zx.columns.pointer(@FieldType(Splice, "regular"), &cache),
            .iteration = if (self.iteration_value) |context| &context.cache.view(ActiveCache) else null,
        },
        .expressions = &expressions,
        .references = &references,
        .types = &types,
        .id = row,
        .kind = @fromBackingInt(@backingInt(table.kinds[row])),
        .type_id = table.types[row],
        .parallel = &parallel,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var launch: RegularStore = undefined;
    var host: RegularHost = .{ .lowering = self, .store_0 = &launch };
    launch = &host.launch.state;

    const output = regular_entry.executeIn(memory.allocator(), &input, &host) catch |err| return executionFailure(err);

    self.uses_context = self.uses_context or output.uses_context;
    self.uses_io = self.uses_io or output.uses_io;

    if (output.used_symbol) |symbol| self.used[symbol] = true;

    return @fromBackingInt(output.expression);
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(value_entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const expressions = zx.columns.borrow(Expressions, @as(*const ir.ExpressionTable, &self.program.expressions));
    const Dispatch = std.meta.Child(@FieldType(Input, "dispatch"));
    const row = @backingInt(id);
    const expression_table = &self.program.expressions;
    const category = expression_table.kinds[row];
    const type_id = expression_table.types[row];
    const flags = self.plan.get(id);
    const Cache = std.meta.Child(@FieldType(Dispatch, "cache"));
    const state = self.cache.view(std.meta.Child(@FieldType(Cache, "state")));
    const cached: Cache = .{ .state = &state, .key = row };

    const dispatch: Dispatch = .{
        .kind = zx.columns.view(@FieldType(Dispatch, "kind"), category),
        .type_kind = self.program.types.kinds[type_id],
        .query = zx.columns.view(@FieldType(Dispatch, "query"), self.state_plan.queries[type_id]),
        .normalize = flags.normalize,
        .renew = flags.renew,
        .active = self.state_active,
        .cache = &cached,
        .value_function = if (category == .Call) self.value_functions[expression_table.call_functions[expression_table.payloads[row]]] else false,
    };

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .expressions = &expressions,
        .types = &types,
        .id = @backingInt(id),
        .dispatch = &dispatch,
    };

    return invokeWith(self, value_entry, &input);
}

pub fn iteration(self: *Iteration, id: ir.ExprId, plan: anytype) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(iteration_entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const Splice = std.meta.Child(@FieldType(Input, "splice"));
    const RegularCache = std.meta.Child(@FieldType(Splice, "regular"));
    const ActiveCache = std.meta.Child(@typeInfo(@FieldType(Splice, "iteration")).optional.child);
    const table: *const ir.ExpressionTable = &self.lowering.program.expressions;
    const expressions = zx.columns.borrow(Expressions, table);
    const mutation = zx.columns.borrow(std.meta.Child(@FieldType(Input, "mutation")), table);

    comptime view.compatible(@TypeOf(plan.route), @FieldType(Input, "route"));

    const probe: std.meta.Child(@FieldType(Input, "probe")) = .{ .checked = plan.probe.checked, .value = plan.probe.value };
    const References = std.meta.Child(@FieldType(Input, "references"));
    const members_view = Environment(References).init(self.lowering);
    const references = members_view.borrow(self.lowering);

    const input: Input = .{
        .frame = @ptrCast(self.lowering),
        .writer = @ptrCast(self.lowering),
        .expressions = &expressions,
        .references = &references,
        .mutation = &mutation,
        .members = &.{
            .field_names = self.lowering.program.types.field_names,
            .type_first = self.lowering.program.types.first,
        },
        .splice = &.{
            .regular = &self.lowering.cache.view(RegularCache),
            .iteration = if (self.lowering.iteration_value) |context| &context.cache.view(ActiveCache) else null,
        },
        .id = @backingInt(id),
        .route = @fromBackingInt(@backingInt(plan.route)),
        .probe = &probe,
        .value = plan.value,
        .value_call = plan.value_call,
        .argument = if (self.argument) |argument| @backingInt(argument.value) else null,
    };

    var scratch = std.heap.ArenaAllocator.init(self.lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = iteration_entry.executeIn(memory.allocator(), &input) catch |err| return executionFailure(err);

    if (output.reused) try self.reads.increment(self.lowering.allocator, id);
    if (output.used_symbol) |symbol| self.lowering.used[symbol] = true;

    return @fromBackingInt(output.expression);
}

pub fn binary(self: *Lower, term: @FieldType(@FieldType(ir.ExpressionRow, "value"), "binary")) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(binary_entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const expressions = zx.columns.borrow(Expressions, @as(*const ir.ExpressionTable, &self.program.expressions));
    const types = ir.TypeTable.borrow(Types, self.program.types);

    comptime view.compatible(@TypeOf(term.operator), @FieldType(Input, "operator"));

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .expressions = &expressions,
        .types = &types,
        .operator = @fromBackingInt(@intCast(@backingInt(term.operator))),
        .left_ir = @backingInt(term.left),
        .right_ir = @backingInt(term.right),
    };

    return invokeWith(self, binary_entry, &input);
}

pub fn invoke(comptime entry: type, input: entry.Input) Lower.Error!node.ExpressionId {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return @fromBackingInt(entry.executeIn(empty.allocator(), input) catch |err| return executionFailure(err));
}

pub fn invokeWith(self: *Lower, comptime entry: type, input: entry.Input) Lower.Error!node.ExpressionId {
    return invokeBuffered(self, entry, input, 512);
}

pub fn invokeBuffered(self: *Lower, comptime entry: type, input: entry.Input, comptime capacity: usize) Lower.Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [capacity]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    return @fromBackingInt(entry.executeIn(memory.allocator(), input) catch |err| return executionFailure(err));
}

pub fn invokeOptional(comptime entry: type, input: entry.Input) Lower.Error!?node.ExpressionId {
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const output = entry.executeIn(empty.allocator(), input) catch |err| return executionFailure(err);

    return if (output) |id| @fromBackingInt(id) else null;
}

pub fn execute(comptime entry: type, input: entry.Input) Lower.Error!void {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    entry.executeIn(empty.allocator(), input) catch |err| return executionFailure(err);
}

pub fn executeWith(self: *Lower, comptime entry: type, input: entry.Input) Lower.Error!void {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();
    entry.executeIn(memory.allocator(), input) catch |err| return executionFailure(err);
}

fn executionFailure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        error.IndexOutOfBounds => unreachable,
        else => unreachable,
    };
}

fn Environment(comptime View: type) type {
    return struct {
        const Member = std.meta.Child(@FieldType(View, "stack"));
        stack: Member,
        state: Member,
        pub fn init(self: *const Lower) @This() {
            return .{
                .stack = self.stack_symbols.view(Member),
                .state = self.state_symbols.view(Member),
            };
        }
        pub fn borrow(self: *const @This(), lowering: *const Lower) View {
            return .{
                .names = lowering.names,
                .stack = &self.stack,
                .state = &self.state,
                .active = lowering.state_active,
                .public_value_output = lowering.public_value_output,
            };
        }
    };
}
