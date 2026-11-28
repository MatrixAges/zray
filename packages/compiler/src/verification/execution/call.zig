const std = @import("std");
const zx = @import("zx");
const Conditions = @import("../conditions.zig");
const Expressions = @import("expression.zig").Evaluator;
const terms = @import("expression.zig");

pub fn describeCallee(evaluator: *const Expressions, target: u32, comptime Description: type) Description {
    const function = evaluator.program.functions.at(target);

    return .{
        .calls = function.expressions.call_functions,
        .target = target,
        .stores = function.stores.count(),
        .external = function.external != null,
        .depth = evaluator.call_depth,
    };
}

pub fn probeCallee(evaluator: *Expressions, target: u32, argument: terms.Value, result: anytype, allocator: std.mem.Allocator) zx.Error!void {
    const cached = try evaluator.graph.calls.lookup(evaluator.allocator, target, argument);

    switch (cached) {
        .hit => |value| result.value = try value.view(@TypeOf(result.value), allocator),
        .miss => |key| {
            const Key = @typeInfo(@TypeOf(result.key)).optional.child;
            const stored = try allocator.create(std.meta.Child(Key));
            stored.* = .{ .target = key.target, .start = key.start, .length = key.length, .digest = key.digest };
            result.key = stored;
        },
    }
}

pub fn executeCallee(evaluator: *Expressions, target: u32, argument: terms.Value) zx.Error!terms.Evaluation {
    const function = evaluator.program.functions.at(target);
    var program = evaluator.program;
    program.input_type = function.input_type;
    program.output_type = function.output_type;
    program.symbols = function.symbols;
    program.expressions = function.expressions;
    program.body = function.body;
    program.contracts = function.contracts;
    program.stores = .{};
    program.file_name = function.file_name;

    var conditions = Conditions{
        .allocator = evaluator.allocator,
        .scratch = evaluator.scratch,
        .program = program,
        .reporter = evaluator.reporter,
        .input = argument,
        .graph = evaluator.graph,
        .call_depth = evaluator.call_depth + 1,
    };

    return conditions.call();
}

pub fn publishCallee(evaluator: *Expressions, key: anytype, value: terms.Evaluation) zx.Error!void {
    try evaluator.graph.calls.publish(evaluator.allocator, .{
        .target = key.target,
        .start = @intCast(key.start),
        .length = @intCast(key.length),
        .digest = key.digest,
    }, value);
}
