const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const scope = @import("../functions/scope.zig");

pub fn resolve(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Receipt: type) Lower.Error!Receipt {
    var receipt = std.mem.zeroes(Receipt);

    if (request.borrow) |pending| {
        const Result = zx.facade.DerefOptionalField(Receipt, "borrowed");

        receipt.borrowed = zx.facade.ref(@FieldType(Receipt, "borrowed"), try resolveBorrowed(self, allocator, pending, Result));
    } else if (request.task) |pending| {
        const Started = zx.facade.DerefOptionalField(Receipt, "task");
        const started = try @import("evaluate.zig").startTask(self, pending, Started);
        const result = try allocator.create(Started);
        result.* = zx.columns.view(Started, started);
        receipt.task = zx.facade.ref(@FieldType(Receipt, "task"), result);
    } else if (request.consumer) |pending| {
        receipt.consumer = try consumeConsumer(self, allocator, pending);
    } else if (@hasField(zx.facade.DerefOne(@TypeOf(request)), "observe") and request.observe != null) {
        const obs = request.observe.?;

        receipt.prior = try self.cache.observe(self.allocator, @fromBackingInt(obs.key), @fromBackingInt(obs.reference), self.cache_reads);
    } else if (@hasField(zx.facade.DerefOne(@TypeOf(request)), "bind_cache") and request.bind_cache != null) {
        const bind = request.bind_cache.?;

        try self.cache.put(self.allocator, @fromBackingInt(bind.key), @fromBackingInt(bind.reference));
    } else {
        const expr = request.expression.?;

        if (@hasField(zx.facade.DerefOne(@TypeOf(expr)), "capture_symbol") and expr.capture_symbol != null) {
            const sym = expr.capture_symbol.?;
            const prev_used = self.used[sym];
            self.used[sym] = false;
            receipt.expression = @backingInt(try @import("operand.zig").lower(self, expr));
            receipt.capture_unused = !self.used[sym];
            self.used[sym] = prev_used or self.used[sym];
        } else {
            receipt.expression = @backingInt(try @import("operand.zig").lower(self, expr));
        }
    }

    return receipt;
}

pub fn runTaskWorker(self: *Lower, allocator: std.mem.Allocator, prepared: anytype, comptime BodyState: type) Lower.Error!struct { value: u32, state: BodyState } {
    self.uses_allocator = true;
    self.uses_io = true;
    self.uses_process = self.uses_process or self.entry_flags.body_process;

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, allocator, .Task);

    const bindings = prepared.bindings;

    defer scope.applyNames(self, bindings.restore);

    for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

    const value = @backingInt(try worker.expr(@fromBackingInt(prepared.source.body_expr)));

    return .{ .value = value, .state = .{ .uses_allocator = worker.uses_allocator, .uses_io = worker.uses_io, .uses_process = worker.uses_process, .used = worker.used, .names = worker.names, .references = worker.reference_storage.items } };
}

pub fn scopeInput(self: *const Lower, comptime ScopeSource: type, incoming_loop: ?u32, layout: bool) ScopeSource {
    return .{ .control = zx.columns.pointer(@FieldType(ScopeSource, "control"), self.program.body.control), .symbol_names = self.program.symbols.names, .constructed_outputs = self.constructed_outputs, .value_output = self.value_output, .scalar = self.entry_flags.scalar, .tasks = self.entry_flags.tasks, .output_type = @backingInt(self.program.output_type), .layouts = zx.columns.slice(@FieldType(ScopeSource, "layouts"), self.layout_types), .used = self.used, .mutable_symbols = self.mutable_symbols, .allow_borrow_input = self.borrow_input and !self.thread_state and !self.public_value_output and !self.abi_state, .allow_plain_input = !self.borrow_input and !self.thread_state and !self.public_value_output and !self.abi_state, .allow_thread_input = self.thread_state and !self.public_value_output and !self.abi_state, .in_place_state = incoming_loop, .iteration_locals = null, .loop_symbols = if (self.loop_fields) |f| f.symbols else null, .layout = layout };
}

