const std = @import("std");
const ir = @import("zx").ir;
const Types = @import("types.zig");
const Origins = @import("../nominal_origins.zig");
const Nodes = @import("../artifact/nodes.zig");
pub const Error = Types.Error || @import("../artifact.zig").Error || error{ConflictingInterface};

pub const Input = struct {
    program: ir.Program,
    nominal_types: Origins.Table,
};

pub const Destination = struct {
    allocator: std.mem.Allocator,
    temporary: std.mem.Allocator,
    types: *Types,
    functions: *ir.FunctionStorage,
    native_modules: *ir.NativeModuleStorage,
};

pub const Form = enum { Program, AnalyzedBody };

pub const Extension = struct {
    types: usize,
    base: usize,
    total: usize,
    tail: *const ir.FunctionTable,
    type_suffix: ?ir.TypeTable = null,
};

pub fn append(input: Input, destination: Destination) Error!Nodes {
    return @import("source/workflow/host.zig").merge(.Program, &input.program, input.nominal_types, &destination, {});
}

pub fn appendAnalyzed(program: *const ir.Program, origins: Origins.Table, destination: *const Destination, extension: *const Extension) Error!Nodes {
    return @import("source/workflow/host.zig").merge(.AnalyzedBody, program, origins, destination, extension);
}
