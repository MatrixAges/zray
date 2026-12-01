const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";

pub fn publishCollectionElement(allocator: std.mem.Allocator, writer: *const Ast.AstWriter, list: u32, value: u32) Lower.Error!*const Ast.ElementStatements {
    const self = @import("../expressions/evaluate.zig").borrow(writer.sink);
    const entry = @import("generated_state_element_emit");
    const conversion = @import("conversion.zig").Emission;
    const current_writer = publication.Writer.init(self);
    const current = current_writer.bind();
    var types: conversion.Types = undefined;
    var tables: conversion.Tables = undefined;
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = entry.executeIn(buffered.allocator(), &.{
        .source = &conversion.borrowSource(self, &current, &types, &tables),
        .list = list,
        .operation = .Read,
        .active = self.state_active,
        .used = false,
        .value = value,
        .name = &.{},
    }) catch |err| return publication.failure(err);

    const result = try allocator.create(Ast.ElementStatements);

    result.* = zx.columns.view(Ast.ElementStatements, output.*);

    return result;
}

pub fn borrowSource(comptime Source: type, self: *const Lower, types: *std.meta.Child(@FieldType(Source, "types"))) Source {
    types.* = ir.TypeTable.borrow(@TypeOf(types.*), self.program.types);

    return .{
        .types = types,
        .active = self.state_active,
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
    };
}

pub const Elements = struct {
    const seed = @import("elements_seed.zig");
    pub const inlineStored = seed.inlineStored;
    pub const typeExpr = seed.typeExpr;
    pub const read = seed.read;
    pub const write = seed.write;
    pub const convert = seed.convert;

    pub fn expression(self: *Lower, list: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        var body: std.ArrayList(node.Statement) = .empty;
        const element = try Elements.read(self, &body, list, value);

        return @import("../aggregate.zig").finish(self, &body, element);
    }
};
