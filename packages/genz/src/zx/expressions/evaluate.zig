const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = @import("generated_lower_parallel");
const value_entry = @import("generated_lower_value");
const Probe = @import("../expression_map.zig").Probe;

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

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    const table: *const ir.ExpressionTable = &self.program.expressions;
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(std.meta.Child(regular_entry.Input), "types")), self.program.types);
    const RegularSplice = std.meta.Child(@FieldType(std.meta.Child(regular_entry.Input), "splice"));
    const ActiveCache = std.meta.Child(@typeInfo(@FieldType(RegularSplice, "iteration")).optional.child);
    const References = std.meta.Child(@FieldType(std.meta.Child(regular_entry.Input), "references"));
    const Member = std.meta.Child(@FieldType(References, "stack"));

    const references: References = .{
        .names = self.names,
        .stack = &self.stack_symbols.view(Member),
        .state = &self.state_symbols.view(Member),
        .active = self.state_active,
        .public_value_output = self.public_value_output,
    };

    const splice: RegularSplice = .{
        .regular = &self.cache.view(std.meta.Child(@FieldType(RegularSplice, "regular"))),
        .iteration = if (self.iteration_value) |context| &context.cache.view(ActiveCache) else null,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const Input = std.meta.Child(regular_entry.Input);
    const Buffered = std.meta.Child(std.meta.Child(@FieldType(Input, "buffered")));

    const buffered: Buffered = if (active) |context| .{
        .layouts = zx.columns.slice(@FieldType(Buffered, "layouts"), self.layout_types),
        .inline_lists = context.inline_lists,
        .symbols = &context.symbols.view(std.meta.Child(@FieldType(Buffered, "symbols"))),
        .probe = &probe.view(std.meta.Child(@FieldType(Buffered, "probe"))),
        .argument_id = if (context.argument) |argument| @backingInt(argument.id) else null,
        .argument_value = if (context.argument) |argument| @backingInt(argument.value) else null,
        .store_backed = self.placement.store_backed,
    } else undefined;

    const Store = std.meta.Child(@FieldType(Input, "store"));
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const expressions = zx.columns.borrow(Expressions, table);

    const store: Store = .{
        .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries),
        .active = self.state_active,
        .count = self.program.stores.count(),
        .mode = zx.columns.view(@FieldType(Store, "mode"), self.program.store_mode),
        .ephemeral_getters = self.placement.ephemeral_getters,
    };

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .store = &store,
        .projection = &.{
            .field_names = self.program.types.field_names,
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .value_functions = self.value_functions,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
            .iteration = self.iteration_value != null,
            .loop_fields = if (self.loop_fields) |fields| &.{ .states = fields.states, .borrowed = fields.borrowed } else null,
        },
        .splice = &splice,
        .expressions = &expressions,
        .functions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), @as(*const ir.FunctionTable, &self.program.functions)),
        .native_names = self.program.native_modules.import_names,
        .references = &references,
        .types = &types,
        .id = @backingInt(id),
        .buffered = if (active != null) &buffered else null,
    };

    var launch: RegularStore = undefined;
    var host: RegularHost = .{ .lowering = self, .store_0 = &launch };
    launch = &host.launch.state;

    const output = regular_entry.executeIn(memory.allocator(), &input, &host) catch |err| return executionFailure(err);

    if (output.reused orelse false) try active.?.reads.increment(self.allocator, id);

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
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .expressions = &expressions,
        .functions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), @as(*const ir.FunctionTable, &self.program.functions)),
        .native_names = self.program.native_modules.import_names,
        .types = &types,
        .id = @backingInt(id),
        .active = self.state_active,
        .cache = &self.cache.view(std.meta.Child(@FieldType(Input, "cache"))),
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .selected = self.state_plan.selected,
        .queries = zx.columns.slice(@FieldType(Input, "queries"), self.state_plan.queries),
        .value_functions = self.value_functions,
    };

    return invokeBuffered(self, value_entry, &input, 512);
}

pub fn invokeBuffered(self: *Lower, comptime entry: type, input: entry.Input, comptime capacity: usize) Lower.Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [capacity]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    return @fromBackingInt(entry.executeIn(memory.allocator(), input) catch |err| return executionFailure(err));
}

