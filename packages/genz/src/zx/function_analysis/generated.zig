const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = @import("generated_function_facts");
const Input = std.meta.Child(generated.Input);
const retain = @import("generated_function_facts_retain");
const failure = @import("../construction/publication.zig").failure;
const Program = std.meta.Child(@FieldType(Input, "program"));
const Boundaries = std.meta.Child(@FieldType(Input, "boundaries"));
const Analysis = @import("../function_analysis.zig");

pub const ProgramView = struct {
    types: std.meta.Child(@FieldType(Program, "types")) = undefined,
    functions: std.meta.Child(@FieldType(Program, "functions")) = undefined,
    pub fn bind(self: *ProgramView, program: *const ir.Program) Program {
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), program.types);
        self.functions = columns.borrow(@TypeOf(self.functions), &program.functions);

        return .{
            .types = &self.types,
            .functions = &self.functions,
            .symbols = columns.pointer(@FieldType(Program, "symbols"), &program.symbols),
            .stores = columns.pointer(@FieldType(Program, "stores"), &program.stores),
            .expressions = columns.pointer(@FieldType(Program, "expressions"), &program.expressions),
            .contracts = columns.pointer(@FieldType(Program, "contracts"), &program.contracts),
            .control = columns.pointer(@FieldType(Program, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .output_type = @backingInt(program.output_type),
        };
    }
};

/// Borrowed program views remain available until the analyzed result has been published.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Analysis {
    _ = workspace;

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    var program_view: ProgramView = .{};
    const view = program_view.bind(&program);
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

    const collected = generated.executeIn(temporary, &input) catch |err| return failure(err);
    const retained = retain.executeIn(allocator, collected) catch |err| return failure(err);
    const join = @import("../../node/view.zig").join;
    const state = join(retained.value.state.*, .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });
    const value = .{ .pure = retained.value.pure, .local = retained.value.local, .values = retained.value.values, .state = state };

    var output: Analysis = undefined;

    inline for (@typeInfo(Analysis).@"struct".field_names) |field| {
        if (comptime @hasField(@TypeOf(retained.*), field) and !std.mem.eql(u8, field, "value")) {
            @field(output, field) = columns.view(@FieldType(Analysis, field), @field(retained, field));
        }
    }

    output.value = columns.view(@FieldType(Analysis, "value"), value);

    return output;
}
