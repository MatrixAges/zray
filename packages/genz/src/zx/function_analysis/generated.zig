const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = @import("generated_function_facts");
const Job = std.meta.Child(generated.Input);
const Input = std.meta.Child(@FieldType(Job, "source"));
const Program = std.meta.Child(@FieldType(Input, "program"));
const Functions = std.meta.Child(@FieldType(Program, "functions"));
const Boundaries = std.meta.Child(@FieldType(Input, "boundaries"));
const Analysis = @import("../function_analysis.zig");

/// Borrowed program views remain available until the analyzed result has been published.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Analysis.Uniqueness.Basis) std.mem.Allocator.Error!Analysis {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Program, "types")), program.types);
    const functions = columns.borrow(Functions, @as(*const ir.FunctionTable, &program.functions));

    const view = Program{
        .types = &types,
        .symbols = columns.pointer(@FieldType(Program, "symbols"), &program.symbols),
        .functions = &functions,
        .stores = columns.pointer(@FieldType(Program, "stores"), &program.stores),
        .expressions = columns.pointer(@FieldType(Program, "expressions"), &program.expressions),
        .contracts = columns.pointer(@FieldType(Program, "contracts"), &program.contracts),
        .control = columns.pointer(@FieldType(Program, "control"), program.body.control),
        .root = if (program.body.root) |root| @backingInt(root) else null,
        .output_type = @backingInt(program.output_type),
    };

    const error_functions = columns.borrow(std.meta.Child(@FieldType(Input, "error_functions")), @as(*const ir.FunctionTable, &program.functions));

    comptime std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);

    const boundaries: Boundaries = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .exported = @ptrCast(exported),
    };

    const input: Input = .{
        .program = &view,
        .error_functions = &error_functions,
        .boundaries = &boundaries,
    };

    const collected = try execute(temporary, &.{ .source = &input, .finalize = null });
    const retained = (try execute(allocator, &.{ .source = &input, .finalize = collected.collected })).retained.?;
    const join = @import("../../node/view.zig").join;
    const state = join(retained.state.*, .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });
    const value = .{ .pure = retained.pure, .local = retained.local, .values = retained.values, .state = state };

    return columns.view(Analysis, join(retained.*, .{
        .value = value,
        .basis = basis,
        .uniqueness = @as(Analysis.Uniqueness.Result, undefined),
    }));
}

fn execute(allocator: std.mem.Allocator, input: generated.Input) std.mem.Allocator.Error!generated.Output {
    return generated.executeIn(allocator, input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}
