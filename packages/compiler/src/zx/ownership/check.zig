const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    return analyzeWithSuffix(allocator, program, .{}, reporter);
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn analyzeWithSuffix(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "OwnershipNative", "ownership_native");
    const Input = generated.ValueInput;
    const FunctionColumns = zx.facade.DerefOne(@FieldType(Input, "prefix"));
    const borrow = zx.columns;
    var arena = zx.Arena.init(allocator);

    defer arena.deinit();

    const base = ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Input, "base")), program.types);
    const prefix = try borrow.viewAlloc(FunctionColumns, arena.allocator(), program.functions, true);
    const suffix_view: ?FunctionColumns = if (suffix.count() == 0) null else try borrow.viewAlloc(FunctionColumns, arena.allocator(), suffix, true);

    const input: Input = .{
        .base = ptrOrVal(@FieldType(Input, "base"), &base),
        .symbols = borrow.pointer(@FieldType(Input, "symbols"), &program.symbols),
        .expressions = borrow.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .control = borrow.pointer(@FieldType(Input, "control"), program.body.control),
        .body = if (program.body.root) |root| @backingInt(root) else null,
        .prefix = ptrOrVal(@FieldType(Input, "prefix"), &prefix),
        .suffix = if (suffix_view) |*view| ptrOrVal(@typeInfo(@FieldType(Input, "suffix")).optional.child, view) else null,
        .type_only = program.type_only,
    };

    const outcome = generated.executeCanonical(arena.allocator(), input) catch |err| {
        const issue = try @import("../frontend/parse.zig").Diagnostics.generatedFailure(allocator, "ownership check", err);

        return reporter.fail(issue.code, issue.span, issue.message);
    };

    if (outcome.diagnostic) |issue| return reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
        .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
        issue.message,
    );

    return @fromBackingInt(@intCast(@backingInt(outcome.ownership)));
}

pub fn storesOwnValues(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    const validated = try @import("../ir/validate.zig").verifyGenerated(allocator, &program, .{}, null) orelse return false;

    return validated.stores_owned.?;
}
