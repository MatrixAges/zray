const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const options = @import("parser_options");
pub const Facts = struct { output: ir.Ownership, stores_owned: bool };

pub fn check(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!void {
    _ = try analyze(allocator, program, reporter);
}

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    return (try facts(allocator, program, reporter)).output;
}

pub fn analyzeWithSuffix(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    return (try factsWithSuffix(allocator, program, suffix, reporter)).output;
}

pub fn facts(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!Facts {
    return factsWithSuffix(allocator, program, .{}, reporter);
}

fn factsWithSuffix(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable, reporter: *zx.Reporter) zx.Error!Facts {
    if (comptime options.generated_parser) {
        return Generated.facts(allocator, program, suffix, reporter);
    } else {
        if (program.type_only) return .{ .output = .copy, .stores_owned = true };

        var merged = program;
        merged.functions = try @import("../modules/link/function_table.zig").join(allocator, program.functions, suffix);
        const result = try @import("ownership_seed").facts(allocator, merged, reporter);

        return .{ .output = result.output, .stores_owned = result.stores_owned };
    }
}

pub fn storesOwnValues(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    if (comptime @import("parser_options").generated_parser) {
        const validated = try @import("../ir/validate.zig").verifyGenerated(allocator, &program, .{}, null) orelse return false;

        return validated.stores_owned.?;
    }

    if (try @import("../ir/validate.zig").validate(allocator, program) != null) return false;
    if (!try independent(allocator, program)) return false;

    for (0..program.functions.count()) |function_row| {
        const function = program.functions.at(function_row);

        if (function.external != null or function.stores.count() == 0) continue;

        var child = program;
        child.type_only = false;
        child.input_type = function.input_type;
        child.output_type = function.output_type;
        child.output_ownership = function.output_ownership;
        child.symbols = function.symbols;
        child.expressions = function.expressions;
        child.body = function.body;
        child.contracts = function.contracts;
        child.stores = function.stores;
        child.store_mode = function.store_mode;

        if (!try independent(allocator, child)) return false;
    }

    return true;
}

fn independent(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    var reporter: zx.Reporter = .{};

    const result = facts(allocator, program, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return false;
    };

    return result.stores_owned;
}

const Generated = struct {
    const generated = @import("generated_ownership");
    const borrow = zx.columns;
    const Input = std.meta.Child(generated.Input);
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Table = std.meta.Child(@FieldType(Types, "base"));
    const Symbols = std.meta.Child(@FieldType(Input, "symbols"));
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const Control = std.meta.Child(@FieldType(Input, "control"));
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const FunctionColumns = std.meta.Child(@FieldType(Functions, "base"));

    fn execute(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable) !generated.Output {
        const base = ir.TypeTable.borrow(Table, program.types);
        const delta = ir.TypeTable.borrow(Table, .{});
        const types: Types = .{ .base = &base, .delta = &delta };
        const symbols = borrow.pointer(*const Symbols, &program.symbols);
        const expressions = borrow.pointer(*const Expressions, &program.expressions);
        const control = borrow.pointer(*const Control, program.body.control);
        const prefix_columns = functions(program.functions);
        const suffix_columns = if (suffix.count() != 0) functions(suffix) else null;
        const tables: Functions = .{ .base = &prefix_columns, .suffix = if (suffix_columns) |*columns| columns else null };

        const input: Input = .{
            .types = &types,
            .symbols = symbols,
            .expressions = expressions,
            .control = control,
            .body = if (program.body.root) |root| @backingInt(root) else null,
            .functions = &tables,
            .type_only = program.type_only,
        };

        return generated.executeIn(allocator, &input);
    }

    fn functions(table: ir.FunctionTable) FunctionColumns {
        return .{
            .ownership = borrow.slice(@FieldType(FunctionColumns, "ownership"), table.ownership),
            .stores = borrow.slice(@FieldType(FunctionColumns, "stores"), table.stores),
        };
    }
    fn facts(allocator: std.mem.Allocator, program: ir.Program, suffix: zx.ir.FunctionTable, reporter: *zx.Reporter) zx.Error!Facts {
        var arena = zx.Arena.init(allocator);

        defer arena.deinit();

        const outcome = execute(arena.allocator(), program, suffix) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => return reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(allocator, "internal compiler error: generated ownership check failed with {s}", .{@errorName(err)})),
        };

        if (outcome.message.len != 0) return reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), outcome.code) orelse unreachable,
            .{ .start = @intCast(outcome.start), .end = @intCast(outcome.end) },
            outcome.message,
        );

        return .{ .output = @fromBackingInt(@intCast(@backingInt(outcome.ownership))), .stores_owned = outcome.stores_owned };
    }
};
