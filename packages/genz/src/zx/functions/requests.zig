const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const facade = @import("generated_requests_facade");
const Request = @typeInfo(@TypeOf(facade.executeState)).@"fn".param_types[1].?;
const State = @FieldType(Request, "state");
const Self = @This();
pub const Variant = enum { regular, value, thread };

state: State,
pub fn init(allocator: std.mem.Allocator, size: usize) std.mem.Allocator.Error!Self {
    const result = facade.executeState(allocator, std.mem.zeroInit(Request, .{
        .op = .FunctionRequestsCreate,
        .function_requests_create = size,
    })) catch |err| return failure(err);

    return .{ .state = result.state };
}

pub fn add(self: *Self, allocator: std.mem.Allocator, id: ir.FunctionId, variant: Variant) std.mem.Allocator.Error!void {
    const result = facade.executeState(allocator, std.mem.zeroInit(Request, .{
        .op = .FunctionRequestsPush,
        .state = self.state,
        .function_requests_push = @as(@typeInfo(@FieldType(Request, "function_requests_push")).optional.child, &.{
            .id = @backingInt(id),
            .variant = switch (variant) {
                .regular => .Regular,
                .value => .Value,
                .thread => .Thread,
            },
        }),
    })) catch |err| return failure(err);

    self.state = result.state;
}

pub fn threadEligible(self: *const @import("../lower.zig"), id: ir.FunctionId) bool {
    const index = @backingInt(id);

    if (index >= self.value_functions.len or !self.value_functions[index]) return false;

    const signature = self.program.functions.at(index);

    return signature.input_type == signature.output_type and self.program.typeOf(signature.output_type) == .object;
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;

    std.debug.panic("function request state failed: {s}", .{@errorName(err)});
}
