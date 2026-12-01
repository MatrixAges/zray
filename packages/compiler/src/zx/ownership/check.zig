const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const options = @import("parser_options");
pub const Facts = struct { output: ir.Ownership, stores_owned: bool };

pub fn check(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!void {
    _ = try analyze(allocator, program, reporter);
}

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    return analyzeWithSuffix(allocator, program, .{}, reporter);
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
    const generated = @import("generated_ownership_native");
    const Input = std.meta.Child(generated.Input);
    const FunctionColumns = std.meta.Child(@FieldType(Input, "prefix"));
    const borrow = zx.columns;
    fn facts(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable, reporter: *zx.Reporter) zx.Error!Facts {
        var arena = zx.Arena.init(allocator);

        defer arena.deinit();

        const input: Input = .{
            .base = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "base")), program.types),
            .symbols = borrow.pointer(@FieldType(Input, "symbols"), &program.symbols),
            .expressions = borrow.pointer(@FieldType(Input, "expressions"), &program.expressions),
            .control = borrow.pointer(@FieldType(Input, "control"), program.body.control),
            .body = if (program.body.root) |root| @backingInt(root) else null,
            .prefix = &borrow.view(FunctionColumns, program.functions),
            .suffix = if (suffix.count() == 0) null else &borrow.view(FunctionColumns, suffix),
            .type_only = program.type_only,
        };

        const outcome = generated.executeIn(arena.allocator(), &input) catch |err| {
            const issue = try @import("../frontend/parse.zig").Diagnostics.generatedFailure(allocator, "ownership check", err);

            return reporter.fail(issue.code, issue.span, issue.message);
        };

        if (outcome.message.len != 0) return reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), outcome.code) orelse unreachable,
            .{ .start = @intCast(outcome.start), .end = @intCast(outcome.end) },
            outcome.message,
        );

        return .{ .output = @fromBackingInt(@intCast(@backingInt(outcome.ownership))), .stores_owned = outcome.stores_owned };
    }
};