pub fn consumeConsumer(self: *Lower, allocator: std.mem.Allocator, source: anytype) Lower.Error!?u32 {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteSimd", "execute_simd");
    const Request = zx.facade.DerefOne(entry.Input);
    const Progress = zx.facade.DerefOptionalField(Request, "consumer");
    const Host = zx.facade.DerefOptionalField(Request, "host");
    const Facts = zx.facade.DerefField(Progress, "facts");
    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const own_scratch = allocator.ptr == @as(*anyopaque, self.expr_scratch);
    const mark = if (own_scratch) self.expr_scratch.checkpoint() else undefined;

    defer if (own_scratch) {
        if (self.expr_scratch.queryCapacity() > (512 << 10)) self.expr_scratch.rewind(mark) else self.expr_scratch.rewindRetainingCapacity(mark);
    };

    var progress: ?zx.facade.DerefOptionalField(Progress, "resolved") = null;

    while (true) {
        const host: Host = .{ .frame = @ptrCast(self), .writer = zx.columns.pointer(@FieldType(Host, "writer"), &writer), .state_active = self.state_active, .selected = self.state_plan.selected };
        const facts: Facts = .{ .count = self.cache.count, .current_gen = self.cache.current_gen, .gens = self.cache.gens.items, .values = self.cache.values.items, .store_mode = @fromBackingInt(@backingInt(self.effective_store_mode orelse self.program.store_mode)), .store_count = self.program.stores.count(), .capture = self.capture != null };
        const consumer: Progress = .{ .source = zx.columns.pointer(@FieldType(Progress, "source"), source), .facts = zx.facade.ref(@FieldType(Progress, "facts"), &facts), .resolved = if (progress) |*p| zx.facade.ref(@FieldType(Progress, "resolved"), p) else null };
        var request: Request = .{ .simd = null, .receipt = null, .host = zx.facade.ref(@FieldType(Request, "host"), &host), .consumer = zx.facade.ref(@FieldType(Request, "consumer"), &consumer) };
        const outcome = (try @import("evaluate.zig").runExchange(entry, self, allocator, &request, null)).consumer.?;
        const pending = outcome.pending orelse return outcome.root;
        const result = try @import("evaluate.zig").consume(self, @fromBackingInt(pending.attempt.value), .{ .symbol = @fromBackingInt(pending.attempt.symbol), .result = @fromBackingInt(pending.attempt.result), .layout = pending.attempt.layout });
        progress = .{ .cursor = pending.cursor, .choice = pending.choice, .root = if (result) |v| @backingInt(v) else null };
    }
}

pub fn callInput(self: *Lower, comptime CallIn: type, _: ir.ExprId, mode: anytype, direct: bool) CallIn {
    const fns = &self.program.functions;

    return .{
        .input_types = fns.input_types,
        .output_types = fns.output_types,
        .counts = if (self.state_active) self.slot_counts else &.{},
        .allows_allocation = self.allows_allocation,
        .constructed_outputs = self.constructed_outputs,
        .pure_functions = self.pure_functions,
        .local_functions = self.local_functions,
        .fresh_outputs = self.fresh_outputs,
        .io_functions = self.io_functions,
        .process_functions = self.process_functions,
        .environment = .{ .modules = self.function_modules, .self_function = if (self.self_function) |sid| @backingInt(sid) else null, .local_regular = self.local_regular_function },
        .store_functions = zx.columns.slice(@FieldType(CallIn, "store_functions"), fns.stores),
        .store_paths = self.program.stores.paths,
        .pending_name = self.pending_name,
        .operation = mode.op,
        .local = mode.local,
        .borrowed = mode.borrowed,
        .pointer = mode.pointer,
        .direct = direct,
    };
}

pub fn resolveBorrowed(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Result: type) Lower.Error!*const Result {
    const eval = @import("evaluate.zig");

    const res: ?@import("execution_abi").layouts.@"zig:ast_rows".StateConversion = switch (request.mode) {
        .Local => try eval.lowerCall(self, @fromBackingInt(request.id), .{ .borrowed = true, .pointer = false, .local = .{ .value = request.id, .boundary = request.boundary.?, .symbol = request.bound.?, .used = self.used, .flags = std.mem.sliceAsBytes(self.plan.flags), .scalar = self.entry_flags.scalar, .tasks = self.entry_flags.tasks } }),
        .Auto => try eval.lowerMaterialize(self, @fromBackingInt(request.id), null),
        .Object => blk: {
            const eval_keys = self.program.expression(@fromBackingInt(request.id)).value.object.evaluation;
            var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
            var memory = std.heap.BufferFirstAllocator.init(&buffer, allocator);
            const saved = try self.cache.snapshot(memory.allocator(), eval_keys);

            defer self.cache.restore(self.allocator, eval_keys, saved);

            break :blk try eval.lowerMaterialize(self, @fromBackingInt(request.id), eval_keys);
        },
        .BindCall => blk: {
            const inv = self.program.expression(@fromBackingInt(request.id)).value.call;
            const sc = @import("../state_value/root.zig").enterBorrowed(self);

            defer sc.restore();

            const cached = try self.cache.bind(self.allocator, inv.argument, @fromBackingInt(request.bound.?));

            defer cached.restore();

            break :blk (try eval.lowerCall(self, @fromBackingInt(request.id), .{ .borrowed = true, .pointer = false })).?;
        },
    };

    const out = try allocator.create(Result);

    out.* = if (res) |c| .{ .root = c.root, .parts = c.parts, .last = c.last, .prepared = true } else .{ .root = 0, .parts = &.{}, .last = 0, .prepared = false };

    return out;
}
