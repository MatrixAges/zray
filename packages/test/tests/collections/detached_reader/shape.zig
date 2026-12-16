const std = @import("std");
const ir = @import("compiler").ir;

pub fn check(source: []const u8, program: ir.Program) !void {
    if (std.mem.indexOf(u8, source, "pub fn execute(") == null) return error.MissingExecute;

    var iterations = try countIterations(program.expressions);

    for (0..program.functions.count()) |index| {
        const function = program.functions.at(index);

        if (function.external != null) continue;

        iterations += try countIterations(function.expressions);
    }

    if (iterations != 2) return error.InvalidCollectionIterations;

    var found = false;
    var buffer: [48]u8 = undefined;

    for (0..program.functions.count(), 0..) |function_row, index| {
        const function = program.functions.at(function_row);

        if (function.external != null or !std.mem.endsWith(u8, function.file_name, "read.zx")) continue;

        found = true;

        const ordinary = try std.fmt.bufPrint(&buffer, "function_{d}(", .{index});
        const ordinary_calls = std.mem.count(u8, source, ordinary);
        const value = try std.fmt.bufPrint(&buffer, "function_{d}_value(", .{index});
        const value_calls = std.mem.count(u8, source, value);

        if (ordinary_calls == 0 and value_calls == 0) continue;
        if (ordinary_calls < 2 and value_calls < 2) return error.MissingReaderCall;
    }

    if (!found) return error.MissingReader;
}

fn countIterations(expressions: ir.ExpressionTable) !usize {
    var count: usize = 0;

    for (0..expressions.count()) |index| {
        const expression = expressions.at(index);

        if (expression.value == .transform) return error.LegacyCollectionTransform;
        if (expression.value == .iteration) count += 1;
    }

    return count;
}
