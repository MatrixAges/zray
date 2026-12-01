const std = @import("std");
const ir = @import("zx").ir;
const Module = @import("../modules.zig");
const Output = @import("../../node/blocks.zig").DeclarationSequence.Output;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const rows = @import("../../node/import_payloads.zig").Dense;
const borrow = @import("zx").memory;

pub const Prototypes = struct {
    name: []const u8,
    regular: ?node.Function,
    value: ?node.Function,
};

fn append(lower: *Lower, output: *@import("../../node/blocks.zig").DeclarationSequence.Output, prototypes: Prototypes) Lower.Error!void {
    const entry = @import("generated_signature_module_build");
    const Input = std.meta.Child(entry.Input);
    const Prototype = std.meta.Child(@typeInfo(@FieldType(Input, "regular")).optional.child);
    const nodes = lower.builder.nodes;
    var regular: Prototype = undefined;
    var value: Prototype = undefined;
    var parameters: [2]std.meta.Child(@FieldType(Prototype, "parameters")) = undefined;
    var columns: [2]borrow.ReadFields(parameter_fields) = undefined;

    const input: Input = .{
        .name = prototypes.name,
        .regular = if (prototypes.regular) |function| prepare(function, &columns[0], &parameters[0], &regular) else null,
        .value = if (prototypes.value) |function| prepare(function, &columns[1], &parameters[1], &value) else null,
        .field_base = nodes.field_columns.count(),
        .expression_base = @intCast(nodes.expressions.tags.items.len),
        .declaration_base = @intCast(nodes.declaration_rows.tags.items.len),
        .statement_base = @intCast(nodes.statements.tags.items.len),
    };

    var scratch = std.heap.ArenaAllocator.init(lower.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

    if (!result.valid) return error.OutOfMemory;

    _ = @import("../../node/import_payloads.zig").Plain.appendFields(lower.allocator, &nodes.field_columns, result.fields, true) catch |err| return failure(err);

    try import(lower, &nodes.expressions, result.expressions);
    try import(lower, &nodes.statements, result.statements);
    try import(lower, &nodes.declaration_rows, result.functions);
    try import(lower, &nodes.declaration_rows, result.aliases);
    output.appendColumns(lower.allocator, result.roots, true) catch |err| return failure(err);
}

const parameter_fields = .{ .name = "name", .value = "value", .default_value = "default_value", .comptime_parameter = "comptime_parameter" };

fn prepare(function: node.Function, columns: *borrow.ReadFields(parameter_fields), parameters: anytype, result: anytype) @TypeOf(result) {
    columns.* = borrow.borrowReadFields(parameter_fields, function.parameters);
    parameters.* = columns.bind(@TypeOf(parameters.*));

    result.* = .{
        .parameters = parameters,
        .return_type = @backingInt(function.return_type),
        .abi_export = function.abi_export,
        .calling_convention = if (function.calling_convention) |id| @backingInt(id) else null,
    };

    return result;
}

fn import(lower: *Lower, target: anytype, source: anytype) Lower.Error!void {
    rows.appendBorrowingText(lower.allocator, target, source) catch |err| return failure(err);
}

fn failure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub fn lowerUnits(self: *Lower, output: *Output, names: []const []const u8, units: []const Module.FunctionUnit) Module.Error!void {
    const entry = @import("generated_lower_module_signatures");
    const Input = std.meta.Child(entry.Input);
    const columns = borrow.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);

    const input: Input = .{
        .units = &columns.bind(std.meta.Child(@FieldType(Input, "units"))),
        .names = names,
        .native_modules = self.program.functions.native_modules,
        .value_functions = self.value_functions,
    };

    const plan = (entry.executeIn(self.allocator, &input) catch |err| return failure(err)) orelse return error.InvalidFunction;

    for (plan) |row| {
        var selected = @import("../functions/scope.zig").inherit(self, .Signature);
        var prototypes: Prototypes = .{ .name = row.name, .regular = null, .value = null };

        if (row.native) {
            const declaration = ir.SignatureTable.read(&selected.program.functions, row.id);

            prototypes.regular = try @import("../external.zig").prototype(&selected, &declaration, row.id);
        } else {
            try selected.selectFunction(@fromBackingInt(row.id));
            if (row.regular) prototypes.regular = try selected.prototype("signature", false);
            if (row.value) prototypes.value = try selected.valuePrototype("signature");
        }

        try append(&selected, output, prototypes);
    }
}
