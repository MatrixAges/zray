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
        .pointer_width = @sizeOf(*const ir.ExpressionTable),
    };

    const root_rows: Roots = .{
        .programs = zx.facade.ref(@FieldType(Roots, "programs"), &programs),
        .layout = zx.facade.ref(@FieldType(Roots, "layout"), &layout_val),
    };

    const table = Functions{
        .expressions = if (comptime @typeInfo(std.meta.Elem(@FieldType(Functions, "expressions"))) == .pointer)
            zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions)
        else
            try zx.columns.pointers(@FieldType(Functions, "expressions"), scratch.allocator(), functions.expressions),
        .contracts = if (comptime @typeInfo(std.meta.Elem(@FieldType(Functions, "contracts"))) == .pointer)
            zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts)
        else
            try zx.columns.pointers(@FieldType(Functions, "contracts"), scratch.allocator(), functions.contracts),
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
        .contracts = try zx.columns.borrowAlloc(@FieldType(Input, "contracts"), temporary, &contracts),
        .names = names,
        .members = @as([]const u32, @ptrCast(members)),
        .native = null,
    };

    const output = generated.executeCanonical(temporary, input) catch |err| return failure(err);

    return allocator.dupe([]const u8, output);
}
