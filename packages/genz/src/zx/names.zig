const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const failure = @import("construction/publication.zig").failure;
const Names = @import("modules.zig").Names;
const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "StableNames", "stable_names");
const Input = zx.facade.DerefOne(generated.Input);
pub const Error = @import("lower.zig").Error || error{ MissingNominalOrigin, InvalidNominalOrigin };
pub const Capabilities = struct { io: []const bool, process: []const bool };

pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, origins: anytype) Error!Names {
    return createWith(allocator, workspace, program, origins, null);
}

pub fn createWith(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, origins: anytype, known: ?Capabilities) Error!Names {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const out = try runNames(scratch.allocator(), &program, origins, known, true);
    const owned = try retainNames(allocator, out.types, out.functions);

    return .{ .types = owned.types, .functions = owned.functions.? };
}

pub fn createTypes(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    return (try retainNames(allocator, try typeNamesIn(scratch.allocator(), program, origins), null)).types;
}

pub fn typeNamesIn(scratch: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    return (try runNames(scratch, program, origins, null, false)).types;
}

fn retainNames(allocator: std.mem.Allocator, types: []const []const u8, functions: ?[]const []const u8) Error!struct { types: []const []const u8, functions: ?[]const []const u8 } {
    const retain_fn = @import("generated_genz_exports").retain_names;
    const RetainParam = @typeInfo(@TypeOf(retain_fn)).@"fn".param_types[1].?;
    const req: zx.facade.DerefOne(RetainParam) = .{ .types = types, .functions = functions };
    const owned = retain_fn(allocator, zx.facade.ref(RetainParam, &req)) catch |err| return failure(err);

    return .{ .types = owned.types, .functions = owned.functions };
}

fn runNames(scratch: std.mem.Allocator, program: *const ir.Program, origins: anytype, known: ?Capabilities, with_functions: bool) Error!zx.facade.DerefOne(generated.Output) {
    const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
    const modules = zx.columns.view(zx.facade.DerefField(Input, "modules"), &program.native_modules);
    const origin_view = zx.columns.view(zx.facade.DerefField(Input, "origins"), origins);
    const FunctionsView = zx.facade.DerefOptionalField(Input, "functions");
    var functions: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(@FieldType(FunctionsView, "external")) = undefined;

    if (with_functions) ir.FunctionTable.bind(FunctionsView, &functions, &functions_ext, &program.functions);

    const capabilities = if (known) |value| zx.columns.view(zx.facade.DerefOptionalField(Input, "known"), value) else null;

    const input: Input = .{
        .types = zx.facade.ref(@FieldType(Input, "types"), &types),
        .modules = zx.facade.ref(@FieldType(Input, "modules"), &modules),
        .origins = zx.facade.ref(@FieldType(Input, "origins"), &origin_view),
        .functions = if (with_functions) zx.facade.ref(@FieldType(Input, "functions"), &functions) else null,
        .files = if (with_functions) program.functions.files else null,
        .known = if (capabilities) |*value| zx.facade.ref(@FieldType(Input, "known"), value) else null,
    };

    const output = generated.executeCanonical(scratch, input) catch |err| return failure(err);

    switch (output.status) {
        .InvalidOrigin => return error.InvalidNominalOrigin,
        .MissingOrigin => return error.MissingNominalOrigin,
        .Valid => return output,
    }
}
