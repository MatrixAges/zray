const std = @import("std");
const zx = @import("zx");
const Types = @import("../../types.zig");
const Analyzer = @import("../../analyzer.zig");
const diagnostics = @import("../../../frontend/parse.zig").Diagnostics;

pub const Result = struct { scope: []const zx.ir.Constant, exports: []const zx.ir.Constant };

pub fn apply(types: *Types, declarations: []const zx.ast.Constant, imports: []const zx.ir.Constant) zx.Error!Result {
    if (declarations.len == 0 and imports.len == 0) return .{ .scope = &.{}, .exports = &.{} };
    if (!@import("../input.zig").nativeValid(types.items.view(), imports)) return types.reporter.fail(.contract, .{ .start = 0, .end = 0 }, "invalid typed constant bindings");
    if (declarations.len == 0) return .{ .scope = imports, .exports = &.{} };

    var scope: std.ArrayList(zx.ir.Constant) = .empty;

    try scope.appendSlice(types.allocator, imports);

    for (declarations) |declaration| {
        for (scope.items) |previous| {
            if (std.mem.eql(u8, previous.name, declaration.name.text)) return types.reporter.fail(.name, declaration.name.span, "duplicate constant binding");
        }

        try scope.append(types.allocator, try evaluate(types, declaration, scope.items));
    }

    return .{ .scope = scope.items, .exports = scope.items[imports.len..] };
}

fn evaluate(types: *Types, declaration: zx.ast.Constant, scope: []const zx.ir.Constant) zx.Error!zx.ir.Constant {
    const expected = try types.resolve(declaration.annotation);

    var analyzer = Analyzer{
        .allocator = types.allocator,
        .reporter = types.reporter,
        .types = types.*,
        .constants = scope,
        .output_type = expected,
    };

    defer types.* = analyzer.types;
    _ = try analyzer.bind(.{ .text = "@constant", .span = declaration.span }, Types.scalarId(.void), 0);

    const root = try analyzer.expression(declaration.value, expected);

    const program = zx.ir.Program{
        .file_name = declaration.name.text,
        .types = analyzer.types.items.view(),
        .native_modules = analyzer.types.native_modules,
        .symbols = analyzer.symbols.view(),
        .expressions = analyzer.nodes.view(),
        .input_type = Types.scalarId(.void),
        .output_type = expected,
        .body = try zx.ir.ControlBody.fromValues(types.allocator, &.{.{ .result = root }}),
    };

    return fold(types, &program, root, declaration.name.text);
}

fn fold(types: *Types, program: *const zx.ir.Program, root: zx.ir.ExprId, name: []const u8) zx.Error!zx.ir.Constant {
    const allocator = types.allocator;
    const reporter = types.reporter;

    if (try @import("../../../ir/validate.zig").validate(allocator, program.*)) |issue| {
        defer issue.deinit();

        return reporter.fail(issue.code, issue.span, try allocator.dupe(u8, issue.message));
    }

    const generated = @import("generated_constant_fold");
    const Input = std.meta.Child(generated.Input);
    const expressions = zx.columns.columns(std.meta.Child(@FieldType(Input, "expressions")), program.expressions);
    var scratch = zx.Arena.init(allocator);

    defer scratch.deinit();

    const output = generated.executeIn(scratch.allocator(), &.{ .expressions = &expressions, .root = @backingInt(root) }) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => {
            const message = try std.fmt.allocPrint(allocator, "internal compiler error: constant evaluation failed with {s}", .{@errorName(err)});

            return reporter.fail(.contract, .{ .start = 0, .end = 0 }, message);
        },
    };

    if (output.diagnostic.message.len != 0) return diagnostics.report(allocator, reporter, output.diagnostic);

    const literal = output.value orelse return reporter.fail(.contract, .{ .start = 0, .end = 0 }, "internal compiler error: constant evaluation produced no value");
    const value = try @import("../input.zig").own(allocator, literal);

    return .{
        .name = try allocator.dupe(u8, name),
        .type_id = @fromBackingInt(literal.type_id),
        .value = value,
    };
}
