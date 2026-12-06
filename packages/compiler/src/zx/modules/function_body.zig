const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;

pub fn value(program: ir.Program) ir.Function {
    return .{
        .stores = program.stores,
        .store_mode = program.store_mode,
        .output_ownership = program.output_ownership,
        .file_name = program.file_name,
        .input_type = program.input_type,
        .output_type = program.output_type,
        .symbols = program.symbols,
        .expressions = program.expressions,
        .body = program.body,
        .contracts = program.contracts,
    };
}

pub fn externalEntry(allocator: std.mem.Allocator, program: *ir.Program, id: ir.FunctionId) std.mem.Allocator.Error!void {
    const parameter: ir.Symbol = .{ .name = "$in", .type_id = program.input_type, .span = .{ .start = 0, .end = 0 } };

    try writeForward(allocator, program, .{
        .id = id,
        .parameter = parameter,
        .unit = false,
    });

    program.contracts = .{};
}

pub fn publishEntry(allocator: std.mem.Allocator, program: *ir.Program, update: anytype) std.mem.Allocator.Error!void {
    if (update.selected) |body| try applyBody(allocator, program, body);
    if (update.forwarded) |body| try applyForward(allocator, program, body);
}

pub fn applyBody(allocator: std.mem.Allocator, target: *anyopaque, body: anytype) std.mem.Allocator.Error!void {
    const program: *ir.Program = @ptrCast(@alignCast(target));
    program.file_name = body.files;
    program.type_only = false;
    program.input_type = @fromBackingInt(body.input_types);
    program.output_type = @fromBackingInt(body.output_types);
    program.output_ownership = @fromBackingInt(@backingInt(body.ownership));
    program.store_mode = @fromBackingInt(@backingInt(body.store_modes));
    program.symbols = columns.view(ir.SymbolTable, body.symbols);
    program.expressions = columns.view(ir.ExpressionTable, body.expressions);
    program.stores = columns.view(ir.StoreTable, body.stores);

    if (comptime @typeInfo(@TypeOf(body.control)) == .pointer) {
        program.contracts = columns.view(ir.ContractTable, body.contracts);

        program.body = .{
            .control = columns.pointer(*const ir.ControlTable, body.control),
            .root = if (body.roots) |id| @fromBackingInt(id) else null,
        };
    } else {
        const control = try allocator.create(ir.ControlTable);

        control.* = columns.view(ir.ControlTable, body.control);
        program.contracts = try columns.viewAlloc(ir.ContractTable, allocator, body.contracts, false);

        program.body = .{
            .control = control,
            .root = if (body.roots) |id| @fromBackingInt(id) else null,
        };
    }
}

pub fn applyForward(allocator: std.mem.Allocator, target: *anyopaque, wrapper: anytype) std.mem.Allocator.Error!void {
    const program: *ir.Program = @ptrCast(@alignCast(target));
    const control = try allocator.create(ir.ControlTable);
    control.* = columns.view(ir.ControlTable, wrapper.control);
    program.symbols = columns.view(ir.SymbolTable, wrapper.symbols);
    program.expressions = columns.view(ir.ExpressionTable, wrapper.expressions);
    program.contracts = try columns.viewAlloc(ir.ContractTable, allocator, wrapper.contracts, false);
    program.body = .{ .control = control, .root = @fromBackingInt(wrapper.root) };
}

pub const Call = struct {
    id: ir.FunctionId,
    parameter: ir.Symbol,
    unit: bool,
    store_types: []const u32 = &.{},
};

fn ptrOrVal(comptime T: type, item: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) item else item.*;
}

pub fn writeForward(allocator: std.mem.Allocator, program: *ir.Program, call: Call) std.mem.Allocator.Error!void {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "RecursiveForwardEntry", "recursive_forward_entry");
    const Input = generated.ValueInput;
    const Parameter = zx.facade.DerefOne(@FieldType(Input, "parameter"));
    const Ownership = @FieldType(Parameter, "ownership");
    const source = call.parameter;

    const parameter: Parameter = .{
        .name = source.name,
        .type_id = @backingInt(source.type_id),
        .ownership = switch (source.ownership) {
            .copy => Ownership.Copy,
            .borrowed => Ownership.Borrowed,
            .owned => Ownership.Owned,
        },
        .span_start = source.span.start,
        .span_end = source.span.end,
    };

    const input: Input = .{
        .parameter = ptrOrVal(@FieldType(Input, "parameter"), &parameter),
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .function_id = @backingInt(call.id),
        .unit = call.unit,
        .store_types = call.store_types,
    };

    const wrapper = zx.columns.invoke(generated.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    try applyForward(allocator, @ptrCast(program), &wrapper);
}
