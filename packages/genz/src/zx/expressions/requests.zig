const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const scope = @import("../functions/scope.zig");

pub fn resolve(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Receipt: type) Lower.Error!Receipt {
    var receipt = std.mem.zeroes(Receipt);

    if (request.borrow) |pending| {
        const Result = std.meta.Child(@typeInfo(@FieldType(Receipt, "borrowed")).optional.child);
        receipt.borrowed = try @import("../invocation/execute.zig").BorrowedArgument.resolve(self, allocator, pending, Result);
    } else if (request.task) |pending| {
        const Started = std.meta.Child(@typeInfo(@FieldType(Receipt, "task")).optional.child);
        const started = try startTask(self, allocator, pending);
        const result = try allocator.create(Started);
        result.* = zx.columns.view(Started, started);
        receipt.task = result;
    } else if (request.consumer) |pending| {
        receipt.consumer = try @import("evaluate.zig").consumeConsumer(self, allocator, pending);
    } else if (@hasField(@TypeOf(request.*), "observe") and request.observe != null) {
        const obs = request.observe.?;

        receipt.prior = try self.cache.observe(self.allocator, @fromBackingInt(obs.key), @fromBackingInt(obs.reference), self.cache_reads);
    } else if (@hasField(@TypeOf(request.*), "bind_cache") and request.bind_cache != null) {
        const bind = request.bind_cache.?;

        try self.cache.put(self.allocator, @fromBackingInt(bind.key), @fromBackingInt(bind.reference));
    } else {
        const expr = request.expression.?;

        if (@hasField(@TypeOf(expr.*), "capture_symbol") and expr.capture_symbol != null) {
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

fn startTask(self: *Lower, allocator: std.mem.Allocator, source: anytype) Lower.Error!std.meta.Child(@typeInfo(@FieldType(std.meta.Child(zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteTaskStart", "execute_task_start").Output), "started")).optional.child) {
    const workflow = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteTaskStart", "execute_task_start");
    const Request = std.meta.Child(workflow.Input);
    const Open = std.meta.Child(@FieldType(Request, "open"));
    const Source = std.meta.Child(@FieldType(Open, "source"));
    const Start = std.meta.Child(@typeInfo(@FieldType(Request, "start")).optional.child);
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
    const open: Open = .{ .source = &.{ .lower = @ptrCast(self), .writer = @ptrCast(&writer), .auxiliary_base = self.task_declarations.count(), .task = source.task, .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)), .types = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "types")), @as(*const ir.TypeTable, &self.program.types)), .symbol_types = self.program.symbols.types, .process = process }, .names = worker.names };
    const prepared = (workflow.executeIn(allocator, &.{ .open = &open, .body = null, .start = null }) catch |err| return publication.failure(err)).prepared.?;

    const value = body: {
        const bindings = prepared.bindings;

        defer @import("../scope/reuse.zig").applyNames(self, bindings.restore);

        for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

        break :body @backingInt(try worker.expr(@fromBackingInt(prepared.source.body_expr)));
    };

    const finished = workflow.executeIn(allocator, &.{
        .open = &open,
        .body = &.{ .prepared = prepared, .lowered = value, .state = &.{ .uses_allocator = worker.uses_allocator, .uses_io = worker.uses_io, .uses_process = worker.uses_process, .used = worker.used, .names = worker.names, .references = worker.reference_storage.items } },
        .start = &.{ .source = zx.columns.pointer(@FieldType(Start, "source"), source), .process = process, .names = self.names, .count = stack.count, .keys = zx.columns.listSlice([]const u32, stack.keys), .buckets = zx.columns.listSlice([]const u32, stack.buckets) },
    }) catch |err| return publication.failure(err);

    for (finished.captures.?) |symbol| self.used[symbol] = true;

    return finished.started.?.*;
}
