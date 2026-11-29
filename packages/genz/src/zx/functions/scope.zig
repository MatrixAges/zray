const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const context = @import("context.zig");
const entry = @import("generated_function_context_scope");
const Rule = @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload;

pub inline fn inherit(parent: *Lower, comptime form: entry.Input) Lower {
    @setEvalBranchQuota(10_000);

    const scope = comptime rule(form);

    var child: Lower = .{
        .allocator = parent.allocator,
        .workspace = parent.workspace,
        .program = parent.program,
        .entry_flags = parent.entry_flags,
        .builder = parent.builder,
        .types = parent.types,
        .layouts = parent.layouts,
        .state_plan = parent.state_plan,
        .state_symbols = switch (scope.members) {
            .Empty => .empty,
            .Borrow => parent.state_symbols.inherit(),
            .Keep => parent.state_symbols,
        },
        .task_functions = parent.task_functions,
    };

    inline for (.{
        scope.type_views,
        scope.type_storage,
        scope.body_storage,
        scope.function_effects,
        scope.function_facts,
        scope.value_facts,
        scope.loop_facts,
        scope.module_scope,
        scope.module_names,
        scope.publication,
        scope.cached,
        scope.represented,
        scope.locals,
        scope.loop_fields,
        scope.references,
        scope.serial,
        scope.effects,
        scope.process,
        scope.borrowed_names,
    }) |names| {
        comptime var fields = std.mem.tokenizeScalar(u8, names, ' ');

        inline while (comptime fields.next()) |field| {
            @field(child, field) = @field(parent.*, field);
        }
    }

    return child;
}

pub fn reserve(self: *Lower, allocator: std.mem.Allocator, comptime form: entry.Input) Lower.Error!void {
    const scope = comptime rule(form);
    const symbols = if (scope.names == .Input) 1 else self.used.len;
    const expressions = if (scope.names == .Input) self.program.expressions.count() else self.cache_reads.len;

    try context.allocate(self, allocator, @fromBackingInt(@backingInt(scope.names)), symbols, expressions);
    try context.clear(self);
}

pub fn installPredicate(program: *ir.Program, predicates: *const ir.ContractTable, index: usize) void {
    program.symbols = predicates.symbols[index].*;
    program.expressions = predicates.expressions[index].*;
}

pub fn installFunction(program: *ir.Program, index: usize, comptime form: enum { Function, Native }) void {
    const functions = &program.functions;

    if (form == .Function) {
        program.symbols = functions.symbols[index].*;
        program.expressions = functions.expressions[index].*;
        program.body = functions.controlAt(index);
    }

    program.input_type = @fromBackingInt(functions.input_types[index]);
    program.output_type = @fromBackingInt(functions.output_types[index]);
    program.stores = functions.stores[index].*;
    program.store_mode = functions.store_modes[index];

    if (form == .Function) program.contracts = functions.contracts[index].*;
}

pub inline fn publish(parent: *Lower, child: *const Lower, comptime form: entry.Input) void {
    const flags = comptime rule(form).publish;
    const entry_effects = @import("generated_function_scope_effects");
    const Input = std.meta.Child(entry_effects.Input);
    const Effects = std.meta.Child(@FieldType(Input, "parent"));

    const before: Effects = .{
        .input = flags.input and parent.used[0],
        .uses_allocator = parent.uses_allocator,
        .uses_io = parent.uses_io,
        .uses_parallel = parent.uses_parallel,
    };

    const after: Effects = .{
        .input = flags.input and child.used[0],
        .uses_allocator = child.uses_allocator,
        .uses_io = child.uses_io,
        .uses_parallel = child.uses_parallel,
    };

    const enabled: Effects = .{
        .input = flags.input,
        .uses_allocator = flags.uses_allocator,
        .uses_io = flags.uses_io,
        .uses_parallel = flags.uses_parallel,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const request: Input = .{ .parent = &before, .child = &after, .publish = &enabled };
    const result = zx.columns.invoke(entry_effects.executeValue, fixed.allocator(), &request) catch unreachable;

    if (flags.uses_allocator) parent.uses_allocator = result.uses_allocator;
    if (flags.uses_io) parent.uses_io = result.uses_io;
    if (flags.uses_parallel) parent.uses_parallel = result.uses_parallel;
    if (flags.input) parent.used[0] = result.input;
    if (flags.serial) parent.serial = child.serial;
    if (flags.references) parent.reference_storage = child.reference_storage;
}

fn rule(comptime form: entry.Input) Rule {
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return entry.executeValue(fixed.allocator(), form) catch unreachable;
}
