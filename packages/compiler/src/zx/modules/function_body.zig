const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;

pub fn value(program: ir.Program) ir.Function {
    return .{
        .stores = program.stores,
        .store_mode = program.store_mode,
        .output_ownership = program.output_ownership,
        .mut_mask = program.mut_mask,
        .file_name = program.file_name,
        .input_type = program.input_type,
        .output_type = program.output_type,
        .symbols = program.symbols,
        .expressions = program.expressions,
        .body = program.body,
        .contracts = program.contracts,
    };
}

fn isExternalOwnedRefDispose(program: *const ir.Program, id: ir.FunctionId) bool {
    const fn_idx: usize = @backingInt(id);

    if (fn_idx >= program.functions.count()) return false;

    const ext = program.functions.readExternal(fn_idx) orelse return false;
    const types = program.types;
    const in_idx: usize = @backingInt(program.input_type);

    if (in_idx >= types.count()) return false;

    const child_idx: usize = switch (types.at(in_idx)) {
        .tuple => |t| if (t.len == 1) @intCast(t.values[0]) else return false,
        .native_reference => in_idx,
        else => return false,
    };

    if (child_idx >= types.count() or types.at(child_idx) != .native_reference) return false;
    if ((types.second[child_idx] & 1) == 0) return false;

    const name_idx: usize = types.first[child_idx];

    if (name_idx >= types.names.len) return false;

    return std.mem.eql(u8, ext.exportName(), types.names[name_idx]);
}

pub fn externalEntry(allocator: std.mem.Allocator, program: *ir.Program, id: ir.FunctionId) zx.HostError!void {
    const parameter: ir.Symbol = .{
        .name = "$in",
        .type_id = program.input_type,
        .span = .{ .start = 0, .end = 0 },
        .ownership = if (isExternalOwnedRefDispose(program, id)) .owned else .copy,
    };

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
    program.mut_mask = body.mut_masks;
    program.store_mode = @fromBackingInt(@backingInt(body.store_modes));
    program.symbols = columns.view(ir.SymbolTable, body.symbols);
    program.expressions = columns.view(ir.ExpressionTable, body.expressions);
    program.stores = columns.view(ir.StoreTable, body.stores);
    const control = try allocator.create(ir.ControlTable);
    control.* = columns.view(ir.ControlTable, body.control);
    program.contracts = columns.view(ir.ContractTable, body.contracts);

    program.body = .{
        .control = control,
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

pub fn writeForward(allocator: std.mem.Allocator, program: *ir.Program, call: Call) zx.HostError!void {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "RecursiveForwardEntry", "recursive_forward_entry");
    const Input = generated.ValueInput;
    const Parameter = @FieldType(Input, "parameter");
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
        .parameter = parameter,
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .function_id = @backingInt(call.id),
        .unit = call.unit,
        .store_types = call.store_types,
    };

    const wrapper = zx.columns.invoke(generated.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    try applyForward(allocator, @ptrCast(program), &wrapper);
}
