const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const ExpressionKind = std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds"));
const failure = @import("render.zig").mapFacadeError;

comptime {
    std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);
    std.debug.assert(@sizeOf(ExpressionKind) == 1);
}

pub const Reachability = struct { needed: []const bool, count: usize };
const Error = @import("render.zig").Error;
const graph_op = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceGraph", "reference_graph");
const Req = zx.facade.DerefOne(graph_op.Input);

pub fn plan(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: ir.FunctionTable, roots: []const *const ir.Program, members: []const ir.FunctionId) Error!Reachability {
    const Input = zx.facade.DerefOptionalField(Req, "graph");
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

    var exported: std.ArrayList(ir.FunctionId) = .empty;

    for (roots) |root| {
        for (root.c_exports) |item| try exported.append(scratch.allocator(), item.function_id);
    }

    if (exported.items.len != 0) try exported.appendSlice(scratch.allocator(), members);

    const seeds = if (exported.items.len == 0) members else exported.items;

    const input = Input{
        .functions = zx.facade.ref(@FieldType(Input, "functions"), &table),
        .roots = zx.facade.ref(@FieldType(Input, "roots"), &root_rows),
        .members = @as([]const u32, @ptrCast(seeds)),
    };

    const result = (graph_op.executeCanonical(scratch.allocator(), .{ .graph = zx.facade.ref(@FieldType(Req, "graph"), &input), .thread = null }) catch |err| return failure(err)).state.?;

    return .{ .needed = try allocator.dupe(bool, result.needed), .count = @intCast(result.count) };
}

pub fn imports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, expressions: ir.ExpressionTable, contracts: ir.ContractTable, names: []const []const u8, members: []const ir.FunctionId) Error![]const []const u8 {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceImports", "reference_imports");
    const Input = zx.facade.DerefOne(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const input = Input{ .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &expressions), .contracts = zx.columns.borrow(@FieldType(Input, "contracts"), &contracts), .names = names, .members = @as([]const u32, @ptrCast(members)), .native = null };
    const output = generated.executeCanonical(scratch.allocator(), input) catch |err| return failure(err);

    return allocator.dupe([]const u8, output);
}

pub fn thread(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, roots: []const *const ir.Program, names: []const []const u8, needed: []const bool, value_functions: []const bool) Error![]const bool {
    const Input = zx.facade.DerefOptionalField(Req, "thread");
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

    const input: Input = .{ .tables = zx.columns.slice(@FieldType(Input, "tables"), @as([]const ir.ExpressionTable, tables.items)), .input_types = program.functions.input_types, .output_types = program.functions.output_types, .value_functions = value_functions, .types_kinds = program.types.kinds, .names = names, .fn_expressions = zx.columns.slice(@FieldType(Input, "fn_expressions"), program.functions.expressions), .fn_controls = zx.columns.slice(@FieldType(Input, "fn_controls"), program.functions.control), .needed = needed };
    const result = (graph_op.executeCanonical(temporary, .{ .graph = null, .thread = zx.facade.ref(@FieldType(Req, "thread"), &input) }) catch |err| return failure(err)).thread.?;

    return allocator.dupe(bool, result);
}
