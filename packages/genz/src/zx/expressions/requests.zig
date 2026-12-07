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
        const resolved = try @import("../invocation/execute.zig").BorrowedArgument.resolve(self, allocator, pending, Result);

        receipt.borrowed = zx.facade.ref(@FieldType(Receipt, "borrowed"), resolved);
    } else if (request.task) |pending| {
        const Started = zx.facade.DerefOptionalField(Receipt, "task");
        const started = try startTask(self, allocator, pending);
        const result = try allocator.create(Started);
        result.* = zx.columns.view(Started, started);
        receipt.task = zx.facade.ref(@FieldType(Receipt, "task"), result);
    } else if (request.consumer) |pending| {
        receipt.consumer = try @import("evaluate.zig").consumeConsumer(self, allocator, pending);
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

fn startTask(self: *Lower, allocator: std.mem.Allocator, source: anytype) Lower.Error!zx.facade.DerefOptionalField(zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteTaskStart", "execute_task_start").Output, "started") {
    const workflow = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteTaskStart", "execute_task_start");
    const Request = zx.facade.DerefOne(workflow.Input);
    const Open = zx.facade.DerefField(Request, "open");
    const Source = zx.facade.DerefField(Open, "source");
    const Body = zx.facade.DerefOptionalField(Request, "body");
    const BodyState = zx.facade.DerefField(Body, "state");
    const Start = zx.facade.DerefOptionalField(Request, "start");
    const process = self.entry_flags.body_process;
    const stack = self.stack_symbols.current();

    self.uses_allocator = true;
    self.uses_io = true;
    self.uses_process = self.uses_process or process;

    var scratch: std.heap.ArenaAllocator = .init(self.workspace);

    defer scratch.deinit();

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, scratch.allocator(), .Task);

    const writer = publication.Writer.init(self).bind();
    const exprs = zx.columns.borrow(zx.facade.DerefField(Source, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));
    const types = zx.columns.borrow(zx.facade.DerefField(Source, "types"), @as(*const ir.TypeTable, &self.program.types));

    const open_src: Source = .{
        .lower = @ptrCast(self),
        .writer = zx.columns.pointer(@FieldType(Source, "writer"), &writer),
        .auxiliary_base = self.task_declarations.count(),
        .task = source.task,
        .expressions = zx.facade.ref(@FieldType(Source, "expressions"), &exprs),
        .types = zx.facade.ref(@FieldType(Source, "types"), &types),
        .symbol_types = self.program.symbols.types,
        .process = process,
    };

    const open: Open = .{ .source = zx.facade.ref(@FieldType(Open, "source"), &open_src), .names = worker.names };
    const prepared = (workflow.executeCanonical(allocator, .{ .open = zx.facade.ref(@FieldType(Request, "open"), &open), .body = null, .start = null }) catch |err| return publication.failure(err)).prepared.?;

    const value = body: {
        const bindings = prepared.bindings;

        defer @import("../scope/reuse.zig").applyNames(self, bindings.restore);

        for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

        break :body @backingInt(try worker.expr(@fromBackingInt(prepared.source.body_expr)));
    };

    const body_state: BodyState = .{ .uses_allocator = worker.uses_allocator, .uses_io = worker.uses_io, .uses_process = worker.uses_process, .used = worker.used, .names = worker.names, .references = worker.reference_storage.items };
    const body_val: Body = .{ .prepared = prepared, .lowered = value, .state = zx.facade.ref(@FieldType(Body, "state"), &body_state) };
    const start_val: Start = .{ .source = zx.columns.pointer(@FieldType(Start, "source"), source), .process = process, .names = self.names, .borrow_input = self.borrow_input, .borrowed_symbols = self.borrowed_symbols, .count = stack.count, .keys = zx.columns.listSlice([]const u32, stack.keys), .buckets = zx.columns.listSlice([]const u32, stack.buckets) };

    const finished = workflow.executeCanonical(allocator, .{
        .open = zx.facade.ref(@FieldType(Request, "open"), &open),
        .body = zx.facade.ref(@FieldType(Request, "body"), &body_val),
        .start = zx.facade.ref(@FieldType(Request, "start"), &start_val),
    }) catch |err| return publication.failure(err);

    for (finished.captures.?) |symbol| self.used[symbol] = true;

    return zx.facade.val(finished.started.?);
}
