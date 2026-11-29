const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const aggregate = @import("aggregate.zig");
const generated = @import("genz_options").generated_analysis;
const Statements = std.ArrayList(node.Statement);

pub fn lower(self: *Lower, id: ir.ExprId, value: ir.Transform) Lower.Error!node.ExpressionId {
    if (generated) return @import("transform/execution.zig").lower(self, id, value);

    return lowerSeed(self, id, value);
}

fn lowerSeed(self: *Lower, id: ir.ExprId, value: ir.Transform) Lower.Error!node.ExpressionId {
    if (value.kind == .sort) return @import("sorting/root_seed.zig").lower(self, id, value);

    const state_symbols = try @import("state_value/locals_seed.zig").parameters(self, value);

    defer self.state_symbols.restore(state_symbols);

    if (value.kind == .every or value.kind == .some) return @import("predicates/seed.zig").lower(self, value);
    if (try @import("simd/seed/root.zig").lower(self, id, value)) |result| return result;

    var body: Statements = .empty;
    const source = try aggregate.bind(self, &body, try @import("state_value/list.zig").expression(self, value.target));
    const type_id = self.program.expression(id).type_id;
    const result_type = try self.typeExpr(type_id);
    const callback = try self.expr(value.body);

    if (value.kind == .reduce) return reduceSeed(self, &body, .{
        .operation = id,
        .transform = value,
        .source = source,
        .layout = result_type,
        .callback = callback,
    });

    const element = value.parameters[0];
    const capture = self.names[@backingInt(element)];
    var loop: std.ArrayList(node.Statement) = .empty;
    var result: node.ExpressionId = undefined;
    var index_capture: ?[]const u8 = null;

    try bindSeedContext(self, &body, value);

    if (value.kind == .map) {
        const allocation = try self.call(try self.field(try self.builder.identifier("allocator"), "alloc"), &.{ try @import("state_value/element_emission.zig").Elements.typeExpr(self, self.program.expression(id).type_id), try self.field(source, "len") }, true);
        result = try aggregate.bind(self, &body, allocation);
        index_capture = try self.fresh("index");

        try loop.append(self.allocator, .{ .assignment = .{
            .target = try self.builder.expression(.{ .index = .{ .target = result, .index = try self.builder.identifier(index_capture.?) } }),
            .value = try @import("state_value/element_emission.zig").Elements.write(self, &loop, self.program.expression(id).type_id, try aggregate.bind(self, &loop, callback)),
        } });
    } else {
        const name = try self.fresh("items");
        const buffer_type = try self.call(try self.field(try self.builder.identifier("std"), "ArrayList"), &.{try @import("state_value/element_emission.zig").Elements.typeExpr(self, self.program.expression(id).type_id)}, false);

        try body.append(self.allocator, .{ .variable = .{ .name = name, .type_expr = buffer_type, .value = try self.builder.expression(.{ .enum_literal = "empty" }) } });

        const append_value = try @import("state_value/element_emission.zig").Elements.write(self, &loop, self.program.expression(id).type_id, try self.builder.identifier(capture));
        const append = node.Statement{ .expression = try self.call(try self.field(try self.builder.identifier(name), "append"), &.{ try self.builder.identifier("allocator"), append_value }, true) };

        self.used[@backingInt(element)] = true;

        try loop.append(self.allocator, .{ .branch = .{ .condition = callback, .yes = try self.builder.statements(&.{append}), .no = .{} } });

        result = try self.call(try self.field(try self.builder.identifier(name), "toOwnedSlice"), &.{try self.builder.identifier("allocator")}, true);
    }

    const element_capture = try @import("state_value/elements_seed.zig").captureName(self, &loop, self.program.expression(value.target).type_id, element);

    try body.append(self.allocator, .{ .for_loop = .{ .iterable = source, .capture = element_capture, .body = try self.builder.statements(loop.items), .index_capture = index_capture } });

    return aggregate.finish(self, &body, try @import("state_value/list.zig").owned(self, self.program.expression(id).type_id, result, try self.builder.expression(.{ .boolean = false })));
}

pub fn bindSeedContext(self: *Lower, body: *Statements, value: ir.Transform) Lower.Error!void {
    if (value.initial) |initial| {
        const context = try self.expr(initial);
        const symbol = @backingInt(value.parameters[1]);

        const statement: node.Statement = if (self.used[symbol])
            .{ .constant = .{
                .name = self.names[symbol],
                .type_expr = try self.typeExpr(self.program.symbols.at(symbol).type_id),
                .value = context,
            } }

        else
            .{ .discard = context };

        try body.append(self.allocator, statement);
    }
}

const ReduceSeed = struct {
    operation: ir.ExprId,
    transform: ir.Transform,
    source: node.ExpressionId,
    layout: node.ExpressionId,
    callback: node.ExpressionId,
};

fn reduceSeed(self: *Lower, body: *Statements, args: ReduceSeed) Lower.Error!node.ExpressionId {
    const accumulator = self.names[@backingInt(args.transform.parameters[0])];
    const element = args.transform.parameters[1];
    const type_id = self.program.expression(args.operation).type_id;
    const source_type = self.program.expression(args.transform.target).type_id;
    const evaluated = try self.expr(args.transform.initial.?);
    const initial = if (self.state_active) try @import("state_value/ownership.zig").erase(self, body, type_id, evaluated) else evaluated;

    try body.append(self.allocator, .{ .variable = .{ .name = accumulator, .type_expr = args.layout, .value = initial } });

    const entered = try @import("iteration/renewal_seed.zig").store(self, args.operation, type_id, .{ .name = accumulator });

    if (entered.len != 0) try body.append(self.allocator, .{ .branch = .{
        .condition = try self.builder.expression(.{ .binary = .{ .operator = .not_equal, .left = try self.field(args.source, "len"), .right = try self.builder.integer(0) } }),
        .yes = entered,
        .no = .{},
    } });

    var loop: Statements = .empty;
    const callback = if (self.state_active) try @import("state_value/ownership.zig").erase(self, &loop, type_id, args.callback) else args.callback;

    try loop.append(self.allocator, .{ .assignment = .{ .target = try self.builder.identifier(accumulator), .value = callback } });

    const result = try self.builder.identifier(accumulator);
    const capture = try @import("state_value/elements_seed.zig").captureName(self, &loop, source_type, element);

    try body.append(self.allocator, .{ .for_loop = .{ .iterable = args.source, .capture = capture, .body = try self.builder.statements(loop.items) } });

    return @import("aggregate.zig").finish(self, body, result);
}
