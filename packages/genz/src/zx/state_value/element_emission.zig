const std = @import("std");
const failure = @import("../construction/publication.zig").failure;
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const conversion = @import("conversion.zig").Emission;
const querying = @import("generated_state_element_query");
const Query = std.meta.Child(querying.Input);
const Facts = std.meta.Child(@FieldType(Query, "source"));
const Operation = @FieldType(Query, "operation");
const emitter = @import("generated_state_element_emit");
const Call = std.meta.Child(emitter.Input);
const Decision = @typeInfo(@typeInfo(@TypeOf(querying.executeValue)).@"fn".return_type.?).error_union.payload;
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
pub const StoredTable = @FieldType(Decision, "table");

const File = @This();

pub fn typeExpr(self: *Lower, list: ir.TypeId) Lower.Error!node.ExpressionId {
    const decision = choice(self, list, .Type, false);

    return @import("../types.zig").resource(self, @fromBackingInt(decision.type_id), decision.table);
}

pub fn publishCollectionElement(allocator: std.mem.Allocator, frame: *const Ast.AstWriter, list: u32, action: Ast.ElementAction, value: u32, symbol: ?u32) Lower.Error!*const Ast.ElementStatements {
    const self = @import("../expressions/evaluate.zig").borrow(frame.sink);

    const operation: Operation = switch (action) {
        .Read => .Read,
        .Write => .Write,
        .Capture => .Capture,
    };

    const capture: ?ir.SymbolId = if (symbol) |id| @fromBackingInt(id) else null;
    const result = try allocator.create(Ast.ElementStatements);

    result.* = try run(self, @fromBackingInt(list), operation, value, capture);

    return result;
}

pub fn choice(self: *const Lower, list: ir.TypeId, operation: Operation, used: bool) Decision {
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);

    const facts: Facts = .{
        .types = &types,
        .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
        .root = @backingInt(list),
        .mode = .Value,
    };

    const input: Query = .{ .source = &facts, .operation = operation, .active = self.state_active, .used = used };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(querying.executeValue, fixed.allocator(), &input) catch @panic("invalid element query");
}

fn run(self: *Lower, list: ir.TypeId, operation: Operation, value: u32, symbol: ?ir.SymbolId) Lower.Error!Ast.ElementStatements {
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
        .operation = zx.columns.view(@FieldType(Call, "operation"), operation),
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
