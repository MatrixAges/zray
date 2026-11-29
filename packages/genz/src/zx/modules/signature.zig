const std = @import("std");
const ir = @import("zx").ir;
const Module = @import("../modules.zig");
const workflow = Module.Workflow;
const Output = @import("../../node/blocks.zig").DeclarationSequence.Output;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const rows = @import("../../node/import_payloads.zig").Dense;

pub const Prototypes = struct {
    name: []const u8,
    regular: ?node.Function,
    value: ?node.Function,
};

pub fn append(lower: *Lower, output: *@import("../../node/blocks.zig").DeclarationSequence.Output, prototypes: Prototypes, parameter_name: []const u8) Lower.Error!void {
    const entry = @import("generated_signature_module_build");
    const Input = std.meta.Child(entry.Input);
    const Prototype = std.meta.Child(@typeInfo(@FieldType(Input, "regular")).optional.child);
    const nodes = lower.builder.nodes;
    var regular: Prototype = undefined;
    var value: Prototype = undefined;

    const input: Input = .{
        .name = prototypes.name,
        .regular = if (prototypes.regular) |function| try prepare(lower, function, parameter_name, &regular) else null,
        .value = if (prototypes.value) |function| try prepare(lower, function, parameter_name, &value) else null,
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

    try import(lower, &nodes.expressions, result.expressions);
    try import(lower, &nodes.statements, result.statements);
    try import(lower, &nodes.declaration_rows, result.functions);
    try import(lower, &nodes.declaration_rows, result.aliases);
    output.appendColumns(lower.allocator, result.roots, true) catch |err| return failure(err);
}

fn prepare(lower: *Lower, function: node.Function, name: []const u8, result: anytype) Lower.Error!@TypeOf(result) {
    const fields = &lower.builder.nodes.field_columns;

    if (function.parameters.len > std.math.maxInt(u32) - fields.count()) return error.OutOfMemory;

    const first: u32 = @intCast(fields.count());

    try fields.reserve(lower.allocator, function.parameters.len);

    for (function.parameters) |field| {
        var parameter = field;
        parameter.name = name;

        fields.append(parameter);
    }

    result.* = .{
        .parameters_start = first,
        .parameters_count = @intCast(function.parameters.len),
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

const Units = union(enum) {
    mixed: []const Module.Unit,
    functions: []const Module.FunctionUnit,
};

const Frame = struct {
    lowering: *Lower,
    output: *Output,
    names: []const []const u8,
    units: Units,
    emitted: std.StringHashMapUnmanaged(void) = .empty,
    selected: Lower = undefined,
    id: ir.FunctionId = undefined,
    prototypes: Prototypes = undefined,
};

pub fn lowerUnits(self: *Lower, output: *Output, names: []const []const u8, units: anytype) Module.Error!void {
    const source: Units = if (std.meta.Elem(@TypeOf(units)) == Module.FunctionUnit)
        .{ .functions = units }

    else
        .{ .mixed = units };

    var frame: Frame = .{ .lowering = self, .output = output, .names = names, .units = source };
    const entry = @import("generated_lower_module_signatures");
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    for (0..units.len) |row| {
        const form = (try open(&frame, row)) orelse continue;
        const plan = try entry.executeValue(empty.allocator(), form);

        if (plan.native) {
            try emitNative(&frame);
        } else {
            try frame.selected.selectFunction(frame.id);
            if (plan.regular) frame.prototypes.regular = try frame.selected.prototype("signature", false);
            if (plan.value) frame.prototypes.value = try frame.selected.valuePrototype("signature");
        }

        try append(&frame.selected, frame.output, frame.prototypes, plan.parameter_name);
    }
}

fn open(frame: *Frame, row: usize) (Lower.Error || error{InvalidFunction})!?workflow.FunctionForm {
    const self = frame.lowering;

    const unit = switch (frame.units) {
        .mixed => |units| units[row],
        .functions => |units| units[row].unit(),
    };

    const id = switch (unit) {
        .function, .regular => |id| id,
        else => return null,
    };

    const function_row = @backingInt(id);

    if (function_row >= self.program.functions.count()) return error.InvalidFunction;

    const name = std.fs.path.stem(frame.names[function_row]);

    if ((try frame.emitted.getOrPut(self.allocator, name)).found_existing) return null;

    frame.selected = @import("../functions/scope.zig").inherit(self, .Signature);
    frame.id = id;
    frame.prototypes = .{ .name = name, .regular = null, .value = null };

    return workflow.functionForm(
        self.program.functions.native_modules[function_row] != null,
        self.value_functions[function_row],
        unit == .regular,
    );
}

fn emitNative(frame: *Frame) Lower.Error!void {
    const row = @backingInt(frame.id);
    const declaration = ir.SignatureTable.read(&frame.selected.program.functions, row);

    frame.prototypes.regular = try @import("../external.zig").prototype(&frame.selected, &declaration, row);
}
