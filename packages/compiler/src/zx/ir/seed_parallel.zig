const std = @import("std");
const ir = @import("zx").ir;

pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
    const pure = try allocator.alloc(bool, program.functions.count());

    for (0..program.functions.count()) |index| {
        const function = program.functions.at(index);
        pure[index] = function.external == null and function.stores.count() == 0 and calls(function.expressions, pure[0..index], index);
    }

    return pure;
}

pub fn programPure(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!bool {
    if (program.stores.count() != 0) return false;

    const pure = try functions(allocator, program);

    defer allocator.free(pure);

    return calls(program.expressions, pure, null);
}

fn calls(expressions: ir.ExpressionTable, pure: []const bool, self_function: ?usize) bool {
    for (0..expressions.count()) |expression_index| {
        const expression = expressions.at(expression_index);

        switch (expression.value) {
            .task, .await_task, .cancel_task, .parallel, .store_get => return false,
            .call => |invocation| {
                const index = @backingInt(invocation.function);

                if (invocation.stores.len != 0) return false;
                if (index != self_function and (index >= pure.len or !pure[index])) return false;
            },
            else => {},
        }
    }

    return true;
}