fn executionFailure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        error.IndexOutOfBounds => unreachable,
        else => unreachable,
    };
}

pub fn lowerMatch(self: *Lower, id: ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const table: *const ir.ExpressionTable = &self.program.expressions;
    const subject = if (table.match_subjects[table.payloads[@backingInt(id)]]) |row| @as(ir.ExprId, @fromBackingInt(row)) else null;
    const previous = if (subject) |key| self.cache.get(key) else null;

    defer if (subject) |key| {
        if (self.cache.get(key) != previous) self.cache.restoreEntry(self.allocator, key, previous);
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const entry = @import("generated_lower_match_result");
    const Input = std.meta.Child(entry.Input);
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), table),
        .types = &types,
        .id = @backingInt(id),
        .layout = layout,
    };

    const publisher: CachePublisher = .{ .lowering = self };
    const output = entry.executeIn(buffered.allocator(), &input, publisher) catch |err| return executionFailure(err);

    return @fromBackingInt(output);
}

pub const Native = struct {
    const Error = Lower.Error;
    const aggregate = @import("../aggregate.zig");
    const collections = @import("../collections/workflow.zig");
    const scope = @import("../scope.zig");
    const mode_types = @import("../iteration_value/types.zig");
    const value_call = @import("../invocation/execute.zig").Value;

    pub fn lowerExpression(frame: *anyopaque, id: u32, checked: bool, cached: ?u32, access: ?Api.ExpressionAccess, capture: ?*const Api.OperandCapture) Error!u32 {
        const self = borrow(frame);
        const expression: ir.ExprId = @fromBackingInt(id);
        const probe: @import("../expression_map.zig").Probe = .{ .checked = checked, .value = cached };

        if (access) |mode| return @backingInt(switch (mode) {
            .Regular => try self.regularWithCache(expression, probe),
            .Value => try value_call.expression(self, expression),
        });

        const previous = self.capture;

        if (capture) |boundary| {
            self.capture = .{
                .name = boundary.name,
                .label = boundary.label,
                .failure = @fromBackingInt(boundary.failure),
            };
        }

        defer if (capture != null) {
            self.capture = previous;
        };

        return @backingInt(try self.exprWithCache(expression, probe));
    }
    pub fn lowerTerm(frame: *anyopaque, id: u32, operation: Api.LowerTerm) Error!u32 {
        const self = borrow(frame);
        const expression: ir.ExprId = @fromBackingInt(id);
        const row = self.program.expression(expression);

        return @backingInt(switch (operation) {
            .Match, .ValueMatch => try lowerMatch(self, expression, operation == .ValueMatch),
            .Object => try aggregate.object(self, expression, row.value.object),
            .ValueObject => try aggregate.objectValue(self, expression),
            .BufferedList, .BufferedAggregate => try Iteration.Literals.lower(self.iteration_value.?, expression, row),
            .Collection => try collections.run(self, expression, null, false),
            .CollectionLayout => try collections.run(self, expression, try self.layoutExpr(row.type_id), false),
            .BufferedCollection => try collections.run(self, expression, try mode_types.get(self.iteration_value.?, row.type_id), false),
            .RemovedCollection => try collections.run(self, expression, null, true),
            .Update => try @import("../collections/branch.zig").lowerUpdate(self, expression),
            .Transform => try @import("../transform.zig").lower(self, expression, row.value.transform),
            .Scope => try scope.lower(self, row.value.scope),
            .ValueScope => try scope.lowerValue(self, row.value.scope),
            .BufferedScope => try @import("../scope.zig").GeneratedScope.iteration(self.iteration_value.?, row.value.scope),
            .Iteration => try @import("../iteration.zig").lower(self, expression, row.value.iteration),
            .ValueIteration => try @import("../iteration.zig").lowerValue(self, expression, row.value.iteration),
            .DiscardIteration => try @import("../iteration.zig").discard(self, expression),
            .Call, .ValueCall => try @import("../invocation/execute.zig").value(self, null, .{ .invocation = row.value.call, .id = expression }, if (operation == .ValueCall) false else null),
            .BufferedCall, .BufferedValueCall => try @import("../iteration_value/invocation.zig").lower(self.iteration_value.?, expression, row, operation == .BufferedValueCall),
        });
    }
};
