const zx = @import("zx");

pub const Input = struct {
    aliases: []const zx.ir.Export,
    imports: []const @import("function_import.zig"),
    constant_imports: []const zx.ir.Constant = &.{},
    functions: zx.ir.FunctionTable,
    verified_functions: zx.ir.FunctionTable = .{},
    store_initializers: []const @import("compiled.zig").StoreInitializer = &.{},
    generator_modules: []const @import("project.zig").GeneratorModule = &.{},
    generator_imports: []const @import("project.zig").GeneratorImport = &.{},
};
