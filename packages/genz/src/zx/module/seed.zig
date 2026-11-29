const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn standard(self: *Lower, output: *std.ArrayList(node.Declaration)) Lower.Error!void {
    try output.append(self.allocator, .{ .constant = .{ .name = "std", .value = try self.builtin(.import, &.{try self.builder.string("std")}) } });
}

pub fn exports(self: *Lower, output: *std.ArrayList(node.Declaration)) Lower.Error!void {
    for (self.program.exports) |item| try output.append(self.allocator, .{ .constant = .{ .name = item.name, .value = try self.typeExpr(item.type_id), .exported = true } });
    try output.append(self.allocator, .{ .constant = .{ .name = "requires_io", .value = try self.builder.expression(.{ .boolean = self.entry_flags.io }), .exported = true } });
    try output.append(self.allocator, .{ .constant = .{ .name = "requires_process", .value = try self.builder.expression(.{ .boolean = self.entry_flags.process }), .exported = true } });
}

pub fn contracts(self: *Lower, output: *std.ArrayList(node.Declaration)) Lower.Error!void {
    for ([_][]const u8{ "Input", "Output" }, [_]ir.TypeId{ self.program.input_type, self.program.output_type }) |name, type_id| {
        var exported = false;

        for (self.program.exports) |item| {
            if (std.mem.eql(u8, item.name, name)) exported = true;
        }

        if (!exported) try output.append(self.allocator, .{ .constant = .{ .name = name, .value = try self.typeExpr(type_id), .exported = true } });
    }
}

pub fn emitDeclarations(frame: *@import("execution/frame.zig"), type_only: bool, local: bool) Lower.Error!void {
    const emission = @import("execution/emission.zig");

    try emission.emitModuleStandard(frame);
    if (local) try emission.emitModuleImports(frame);
    try emission.emitModuleTypes(frame);
    try emission.emitModuleExports(frame);
    try constants(frame.lowering, &frame.output);
    if (type_only) return;
    try @import("../shape/seed.zig").lower(frame.lowering, &frame.output);
    try emission.emitModuleAliases(frame);
    try emission.emitModuleStore(frame);
    try emission.emitModuleEntry(frame);
    try emission.emitModuleValueEntry(frame);
    if (local) try @import("execution/frame.zig").RequestDelivery.drainSeed(frame);
    try emission.suffixSeed(frame);
}

fn constants(self: *Lower, output: *std.ArrayList(node.Declaration)) Lower.Error!void {
    const items = self.program.constant_exports;

    if (items.len == 0) return;

    const fields = try self.allocator.alloc(node.Field, items.len);

    for (items, fields) |item, *field| {
        const value = switch (item.value) {
            .integer => |number| try self.builder.integer(number),
            .negative_integer => |magnitude| try self.builder.expression(.{ .unary = .{
                .operator = .negate,
                .operand = try self.builder.integer(magnitude),
            } }),
            .float => |number| try self.builder.builtin(.floatCast, &.{
                try self.builder.expression(.{ .float = number }),
            }),
            .boolean => |boolean| try self.builder.expression(.{ .boolean = boolean }),
            .string => |string| try self.builder.string(string),
            .enumeration => |member| try self.builder.expression(.{
                .enum_literal = self.program.typeOf(item.type_id).enumeration.members[member],
            }),
        };

        field.* = .{
            .name = item.name,
            .value = try self.builder.builtin(.as, &.{ try self.typeExpr(item.type_id), value }),
        };
    }

    try output.append(self.allocator, .{ .constant = .{
        .name = @import("../render.zig").constant_namespace,
        .value = try self.builder.object(fields),
        .exported = true,
    } });
}
