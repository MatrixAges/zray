const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const failure = @import("construction/publication.zig").failure;
const seed = @import("references/seed.zig");

comptime {
    std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);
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

    if (!@import("genz_options").generated_analysis) {
        const needed = try allocator.alloc(bool, functions.count());

        @memset(needed, false);

        for (roots) |program| seed.markRoot(needed, program.*);
        for (members) |id| needed[@backingInt(id)] = true;

        seed.close(needed, functions);

        return .{ .needed = needed, .count = std.mem.countScalar(bool, needed, true) };
    }

    const generated = @import("generated_reference_graph");
    const Input = std.meta.Child(generated.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const Roots = std.meta.Child(@FieldType(Input, "roots"));
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const programs = zx.columns.view(std.meta.Child(@FieldType(Roots, "programs")), zx.memory.borrowReferenceRows(roots));

    const root_rows: Roots = .{ .programs = &programs, .layout = &.{
        .calls = @offsetOf(ir.Program, "expressions") + @offsetOf(ir.ExpressionTable, "call_functions"),
        .contracts = @offsetOf(ir.Program, "contracts") + @offsetOf(ir.ContractTable, "expressions"),
        .contract_calls = @offsetOf(ir.ExpressionTable, "call_functions"),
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

    if (!@import("genz_options").generated_analysis) return seed.importsWithMembers(allocator, expressions, contracts, names, members);

    const generated = @import("generated_reference_imports");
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
