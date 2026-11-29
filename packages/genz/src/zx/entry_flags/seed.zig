const std = @import("std");
const ir = @import("zx").ir;

pub const Flags = struct { inlined: bool = false, body_process: bool, io: bool, process: bool, scalar: bool, tasks: bool, value: bool };

const minimum_record_fields = 6;
const maximum_routing_fields = 4;
const maximum_scalar_input_fields = 5;
const maximum_body_expressions = 192;
const maximum_result_fields = 4;
const maximum_scalar_expressions = 32;

pub fn analyze(program: ir.Program, functions: anytype) Flags {
    const io = Io.uses(program.expressions, program.contracts, functions.io);
    const process = Io.Capabilities.uses(program.expressions, program.contracts, functions.process);
    const tasks = @import("../allocator_seed.zig").Tasks.required(program, functions.tasks);

    return .{
        .inlined = !io and !process and !tasks and inlined(program, functions.self_function, functions.pure, functions.local),
        .value = eligibleEntry(program, functions.local),
        .scalar = scalarLocals(program, functions.local),
        .io = io,
        .process = process,
        .body_process = Io.Capabilities.uses(program.expressions, .{}, functions.process),
        .tasks = tasks,
    };
}

fn inlined(program: ir.Program, owner: ?ir.FunctionId, pure: []const bool, local: []const bool) bool {
    const function = owner orelse return false;

    if (program.stores.count() != 0 or parallel(program.body.block())) return false;
    if (program.contracts.kinds.len != 0 or program.expressions.count() > maximum_body_expressions) return false;

    const input = program.typeOf(program.input_type);
    const output = program.typeOf(program.output_type);

    if (input != .object) return false;

    var result = output;

    while (result == .optional) result = program.typeOf(result.optional);

    const primitive = result == .scalar or result == .enumeration or result == .error_set or result == .native_reference;

    if (primitive) {
        if (input.object.len > maximum_scalar_input_fields or program.expressions.count() > maximum_scalar_expressions) return false;
    } else if (input.object.len >= minimum_record_fields) {
        if (output != .object or resultFields(program.types, program.output_type, maximum_result_fields) > maximum_result_fields) return false;
    } else {
        if (input.object.len > maximum_routing_fields or result != .object or result.object.len > maximum_result_fields) return false;

        for (0..result.object.len) |index| {
            var field = program.typeOf(result.object.at(index).type_id);

            while (field == .optional) field = program.typeOf(field.optional);
            if (field != .scalar and field != .enumeration and field != .error_set) return false;
        }
    }

    var cost = program.expressions.count();

    for (program.expressions.kinds, 0..) |kind, index| switch (kind) {
        .Iteration, .Transform, .Task, .Parallel, .AwaitTask, .CancelTask => return false,
        .Object => {
            const fields = program.expressions.object_count[program.expressions.payloads[index]];

            if (fields > maximum_body_expressions - cost) return false;

            cost += fields;
        },
        else => {},
    };

    return calls(program.expressions, program.contracts, (if (primitive) local else pure)[0..@backingInt(function)]);
}

fn resultFields(types: ir.TypeTable, id: ir.TypeId, limit: usize) usize {
    const value = types.get(id);

    if (value == .optional) return if (limit == 0) 1 else 1 + resultFields(types, value.optional, limit - 1);
    if (value != .object and value != .tuple) return 0;

    const count = if (value == .object) value.object.len else value.tuple.len;

    if (count > limit) return limit + 1;

    var cost: usize = 0;

    for (0..count) |index| {
        cost += 1;

        if (cost <= limit) {
            const child = if (value == .object) value.object.at(index).type_id else value.tuple.at(index);

            cost += resultFields(types, child, limit - cost);
        }

        if (cost > limit) break;
    }

    return cost;
}

pub fn scalarLocals(program: ir.Program, local: []const bool) bool {
    var output = program.typeOf(program.output_type);

    while (output == .optional) output = program.typeOf(output.optional);

    switch (output) {
        .scalar, .enumeration, .error_set => {},
        else => return false,
    }

    return eligibleEntry(program, local);
}

pub fn eligibleEntry(program: ir.Program, callees: []const bool) bool {
    return program.stores.count() == 0 and !parallel(program.body.block()) and calls(program.expressions, program.contracts, callees);
}

pub fn calls(expressions: ir.ExpressionTable, contracts: ir.ContractTable, pure: []const bool) bool {
    return callsWithin(expressions, contracts, pure, null);
}

pub fn callsWithin(expressions: ir.ExpressionTable, contracts: ir.ContractTable, pure: []const bool, self_function: ?usize) bool {
    for (0..expressions.count()) |expression_index| {
        if (expressions.concurrent(expression_index)) return false;
        if (expressions.callee(expression_index)) |function| if (@backingInt(function) != self_function and (@backingInt(function) >= pure.len or !pure[@backingInt(function)])) return false;
    }

    for (contracts.expressions) |expressions_table| if (!callsWithin(expressions_table.*, .{}, pure, self_function)) return false;

    return true;
}

pub fn parallel(body: ir.Block) bool {
    for (0..body.len) |statement_index| {
        const statement = body.at(statement_index);

        switch (statement) {
            .parallel => return true,
            .branch => |value| if (parallel(value.yes) or parallel(value.no)) return true,
            .switch_stmt => |value| for (0..value.cases.len) |case_index| {
                const case = value.cases.at(case_index);

                if (parallel(case.body)) return true;
            },
            else => {},
        }
    }

    return false;
}

pub const Io = struct {
    const capabilities = Capabilities;
    const File = @This();

    pub fn uses(expressions: ir.ExpressionTable, contracts: ir.ContractTable, required: []const bool) bool {
        return usesWithin(expressions, contracts, required, null);
    }

    pub fn usesWithin(expressions: ir.ExpressionTable, contracts: ir.ContractTable, required: []const bool, self_function: ?usize) bool {
        for (0..expressions.count()) |expression_index| if (expressions.concurrent(expression_index)) return true;

        return capabilities.usesWithin(expressions, contracts, required, self_function);
    }
    pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
        return capabilities.functions(allocator, program, .io);
    }
    pub const Capabilities = struct {
        pub const Kind = enum { io, process };

        pub fn functions(allocator: std.mem.Allocator, program: ir.Program, kind: Kind) std.mem.Allocator.Error![]bool {
            const required = try allocator.alloc(bool, program.functions.count());

            for (0..program.functions.count()) |index| {
                const function = program.functions.at(index);

                required[index] = if (function.external) |external| switch (kind) {
                    .io => external.io_argument,
                    .process => external.process_argument,
                } else if (kind == .io) File.usesWithin(function.expressions, function.contracts, required[0..index], index) else Capabilities.usesWithin(function.expressions, function.contracts, required[0..index], index);
            }

            return required;
        }

        pub fn uses(expressions: ir.ExpressionTable, contracts: ir.ContractTable, required: []const bool) bool {
            return Capabilities.usesWithin(expressions, contracts, required, null);
        }

        pub fn usesWithin(expressions: ir.ExpressionTable, contracts: ir.ContractTable, required: []const bool, self_function: ?usize) bool {
            for (0..expressions.count()) |expression_index| {
                if (expressions.callee(expression_index)) |function| if (@backingInt(function) != self_function and (@backingInt(function) >= required.len or required[@backingInt(function)])) return true;
            }

            for (contracts.expressions) |expressions_table| if (Capabilities.usesWithin(expressions_table.*, .{}, required, self_function)) return true;

            return false;
        }
    };
};
