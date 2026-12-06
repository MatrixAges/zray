const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const failure = @import("construction/publication.zig").failure;
const Names = @import("modules.zig").Names;
pub const Error = std.mem.Allocator.Error || error{ MissingNominalOrigin, InvalidNominalOrigin };
pub const Capabilities = struct { io: []const bool, process: []const bool };

pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, origins: anytype) Error!Names {
    return createWith(allocator, workspace, program, origins, null);
}

pub fn createWith(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, origins: anytype, known: ?Capabilities) Error!Names {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "StableNames", "stable_names");
    const Input = zx.facade.DerefOne(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const tables = TypeInputs(Input).borrow(&program, origins);
    const FunctionsView = zx.facade.DerefField(Input, "functions");
    const FunctionsExtField = @FieldType(FunctionsView, "external");
    var functions: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    try ir.FunctionTable.bindAlloc(FunctionsView, scratch.allocator(), &functions, &functions_ext, &program.functions);

    const capabilities = if (known) |value| zx.columns.view(zx.facade.DerefOptionalField(Input, "known"), value) else null;

    const input = Input{
        .types = zx.facade.ref(@FieldType(Input, "types"), &tables.types),
        .functions = zx.facade.ref(@FieldType(Input, "functions"), &functions),
        .modules = zx.facade.ref(@FieldType(Input, "modules"), &tables.modules),
        .origins = zx.facade.ref(@FieldType(Input, "origins"), &tables.origins),
        .files = program.functions.files,
        .known = if (capabilities) |*value| zx.facade.ref(@FieldType(Input, "known"), value) else null,
    };

    const output = generated.executeCanonical(scratch.allocator(), input) catch |err| return failure(err);

    try check(output.status);

    const retain_fn = @import("generated_genz_exports").retain_names;
    const RetainParam = @typeInfo(@TypeOf(retain_fn)).@"fn".param_types[1].?;
    const retain_req: zx.facade.DerefOne(RetainParam) = .{ .types = output.types, .functions = output.functions };
    const owned = retain_fn(allocator, zx.facade.ref(RetainParam, &retain_req)) catch |err| return failure(err);

    return .{ .types = owned.types, .functions = owned.functions.? };
}

pub fn createTypes(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const retain_fn = @import("generated_genz_exports").retain_names;
    const RetainParam = @typeInfo(@TypeOf(retain_fn)).@"fn".param_types[1].?;
    const retain_req: zx.facade.DerefOne(RetainParam) = .{ .types = try typeNamesIn(scratch.allocator(), program, origins), .functions = null };
    const owned = retain_fn(allocator, zx.facade.ref(RetainParam, &retain_req)) catch |err| return failure(err);

    return owned.types;
}

pub fn typeNamesIn(scratch: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "StableTypeNames", "stable_type_names");
    const Input = zx.facade.DerefOne(entry.Input);
    const tables = TypeInputs(Input).borrow(program, origins);

    const input: Input = .{
        .types = zx.facade.ref(@FieldType(Input, "types"), &tables.types),
        .modules = zx.facade.ref(@FieldType(Input, "modules"), &tables.modules),
        .origins = zx.facade.ref(@FieldType(Input, "origins"), &tables.origins),
    };

    const result = entry.executeCanonical(scratch, input) catch |err| return failure(err);

    try check(result.status);

    return result.types;
}

fn TypeInputs(comptime Input: type) type {
    return struct {
        types: zx.facade.DerefField(Input, "types"),
        modules: zx.facade.DerefField(Input, "modules"),
        origins: zx.facade.DerefField(Input, "origins"),
        fn borrow(program: *const ir.Program, origins: anytype) @This() {
            return .{
                .types = ir.TypeTable.borrow(@FieldType(@This(), "types"), program.types),
                .modules = zx.columns.view(@FieldType(@This(), "modules"), &program.native_modules),
                .origins = zx.columns.view(@FieldType(@This(), "origins"), origins),
            };
        }
    };
}

fn check(status: anytype) Error!void {
    return switch (status) {
        .InvalidOrigin => error.InvalidNominalOrigin,
        .MissingOrigin => error.MissingNominalOrigin,
        .Valid => {},
    };
}
