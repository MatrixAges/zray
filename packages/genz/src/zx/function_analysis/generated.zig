const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = @import("generated_function_facts");
const Input = std.meta.Child(generated.Input);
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

    const output = generated.executeIn(temporary, &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const groups = try temporary.alloc([]const []const u8, output.groups.len);

    for (groups, output.groups) |*target, group| target.* = try allocator.dupe([]const u8, group);

    const errors = try allocator.alloc(?[]const []const u8, output.error_groups.len);

    for (errors, output.error_groups) |*target, group| target.* = if (group) |index| groups[index] else null;

    return .{
        .entry_flags = columns.view(Analysis.Entry.Flags, output.entry_flags),
        .value = .{
            .pure = try allocator.dupe(bool, output.pure),
            .local = try allocator.dupe(bool, output.local),
            .values = try allocator.dupe(bool, output.values),
            .state = .{
                .element_storage = try allocator.dupe(bool, output.element_storage),
                .selected = try allocator.dupe(bool, output.selected),
                .borrowed = try allocator.dupe(bool, output.borrowed),
                .queries = try allocator.dupe(std.meta.Elem(@TypeOf(output.state_queries)), output.state_queries),
                .keys = std.mem.bytesAsSlice([32]u8, try allocator.dupe(u8, output.keys)),
            },
        },
        .io = try allocator.dupe(bool, output.io),
        .process = try allocator.dupe(bool, output.process),
        .tasks = try allocator.dupe(bool, output.tasks),
        .grows = try allocator.dupe(bool, output.grows),
        .fresh_outputs = try allocator.dupe(bool, output.fresh_outputs),
        .constructed_outputs = try allocator.dupe(bool, output.constructed_outputs),
        .identity_free = try allocator.dupe(bool, output.identity_free),
        .errors = errors,
        .return_allocations = try allocator.dupe(bool, output.return_allocations),
        .layout_types = try allocator.dupe(std.meta.Elem(@TypeOf(output.layout_types)), output.layout_types),
        .uniqueness = undefined,
        .basis = basis,
    };
}
