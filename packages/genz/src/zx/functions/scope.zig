const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const context = @import("context.zig");
const exports = @import("generated_genz_exports");
const Form = @typeInfo(@TypeOf(exports.function_context_scopeValue)).@"fn".param_types[1].?;
const Rule = @typeInfo(@typeInfo(@TypeOf(exports.function_context_scopeValue)).@"fn".return_type.?).error_union.payload;

pub inline fn inherit(parent: *Lower, comptime form: Form) Lower {
    @setEvalBranchQuota(10_000);

    const scope = comptime rule(form);

    var child: Lower = .{
        .allocator = parent.allocator,
        .workspace = parent.workspace,
        .expr_scratch = parent.expr_scratch,
        .program = parent.program,
        .entry_flags = parent.entry_flags,
        .builder = parent.builder,
        .types = parent.types,
        .layouts = parent.layouts,
        .state_plan = parent.state_plan,
        .state_symbols = switch (scope.members) {
            .Empty => .{ .allocator = parent.allocator },
            .Borrow => parent.state_symbols.inherit(),
            .Keep => parent.state_symbols,
        },
        .stack_symbols = .{ .allocator = parent.allocator },
        .cache = .{ .allocator = parent.allocator },
        .task_functions = parent.task_functions,
    };

    const Inherited = @FieldType(Rule, "inherit");

    inline for (@typeInfo(Inherited).@"struct".field_names) |field| {
        if (comptime std.mem.eql(u8, field, "zx_origin")) continue;
        if (comptime @field(scope.inherit, field)) @field(child, field) = @field(parent.*, field);
    }

    if (comptime !@hasField(Inherited, "mutable_symbols")) {
        child.mutable_symbols = parent.mutable_symbols;
    }

    return child;
}

pub fn reserve(self: *Lower, allocator: std.mem.Allocator, comptime form: Form) Lower.Error!void {
    const scope = comptime rule(form);

    try context.allocate(self, allocator, @fromBackingInt(@backingInt(scope.names)), self.used.len, self.cache_reads.len);
    try context.clear(self);
}

pub fn installPredicate(program: *ir.Program, predicates: *const ir.ContractTable, index: usize) void {
    program.symbols = predicates.symbols[index];
    program.expressions = predicates.expressions[index];
}

pub fn installFunction(program: *ir.Program, index: usize, comptime form: enum { Function, Native }) void {
    const functions = &program.functions;

    if (form == .Function) {
        program.symbols = functions.symbols[index];
        program.expressions = functions.expressions[index];
        program.body = functions.controlAt(index);
    }

    program.input_type = @fromBackingInt(functions.input_types[index]);
    program.output_type = @fromBackingInt(functions.output_types[index]);
    program.stores = functions.stores[index];
    program.store_mode = functions.store_modes[index];

    if (form == .Function) program.contracts = functions.contracts[index];
}

pub inline fn publish(parent: *Lower, child: *const Lower, comptime form: Form) void {
    const flags = comptime rule(form).publish;
    const Input = zx.facade.DerefOne(@typeInfo(@TypeOf(exports.function_scope_effects)).@"fn".param_types[1].?);
    const Effects = zx.facade.DerefField(Input, "parent");
    var before: Effects = undefined;
    var after: Effects = undefined;
    var enabled: Effects = undefined;

    inline for (@typeInfo(Effects).@"struct".field_names) |field| {
        @field(before, field) = if (comptime std.mem.eql(u8, field, "input")) flags.input and parent.used[0] else @field(parent.*, field);
        @field(after, field) = if (comptime std.mem.eql(u8, field, "input")) flags.input and child.used[0] else @field(child.*, field);
        @field(enabled, field) = @field(flags, field);
    }

    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);

    const request: Input = .{
        .parent = zx.facade.ref(@FieldType(Input, "parent"), &before),
        .child = zx.facade.ref(@FieldType(Input, "child"), &after),
        .publish = zx.facade.ref(@FieldType(Input, "publish"), &enabled),
    };

    const result = zx.columns.invoke(exports.function_scope_effects, fixed.allocator(), &request) catch unreachable;

    inline for (@typeInfo(Effects).@"struct".field_names) |field| {
        if (comptime @field(flags, field)) {
            if (comptime std.mem.eql(u8, field, "input")) {
                parent.used[0] = result.input;
            } else {
                @field(parent.*, field) = @field(result, field);
            }
        }
    }

    if (flags.serial) parent.serial = child.serial;
    if (flags.references) parent.reference_storage = child.reference_storage;
}

fn rule(comptime form: Form) Rule {
    @setEvalBranchQuota(10_000);

    return exports.function_context_scopeValue(.failing, form) catch unreachable;
}

pub fn applyNames(lowering: *Lower, updates: anytype) void {
    for (updates) |update| lowering.names[@intCast(update.symbol)] = update.name;
}

pub fn toggleMutable(mutable: []bool, allocator: std.mem.Allocator, sources: []const u32) ![]bool {
    const saved = try allocator.alloc(bool, sources.len);

    for (sources, 0..) |src, i| {
        saved[i] = src < mutable.len and mutable[src];

        if (src < mutable.len) mutable[src] = true;
    }

    return saved;
}

pub fn restoreScope(l: *Lower, sources: []const u32, saved_mutable: []const bool, borrows: anytype, names: anytype) void {
    var i = sources.len;

    while (i > 0) : (i -= 1) if (sources[i - 1] < l.mutable_symbols.len) {
        l.mutable_symbols[sources[i - 1]] = saved_mutable[i - 1];
    };

    if (borrows) |items| for (items) |it| {
        if (l.used[@intCast(it.symbol)]) l.used[@intCast(it.source)] = true;

        l.names[@intCast(it.symbol)] = it.name;
        l.borrowed_symbols[@intCast(it.symbol)] = it.borrowed;
    };

    if (names) |items| applyNames(l, items);
}

pub fn runSortWorker(self: *Lower, worker: *Lower, sw: anytype, comptime BodyState: type) Lower.Error!struct { value: u32, state: BodyState } {
    const bindings = sw.worker.bindings;

    defer applyNames(self, bindings.restore);

    worker.state_symbols.state = @import("../members.zig").fromSlices(bindings.count, bindings.keys, bindings.buckets);

    for (bindings.symbols, bindings.names) |symbol, name| self.names[symbol] = name;

    const value = @backingInt(try worker.expr(@fromBackingInt(sw.worker.source.body_expr)));

    return .{ .value = value, .state = .{ .uses_allocator = worker.uses_allocator, .uses_io = worker.uses_io, .uses_process = worker.uses_process, .used = worker.used, .names = worker.names, .references = worker.reference_storage.items } };
}
