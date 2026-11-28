const std = @import("std");
const FunctionImport = @import("../../../modules/function_import.zig");
const Operation = @typeInfo(@FieldType(FunctionImport, "intrinsic")).optional.child;

const Columns = struct {
    namespaces: []const ?[]const u8,
    names: []const []const u8,
    ids: []const ?u32,
    input_types: []const ?u32,
    output_types: []const ?u32,
    intrinsics: []const ?Operation,
};

pub fn imports(allocator: std.mem.Allocator, values: []const FunctionImport) std.mem.Allocator.Error!Columns {
    const namespaces = try allocator.alloc(?[]const u8, values.len);
    const names = try allocator.alloc([]const u8, values.len);
    const ids = try allocator.alloc(?u32, values.len);
    const input_types = try allocator.alloc(?u32, values.len);
    const output_types = try allocator.alloc(?u32, values.len);
    const intrinsics = try allocator.alloc(?Operation, values.len);

    for (values, 0..) |value, index| {
        namespaces[index] = value.namespace;
        names[index] = value.name;
        ids[index] = if (value.id) |id| @backingInt(id) else null;
        input_types[index] = if (value.input_type) |id| @backingInt(id) else null;
        output_types[index] = if (value.output_type) |id| @backingInt(id) else null;
        intrinsics[index] = value.intrinsic;
    }

    return .{ .namespaces = namespaces, .names = names, .ids = ids, .input_types = input_types, .output_types = output_types, .intrinsics = intrinsics };
}
