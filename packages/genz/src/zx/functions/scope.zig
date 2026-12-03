const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const context = @import("context.zig");
const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionContextScope", "function_context_scope");
const facade = @import("generated_genz_analysis_facade");
const compile_time = @import("../comptime_operation.zig");
const Rule = compile_time.Output(facade, "function_context_scope");

pub inline fn inherit(parent: *Lower, comptime form: entry.Input) Lower {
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

    const Inherited = std.meta.Child(@FieldType(std.meta.Child(entry.Output), "inherit"));

    inline for (@typeInfo(Inherited).@"struct".field_names) |field| {
        if (comptime @field(scope.inherit, field)) @field(child, field) = @field(parent.*, field);
    }

    return child;
}

pub fn reserve(self: *Lower, allocator: std.mem.Allocator, comptime form: entry.Input) Lower.Error!void {
    const scope = comptime rule(form);

    try context.allocate(self, allocator, @fromBackingInt(@backingInt(scope.names)), self.used.len, self.cache_reads.len);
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
    const entry_effects = zx.facade.Operation(@import("generated_genz_emit_facade"), "FunctionScopeEffects", "function_scope_effects");
    const Input = std.meta.Child(entry_effects.Input);
    const Effects = std.meta.Child(@FieldType(Input, "parent"));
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
    const request: Input = .{ .parent = &before, .child = &after, .publish = &enabled };
    const result = zx.columns.invoke(entry_effects.executeValue, fixed.allocator(), &request) catch unreachable;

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

fn rule(comptime form: entry.Input) Rule {
    return compile_time.executeValue(facade, "FunctionContextScope", "function_context_scope", form);
}
