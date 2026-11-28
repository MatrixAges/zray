const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const contracts = @import("seed_contracts.zig");
const expressions = @import("seed_expression_rules.zig");
const native_modules = @import("seed_native_modules.zig");

pub fn validate(allocator: std.mem.Allocator, program: ir.Program, verified: usize) std.mem.Allocator.Error!?zx.Diagnostic {
    if (program.version != zx.ir_version or !program.functions.validStructure() or !@import("seed_type_rules.zig").validate(program.types)) return invalid();
    if (!@import("../analysis/constants/input.zig").nativeValid(program.types, program.constant_exports)) return invalid();
    if (!try bodyStructure(allocator, program) or !contracts.tables(program.contracts)) return invalid();

    for (verified..program.functions.count()) |item_row| {
        const item = program.functions.at(item_row);

        if (!try bodyStructure(allocator, item) or !contracts.tables(item.contracts)) return invalid();
    }

    if (!native_modules.validate(program)) return invalid();
    if (!try function(allocator, program)) return invalid();

    for (verified..program.functions.count()) |function_index| {
        const item = program.functions.at(function_index);

        if (!item.symbols.validStructure()) return invalid();

        for (0..item.expressions.count()) |expression_index| {
            const expression = item.expressions.at(expression_index);

            if (expression.value == .call and @backingInt(expression.value.call.function) > function_index) return invalid();
        }

        if (item.external) |external| {
            if (item.stores.count() != 0 or item.store_mode != .transaction or item.contracts.count() != 0 or item.output_ownership != .borrowed) return invalid();
            if (@backingInt(external.module) >= program.native_modules.count() or external.member.len == 0 or item.symbols.count() != 0 or item.expressions.count() != 0 or item.body.root != null or @backingInt(item.input_type) >= program.types.count() or @backingInt(item.output_type) >= program.types.count()) return invalid();

            for (external.member) |part| {
                if (part.len == 0 or std.mem.indexOfScalar(u8, part, 0) != null or !std.unicode.utf8ValidateSlice(part)) return invalid();
            }

            if (!native_modules.validateExport(program, function_index)) return invalid();
            if (program.typeOf(item.input_type) == .task or program.typeOf(item.output_type) == .task) return invalid();
            if (try ir.containsNativeReference(allocator, program.types, item.output_type) and !(try ir.containsNativeReference(allocator, program.types, item.input_type))) return invalid();
            if (external.concurrent and (try ir.containsNativeReference(allocator, program.types, item.input_type) or try ir.containsNativeReference(allocator, program.types, item.output_type))) return invalid();
            if (external.expand_tuple and program.typeOf(item.input_type) != .tuple) return invalid();

            if (external.input) |shape| {
                if (!@import("seed_native_type.zig").validate(program, external.module, item.input_type, shape, 0)) return invalid();
            }

            continue;
        }

        var child = program;
        child.file_name = item.file_name;
        child.input_type = item.input_type;
        child.output_type = item.output_type;
        child.output_ownership = item.output_ownership;
        child.symbols = item.symbols;
        child.expressions = item.expressions;
        child.body = item.body;
        child.type_only = false;
        child.stores = item.stores;
        child.store_mode = item.store_mode;
        child.contracts = item.contracts;

        if (!try function(allocator, child)) return invalid();
    }

    for (program.exports, 0..) |item, index| {
        if (@backingInt(item.type_id) >= program.types.count() or item.name.len == 0) return invalid();
        if (program.typeOf(item.type_id) == .task) return invalid();

        for (program.exports[0..index]) |previous| {
            if (std.mem.eql(u8, item.name, previous.name)) return invalid();
        }
    }

    if (!try validateErrorContracts(allocator, program, verified)) return invalid();

    return null;
}

fn bodyStructure(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!bool {
    return value.stores.validStructure() and
        try value.body.validStructure(allocator) and

        value.expressions.validStructure() and
        value.symbols.validStructure();
}

fn function(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    if (!program.symbols.validStructure()) return false;
    if (!try @import("seed_stores.zig").validate(allocator, program)) return false;
    if (@backingInt(program.input_type) >= program.types.count() or @backingInt(program.output_type) >= program.types.count()) return false;
    if (program.type_only) return @backingInt(program.input_type) == 0 and @backingInt(program.output_type) == 0 and program.symbols.count() == 0 and program.expressions.count() == 0 and program.body.root == null and program.contracts.count() == 0;
    if (!contracts.validate(program)) return false;
    if (program.symbols.count() == 0 or program.symbols.at(0).type_id != program.input_type) return false;

    for (0..program.symbols.count()) |symbol_index| {
        const symbol = program.symbols.at(symbol_index);

        if (@backingInt(symbol.type_id) >= program.types.count() or symbol.name.len == 0) return false;
    }

    for (0..program.expressions.count()) |index| {
        if (!expressions.validate(program, program.expressions.at(index), index)) return false;
    }

    if (!try @import("seed_scopes.zig").validate(allocator, program)) return false;
    if (!try @import("seed_tasks.zig").validate(allocator, program)) return false;

    var reporter: zx.Reporter = .{};

    const ownership = @import("../ownership/check.zig").analyze(allocator, program, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return false;
    };

    if (program.output_ownership != .borrowed and program.output_ownership != ownership) return false;

    return true;
}

fn invalid() zx.Diagnostic {
    return .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid ZX IR version, structure, types or bindings" };
}

fn validateErrorContracts(allocator: std.mem.Allocator, program: ir.Program, verified: usize) std.mem.Allocator.Error!bool {
    if (!try expressionErrorContracts(allocator, program, program.expressions)) return false;

    for (verified..program.functions.count()) |function_row| {
        const item = program.functions.at(function_row);

        if (!try expressionErrorContracts(allocator, program, item.expressions)) return false;
    }

    return true;
}

fn expressionErrorContracts(allocator: std.mem.Allocator, program: ir.Program, values: ir.ExpressionTable) std.mem.Allocator.Error!bool {
    for (0..values.count()) |index| {
        const value = values.at(index);

        if (value.value != .capture and value.value != .task) continue;

        const members = try zx.error_effects.expression(allocator, program.types, program.functions, values, if (value.value == .task) value.value.task.body else value.value.capture) orelse return false;

        defer allocator.free(members);

        const errors = if (value.value == .task) program.typeOf(program.typeOf(value.type_id).task.errors).error_set else program.typeOf(program.typeOf(program.typeOf(value.type_id).tuple.at(0)).optional).error_set;

        if (members.len != errors.len) return false;

        for (members, errors) |actual, declared| {
            if (!std.mem.eql(u8, actual, declared)) return false;
        }
    }

    return true;
}
