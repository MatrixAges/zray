const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    return analyzeWithSuffix(allocator, program, .{}, reporter);
}

pub fn analyzeWithSuffix(allocator: std.mem.Allocator, program: ir.Program, suffix: ir.FunctionTable, reporter: *zx.Reporter) zx.Error!ir.Ownership {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "OwnershipNative", "ownership_native");
    const Input = generated.ValueInput;
    const PrefixField = @FieldType(Input, "prefix");
    const SuffixChild = @typeInfo(@FieldType(Input, "suffix")).optional.child;
    const FunctionColumns = zx.facade.DerefOne(PrefixField);
    const ExternalColumns = zx.facade.DerefOne(@FieldType(FunctionColumns, "external"));
    const borrow = zx.columns;
    var arena = zx.Arena.init(std.heap.page_allocator);

    defer arena.deinit();

    const base = ir.TypeTable.borrow(@FieldType(Input, "base"), program.types);
    var prefix_cols: FunctionColumns = undefined;
    var prefix_ext: ExternalColumns = undefined;

    ir.FunctionTable.bind(FunctionColumns, &prefix_cols, &prefix_ext, &program.functions);

    const prefix: PrefixField = if (@typeInfo(PrefixField) == .pointer) &prefix_cols else prefix_cols;
    var suffix_cols: FunctionColumns = undefined;
    var suffix_ext: ExternalColumns = undefined;

    const suffix_view: @FieldType(Input, "suffix") = if (suffix.count() == 0) null else blk: {
        ir.FunctionTable.bind(FunctionColumns, &suffix_cols, &suffix_ext, &suffix);

        break :blk if (@typeInfo(SuffixChild) == .pointer) &suffix_cols else suffix_cols;
    };

    const input: Input = .{
        .base = base,
        .symbols = borrow.pointer(@FieldType(Input, "symbols"), &program.symbols),
        .expressions = borrow.pointer(@FieldType(Input, "expressions"), &program.expressions),
        .control = borrow.pointer(@FieldType(Input, "control"), program.body.control),
        .body = if (program.body.root) |root| @backingInt(root) else null,
        .prefix = prefix,
        .suffix = suffix_view,
        .type_only = program.type_only,
    };

    const outcome = generated.executeCanonical(arena.allocator(), input) catch |err| {
        const issue = try @import("../frontend/parse.zig").Diagnostics.generatedFailure(allocator, "ownership check", err);

        return reporter.fail(issue.code, issue.span, issue.message);
    };

    if (outcome.diagnostic) |issue| return reporter.fail(
        std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse unreachable,
        .{ .start = @intCast(issue.start), .end = @intCast(issue.end) },
        try allocator.dupe(u8, issue.message),
    );

    return @fromBackingInt(@intCast(@backingInt(outcome.ownership)));
}

pub fn storesOwnValues(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    const validated = try @import("../ir/validate.zig").verifyGenerated(allocator, &program, .{}, null) orelse return false;

    return validated.stores_owned.?;
}
