const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub fn lower(self: *Lower, function: *const ir.Signature, index: usize) Lower.Error!node.Declaration {
    const implementation = function.external.?;
    self.uses_allocator = false;

    var callee = try self.builder.identifier(self.native_names[@backingInt(implementation.module)]);
    const path = implementation.member;

    if (path.len == 2 and std.mem.eql(u8, path[0], zx.native_lookup.marker)) {
        const name = try self.builder.string(zx.native_lookup.marker);
        const ordinary = try self.builtin(.hasDecl, &.{ callee, name });
        const namespace = try self.field(callee, zx.native_lookup.marker);
        const direct = try self.field(namespace, path[1]);
        const resolver = try self.field(callee, zx.native_lookup.field);
        const member = try self.builder.string(path[1]);
        const resolved = try self.call(resolver, &.{member}, false);

        callee = try self.builder.expression(.{ .conditional = .{ .condition = ordinary, .yes = direct, .no = resolved } });
    } else {
        for (path) |part| callee = try self.field(callee, part);
    }

    const allocator = try self.builder.identifier("allocator");
    var arguments: std.ArrayList(node.ExpressionId) = .empty;

    if (implementation.allocator_argument) try arguments.append(self.allocator, allocator);
    if (implementation.io_argument) try arguments.append(self.allocator, try self.builder.identifier("io"));
    if (implementation.process_argument) try arguments.append(self.allocator, try self.builder.identifier("process"));

    const input_type = self.program.typeOf(function.input_type);
    const no_input = (implementation.expand_tuple and input_type.tuple.len == 0) or (input_type == .scalar and input_type.scalar == .void);

    if (implementation.expand_tuple) {
        for (0..input_type.tuple.len) |position| {
            const argument = try self.field(try self.builder.identifier("in"), try std.fmt.allocPrint(self.allocator, "{d}", .{position}));

            try arguments.append(self.allocator, argument);
        }
    } else if (!no_input) {
        const argument = try self.builder.identifier("in");

        try arguments.append(self.allocator, argument);
    }

    var body: std.ArrayList(node.Statement) = .empty;

    if (no_input) try body.append(self.allocator, .{ .discard = try self.builder.identifier("in") });

    const returned = try self.call(callee, arguments.items, implementation.fallible);

    try body.append(self.allocator, .{ .constant = .{ .name = "native_result", .value = returned } });

    const result = try self.builder.identifier("native_result");
    const output = @backingInt(function.output_type);

    const value = if (self.program.typeOf(function.output_type) == .native_reference and self.program.types.first[output] == 0)
        try castErasedResult(self, result)
    else
        result;

    if (!self.uses_allocator) try body.append(self.allocator, .{ .discard = allocator });
    try body.append(self.allocator, .{ .result = value });

    var declaration = try prototype(self, function, index);

    declaration.body = try self.builder.statements(body.items);

    return .{ .function = declaration };
}

fn castErasedResult(self: *Lower, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    const actual = try self.builtin(.TypeOf, &.{result});
    const info = try self.builtin(.typeInfo, &.{actual});
    const child = try self.field(try self.field(info, "pointer"), "child");
    const erased = try self.builder.identifier("anyopaque");
    const condition = try @import("intrinsics/seed.zig").binary(self, .equal, child, erased);
    const cast = try self.builtin(.ptrCast, &.{result});

    return self.builder.expression(.{ .conditional = .{ .condition = condition, .yes = cast, .no = result } });
}

pub fn prototype(self: *Lower, function: *const ir.Signature, index: usize) Lower.Error!node.Function {
    const implementation = function.external.?;
    const parameters = try self.allocator.alloc(node.Field, 2 + @as(usize, @intFromBool(implementation.io_argument)) + @as(usize, @intFromBool(implementation.process_argument)));

    parameters[0] = .{ .name = "allocator", .value = try @import("intrinsics/seed.zig").standardField(self, &.{ "mem", "Allocator" }) };
    parameters[1] = .{ .name = "in", .value = try self.typeExpr(function.input_type) };

    if (implementation.io_argument) parameters[2] = .{ .name = "io", .value = try @import("intrinsics/seed.zig").standardField(self, &.{"Io"}) };
    if (implementation.process_argument) parameters[parameters.len - 1] = .{ .name = "process", .value = try @import("intrinsics/seed.zig").standardField(self, &.{ "process", "Init", "Minimal" }) };

    return .{ .name = try std.fmt.allocPrint(self.allocator, "function_{d}", .{index}), .parameters = parameters, .body = .{}, .return_type = try self.builder.expression(.{ .error_union = .{ .payload = try self.typeExpr(function.output_type), .errors = if (implementation.fallible) implementation.errors else &.{} } }) };
}
