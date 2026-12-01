const std = @import("std");
const failure = @import("../construction/publication.zig").failure;
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const conversion = @import("conversion.zig").Emission;
const emitter = @import("generated_state_element_emit");
const Call = std.meta.Child(emitter.Input);
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const File = @This();

pub fn typeExpr(self: *Lower, list: ir.TypeId) Lower.Error!node.ExpressionId {
    const entry = @import("generated_state_element_type");
    const Input = std.meta.Child(entry.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    var types: std.meta.Child(@FieldType(Source, "types")) = undefined;
    const source = borrowSource(Source, self, &types);

    const input: Input = .{
        .frame = @ptrCast(self),
        .source = &source,
        .list = @backingInt(list),
    };

    return @fromBackingInt(zx.columns.invoke(entry.executeValue, .failing, &input) catch |err| return failure(err));
}

pub fn publishCollectionElement(allocator: std.mem.Allocator, frame: *const Ast.AstWriter, list: u32, action: Ast.ElementAction, value: u32, symbol: ?u32) Lower.Error!*const Ast.ElementStatements {
    const self = @import("../expressions/evaluate.zig").borrow(frame.sink);

    const operation: @FieldType(Call, "operation") = switch (action) {
        .Read => .Read,
        .Write => .Write,
        .Capture => .Capture,
    };

    const capture: ?ir.SymbolId = if (symbol) |id| @fromBackingInt(id) else null;
    const result = try allocator.create(Ast.ElementStatements);

    result.* = try run(self, @fromBackingInt(list), operation, value, capture);

    return result;
}

fn run(self: *Lower, list: ir.TypeId, operation: @FieldType(Call, "operation"), value: u32, symbol: ?ir.SymbolId) Lower.Error!Ast.ElementStatements {
    const used = if (symbol) |id| self.used[@backingInt(id)] else false;
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    var types: conversion.Types = undefined;
    var tables: conversion.Tables = undefined;

    const call: Call = .{
        .source = &conversion.borrowSource(self, &writer, &types, &tables),
        .list = @backingInt(list),
        .operation = operation,
        .active = self.state_active,
        .used = used,
        .value = value,
        .name = if (used) self.names[@backingInt(symbol.?)] else &.{},
    };

    return zx.columns.view(Ast.ElementStatements, (emitter.executeIn(buffered.allocator(), &call) catch |err| return failure(err)).*);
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
    const generated = @import("genz_options").generated_analysis;
    const seed = @import("elements_seed.zig");
    const operations = if (generated) File else seed;
    pub const inlineStored = seed.inlineStored;
    pub const typeExpr = operations.typeExpr;
    pub const read = seed.read;
    pub const write = seed.write;
    pub const convert = seed.convert;

    pub fn expression(self: *Lower, list: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        var body: std.ArrayList(node.Statement) = .empty;
        const element = try Elements.read(self, &body, list, value);

        return @import("../aggregate.zig").finish(self, &body, element);
    }
};
