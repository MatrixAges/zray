const std = @import("std");
const ir = @import("zx").ir;
const model = @import("../artifact.zig");
pub const Error = model.Error || error{ConflictingInterface};

allocator: std.mem.Allocator,
modules: []const model.Module,
plan: @import("../link.zig").Plan,
type_mappings: [][]const ir.TypeId,
functions: ir.FunctionStorage = .{},
native_modules: ir.NativeModuleStorage = .{},
module_functions: []?ir.FunctionId,
