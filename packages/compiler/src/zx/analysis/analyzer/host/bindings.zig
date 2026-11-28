const std = @import("std");
const ir = @import("zx").ir;
const FunctionImport = @import("../../../modules/function_import.zig");
const StoreBinding = @import("../../analyze.zig").StoreBinding;
const model = @import("root.zig").Abi;

pub fn imports(allocator: std.mem.Allocator, values: []const FunctionImport) std.mem.Allocator.Error!model.FunctionImports {
    const namespaces = try allocator.alloc(?[]const u8, values.len);
    const names = try allocator.alloc([]const u8, values.len);
    const ids = try allocator.alloc(?u32, values.len);
    const input_types = try allocator.alloc(?u32, values.len);
    const output_types = try allocator.alloc(?u32, values.len);
    const Operation = std.meta.Child(std.meta.Child(@FieldType(model.FunctionImports, "intrinsics")));
    const intrinsics = try allocator.alloc(?Operation, values.len);

    for (values, 0..) |value, index| {
        namespaces[index] = value.namespace;
        names[index] = value.name;
        ids[index] = if (value.id) |id| @backingInt(id) else null;
        input_types[index] = if (value.input_type) |id| @backingInt(id) else null;
        output_types[index] = if (value.output_type) |id| @backingInt(id) else null;
        intrinsics[index] = if (value.intrinsic) |operation| @fromBackingInt(@intCast(@backingInt(operation))) else null;
    }

    return .{ .namespaces = namespaces, .names = names, .ids = ids, .input_types = input_types, .output_types = output_types, .intrinsics = intrinsics };
}

pub fn stores(allocator: std.mem.Allocator, values: []const StoreBinding) std.mem.Allocator.Error!model.StoreBindings {
    const handles = try allocator.alloc([]const u8, values.len);
    const paths = try allocator.alloc([]const u8, values.len);
    const type_names = try allocator.alloc(?[]const u8, values.len);
    const type_ids = try allocator.alloc(?u32, values.len);
    const readable = try allocator.alloc(bool, values.len);
    const writable = try allocator.alloc(bool, values.len);

    for (values, 0..) |value, index| {
        handles[index] = value.handle;
        paths[index] = value.path;
        type_names[index] = value.type_name;
        type_ids[index] = if (value.type_id) |id| @backingInt(id) else null;
        readable[index] = value.readable;
        writable[index] = value.writable;
    }

    return .{ .handles = handles, .paths = paths, .type_names = type_names, .type_ids = type_ids, .readable = readable, .writable = writable };
}
