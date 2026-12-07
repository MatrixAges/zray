const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Error = @import("../artifact.zig").Error;
const Self = @This();

pub const TypeMap = union(enum) {
    mapped: []const ir.TypeId,
    identity: u32,
};

const mapping_rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ArtifactNodeMapping", "artifact_node_mapping");
const MappingInput = mapping_rule.ValueInput;

pub fn typeMapping(comptime Target: type, value: TypeMap) Target {
    const input: MappingInput = .{
        .dense = if (value == .mapped) @as([]const u32, @ptrCast(value.mapped)) else null,
        .sparse = null,
        .first = 0,
        .prefix = 0,
        .count = if (value == .identity) value.identity else 0,
    };

    return bindMapping(Target, &input);
}

pub fn idMapping(comptime Target: type, value: anytype) Target {
    const range: @FieldType(@TypeOf(value), "range") = if (value == .range) value.range else .{ .first = 0, .prefix = 0, .count = 0 };

    const input: MappingInput = .{
        .dense = null,
        .sparse = if (value == .indexed) @as([]const ?u32, @ptrCast(value.indexed)) else null,
        .first = range.first,
        .prefix = range.prefix,
        .count = range.count,
    };

    return bindMapping(Target, &input);
}

fn bindMapping(comptime Target: type, input: *const MappingInput) Target {
    const Output = mapping_rule.ValueOutput;
    var buffer: [1024]u8 align(@alignOf(Output)) = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const selected = zx.columns.invoke(mapping_rule.executeCanonical, scratch.allocator(), input) catch unreachable;

    return zx.columns.view(Target, selected);
}

allocator: std.mem.Allocator,
types: TypeMap,
functions: IdMap(ir.FunctionId),
native_modules: IdMap(ir.NativeModuleId),
pub fn appendFunctions(self: *Self, storage: *ir.FunctionStorage, table: ir.FunctionTable, temporary: std.mem.Allocator) Error!void {
    const count = table.count();

    if (count == 0) return;
    try @import("../link/source/workflow/host.zig").append(self, storage, table, null, null, temporary);
}

pub fn appendProgram(self: *Self, storage: *ir.FunctionStorage, program: *const ir.Program, temporary: std.mem.Allocator) Error!void {
    return @import("../link/source/workflow/host.zig").append(self, storage, program, null, null, temporary);
}

fn IdMap(comptime Id: type) type {
    return union(enum) {
        indexed: []const ?Id,
        range: struct { first: u32, count: u32, prefix: u32 = 0 },
    };
}
