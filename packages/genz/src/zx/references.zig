const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const ExpressionKind = std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds"));
const failure = @import("construction/publication.zig").failure;

comptime {
    std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);
    std.debug.assert(@sizeOf(ExpressionKind) == 1);
}

pub fn reachable(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]const bool {
    return discover(allocator, workspace, program.functions, &.{&program}, &.{});
}

pub fn discover(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: ir.FunctionTable, roots: []const *const ir.Program, members: []const ir.FunctionId) std.mem.Allocator.Error![]const bool {
    return (try plan(allocator, workspace, functions, roots, members)).needed;
}

pub const Reachability = struct { needed: []const bool, count: usize };

pub fn plan(allocator: std.mem.Allocator, workspace: std.mem.Allocator, functions: ir.FunctionTable, roots: []const *const ir.Program, members: []const ir.FunctionId) std.mem.Allocator.Error!Reachability {
    _ = workspace;

    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceGraph", "reference_graph");
    const Input = std.meta.Child(generated.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const Roots = std.meta.Child(@FieldType(Input, "roots"));
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const programs = zx.columns.view(std.meta.Child(@FieldType(Roots, "programs")), zx.memory.borrowReferenceRows(roots));

    const root_rows: Roots = .{ .programs = &programs, .layout = &.{
        .expressions = @offsetOf(ir.Program, "expressions"),
        .contracts = @offsetOf(ir.Program, "contracts") + @offsetOf(ir.ContractTable, "expressions"),
        .kinds = @offsetOf(ir.ExpressionTable, "kinds"),
        .lhs = @offsetOf(ir.ExpressionTable, "lhs"),
        .extra = @offsetOf(ir.ExpressionTable, "extra"),
        .call_kind = @backingInt(ExpressionKind.Call),
        .expression_width = @sizeOf(ir.ExpressionTable),
        .pointer_width = @sizeOf(*const ir.ExpressionTable),
    } };

    const table = Functions{
        .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions),
        .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts),
    };

    const input = Input{
        .functions = &table,
        .roots = &root_rows,
        .members = @as([]const u32, @ptrCast(members)),
    };

    const result = generated.executeIn(scratch.allocator(), &input) catch |err| return failure(err);

    return .{ .needed = try allocator.dupe(bool, result.needed), .count = @intCast(result.count) };
}

pub fn imports(allocator: std.mem.Allocator, workspace: std.mem.Allocator, expressions: ir.ExpressionTable, contracts: ir.ContractTable, names: []const []const u8, members: []const ir.FunctionId) std.mem.Allocator.Error![]const []const u8 {
    _ = workspace;

    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "ReferenceImports", "reference_imports");
    const Input = std.meta.Child(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();

    const input = Input{
        .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &expressions),
        .contracts = zx.columns.pointer(@FieldType(Input, "contracts"), &contracts),
        .names = names,
        .members = @as([]const u32, @ptrCast(members)),
        .native = null,
    };

    const output = generated.executeIn(temporary, &input) catch |err| return failure(err);

    return allocator.dupe([]const u8, output);
}
