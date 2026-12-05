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
    const Input = std.meta.Child(generated.Input);
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const tables = TypeInputs(Input).borrow(&program, origins);
    const FunctionsView = std.meta.Child(@FieldType(Input, "functions"));
    const FunctionsExtField = @FieldType(FunctionsView, "external");
    var functions: FunctionsView = undefined;
    var functions_ext: if (@typeInfo(FunctionsExtField) == .pointer) std.meta.Child(FunctionsExtField) else FunctionsExtField = undefined;

    ir.FunctionTable.bind(FunctionsView, &functions, &functions_ext, &program.functions);

    const capabilities = if (known) |value| zx.columns.view(std.meta.Child(@typeInfo(@FieldType(Input, "known")).optional.child), value) else null;

    const input = Input{
        .types = &tables.types,
        .functions = &functions,
        .modules = &tables.modules,
        .origins = &tables.origins,
        .files = program.functions.files,
        .known = if (capabilities) |*value| value else null,
    };

    const output = generated.executeIn(scratch.allocator(), &input) catch |err| return failure(err);

    try check(output.status);

    const owned = @import("generated_genz_exports").retain_names(allocator, &.{ .types = output.types, .functions = output.functions }) catch |err| return failure(err);

    return .{ .types = owned.types, .functions = owned.functions.? };
}

pub fn createTypes(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const owned = @import("generated_genz_exports").retain_names(allocator, &.{ .types = try typeNamesIn(scratch.allocator(), program, origins), .functions = null }) catch |err| return failure(err);

    return owned.types;
}

pub fn typeNamesIn(scratch: std.mem.Allocator, program: *const ir.Program, origins: anytype) Error![]const []const u8 {
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "StableTypeNames", "stable_type_names");
    const Input = std.meta.Child(entry.Input);
    const tables = TypeInputs(Input).borrow(program, origins);
    const input: Input = .{ .types = &tables.types, .modules = &tables.modules, .origins = &tables.origins };
    const result = entry.executeIn(scratch, &input) catch |err| return failure(err);

    try check(result.status);

    return result.types;
}

fn TypeInputs(comptime Input: type) type {
    return struct {
        types: std.meta.Child(@FieldType(Input, "types")),
        modules: std.meta.Child(@FieldType(Input, "modules")),
        origins: std.meta.Child(@FieldType(Input, "origins")),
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
