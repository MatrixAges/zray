const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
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
    return Generated.facts(allocator, program, suffix, reporter);
}

pub fn storesOwnValues(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    const validated = try @import("../ir/validate.zig").verifyGenerated(allocator, &program, .{}, null) orelse return false;

    return validated.stores_owned.?;
}

const Generated = struct {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "OwnershipNative", "ownership_native");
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

        if (outcome.diagnostic) |issue| return reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
            .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
            issue.message,
        );

        return .{ .output = @fromBackingInt(@intCast(@backingInt(outcome.ownership))), .stores_owned = outcome.stores_owned };
    }
};
