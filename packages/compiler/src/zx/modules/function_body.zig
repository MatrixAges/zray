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

pub fn calls(expressions: ir.ExpressionTable, id: ir.FunctionId) bool {
    return std.mem.indexOfScalar(u32, expressions.call_functions, @backingInt(id)) != null;
}

pub fn ownTail(program: ir.Program, tail: ir.FunctionTable, first: usize) ?ir.FunctionId {
    if (program.type_only or tail.count() == 0) return null;

    const row = tail.count() - 1;
    const id: ir.FunctionId = @fromBackingInt(@intCast(first + row));

    return if (calls(program.expressions, id) and std.meta.eql(value(program), tail.at(row))) id else null;
}

pub fn entry(allocator: std.mem.Allocator, program: *ir.Program, id: ir.FunctionId) std.mem.Allocator.Error!void {
    try writeForward(allocator, program, .{ .id = id, .parameter = program.symbols.at(0), .unit = false });

    program.contracts = .{};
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

pub fn completeSeed(allocator: std.mem.Allocator, program: *ir.Program, functions: ir.FunctionTable, declared: bool) std.mem.Allocator.Error!?ir.FunctionId {
    program.functions = functions;

    if (!declared or program.type_only) return null;

    const id: ir.FunctionId = @fromBackingInt(@intCast(functions.count()));

    if (!calls(program.expressions, id)) return null;

    program.functions = try @import("link/function_table.zig").join(allocator, functions, try single(allocator, program.*));

    return id;
}

pub fn single(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!ir.FunctionTable {
    var storage: ir.FunctionStorage = .{};

    try storage.append(allocator, value(program));

    return storage.finish(allocator);
}

pub fn publishEntry(allocator: std.mem.Allocator, program: *ir.Program, update: anytype) std.mem.Allocator.Error!void {
    if (update.selected) |body| applyBody(program, body);
    if (update.forwarded) |body| try applyForward(allocator, program, body);
}

pub fn applyBody(target: *anyopaque, body: anytype) void {
    const program: *ir.Program = @ptrCast(@alignCast(target));
    program.file_name = body.files;
    program.type_only = false;
    program.input_type = @fromBackingInt(body.input_types);
    program.output_type = @fromBackingInt(body.output_types);
    program.output_ownership = @fromBackingInt(@backingInt(body.ownership));
    program.store_mode = @fromBackingInt(@backingInt(body.store_modes));
    program.symbols = columns.borrow(ir.SymbolTable, body.symbols);
    program.expressions = columns.borrow(ir.ExpressionTable, body.expressions);
    program.contracts = columns.borrow(ir.ContractTable, body.contracts);
    program.stores = columns.borrow(ir.StoreTable, body.stores);

    program.body = .{
        .control = columns.pointer(*const ir.ControlTable, body.control),
        .root = if (body.roots) |id| @fromBackingInt(id) else null,
    };
}

pub fn applyForward(allocator: std.mem.Allocator, target: *anyopaque, wrapper: anytype) std.mem.Allocator.Error!void {
    const program: *ir.Program = @ptrCast(@alignCast(target));
    const control = try allocator.create(ir.ControlTable);
    control.* = columns.view(ir.ControlTable, wrapper.control);
    program.symbols = columns.view(ir.SymbolTable, wrapper.symbols);
    program.expressions = columns.view(ir.ExpressionTable, wrapper.expressions);
    program.contracts = columns.view(ir.ContractTable, wrapper.contracts);
    program.body = .{ .control = control, .root = @fromBackingInt(wrapper.root) };
}

pub const Call = struct {
    id: ir.FunctionId,
    parameter: ir.Symbol,
    unit: bool,
    store_types: []const u32 = &.{},
};

pub fn writeForward(allocator: std.mem.Allocator, program: *ir.Program, call: Call) std.mem.Allocator.Error!void {
    if (comptime !@import("parser_options").generated_parser) return @import("forward_entry/seed.zig").write(allocator, program, call);

    const generated = @import("generated_recursive_forward_entry");
    const Input = std.meta.Child(generated.Input);
    const Parameter = std.meta.Child(@FieldType(Input, "parameter"));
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
        .parameter = &parameter,
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .function_id = @backingInt(call.id),
        .unit = call.unit,
        .store_types = call.store_types,
    };

    const wrapper = zx.columns.invoke(generated.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const body = if (@typeInfo(@TypeOf(wrapper)) == .pointer) wrapper else &wrapper;

    try applyForward(allocator, @ptrCast(program), body);
}
