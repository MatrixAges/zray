const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const ExpressionKind = std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds"));
const failure = @import("construction/publication.zig").failure;

comptime {
    std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);
    std.debug.assert(@sizeOf(ExpressionKind) == 1);
}

pub const Reachability = struct { needed: []const bool, count: usize };

pub fn plan(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: ir.FunctionTable, roots: []const *const ir.Program, members: []const ir.FunctionId) std.mem.Allocator.Error!Reachability {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceGraph", "reference_graph");
    const Input = zx.facade.DerefOne(generated.Input);
    const Functions = zx.facade.DerefField(Input, "functions");
    const Roots = zx.facade.DerefField(Input, "roots");
    const Layout = zx.facade.DerefField(Roots, "layout");
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const programs = zx.columns.view(zx.facade.DerefField(Roots, "programs"), zx.memory.borrowReferenceRows(roots));

    const layout_val: Layout = .{
        .expressions = @offsetOf(ir.Program, "expressions"),
        .contracts = @offsetOf(ir.Program, "contracts") + @offsetOf(ir.ContractTable, "expressions"),
        .kinds = @offsetOf(ir.ExpressionTable, "kinds"),
        .lhs = @offsetOf(ir.ExpressionTable, "lhs"),
        .extra = @offsetOf(ir.ExpressionTable, "extra"),
        .call_kind = @backingInt(ExpressionKind.Call),
        .expression_width = @sizeOf(ir.ExpressionTable),
    };

    const root_rows: Roots = .{
        .programs = zx.facade.ref(@FieldType(Roots, "programs"), &programs),
        .layout = zx.facade.ref(@FieldType(Roots, "layout"), &layout_val),
    };

    const table = Functions{
        .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions),
        .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts),
    };

    const input = Input{
        .functions = zx.facade.ref(@FieldType(Input, "functions"), &table),
        .roots = zx.facade.ref(@FieldType(Input, "roots"), &root_rows),
        .members = @as([]const u32, @ptrCast(members)),
    };

    const result = generated.executeCanonical(scratch.allocator(), input) catch |err| return failure(err);

    return .{ .needed = try allocator.dupe(bool, result.needed), .count = @intCast(result.count) };
}

pub fn imports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, expressions: ir.ExpressionTable, contracts: ir.ContractTable, names: []const []const u8, members: []const ir.FunctionId) std.mem.Allocator.Error![]const []const u8 {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceImports", "reference_imports");
    const Input = zx.facade.DerefOne(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();

    const input = Input{
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &expressions),
        .contracts = zx.columns.borrow(@FieldType(Input, "contracts"), &contracts),
        .names = names,
        .members = @as([]const u32, @ptrCast(members)),
        .native = null,
    };

    const output = generated.executeCanonical(temporary, input) catch |err| return failure(err);

    return allocator.dupe([]const u8, output);
}

pub fn thread(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, roots: []const *const ir.Program, names: []const []const u8, needed: []const bool, value_functions: []const bool) std.mem.Allocator.Error![]const bool {
    const thread_fn = @import("generated_genz_exports").reference_thread;
    const Param = @typeInfo(@TypeOf(thread_fn)).@"fn".param_types[1].?;
    const Input = zx.facade.DerefOne(Param);
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    var tables: std.ArrayList(ir.ExpressionTable) = .empty;

    for (roots) |root| {
        try tables.append(temporary, root.expressions);
        try tables.appendSlice(temporary, root.contracts.expressions);
    }

    for (program.functions.expressions, program.functions.contracts, needed) |exprs, contracts, is_needed| {
        if (!is_needed) continue;
        try tables.append(temporary, exprs);
        try tables.appendSlice(temporary, contracts.expressions);
    }

    const input: Input = .{
        .tables = zx.columns.slice(@FieldType(Input, "tables"), @as([]const ir.ExpressionTable, tables.items)),
        .input_types = program.functions.input_types,
        .output_types = program.functions.output_types,
        .value_functions = value_functions,
        .types_kinds = program.types.kinds,
        .names = names,
    };

    const result = thread_fn(temporary, zx.facade.ref(Param, &input)) catch |err| return failure(err);

    return allocator.dupe(bool, result);
}
