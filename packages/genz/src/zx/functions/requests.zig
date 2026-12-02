const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const creating = @import("generated_function_requests_create");
const pushing = @import("generated_function_requests_push");
const State = @typeInfo(@typeInfo(@TypeOf(creating.executeState)).@"fn".return_type.?).error_union.payload;
const Self = @This();
pub const Variant = enum { regular, value, thread };

state: State,
pub fn init(allocator: std.mem.Allocator, size: usize) std.mem.Allocator.Error!Self {
    return .{ .state = creating.executeState(allocator, size) catch |err| return failure(err) };
}

pub fn add(self: *Self, allocator: std.mem.Allocator, id: ir.FunctionId, variant: Variant) std.mem.Allocator.Error!void {
    self.state = pushing.executeState(allocator, .{
        .state = self.state,
        .id = @backingInt(id),
        .variant = switch (variant) {
            .regular => .Regular,
            .value => .Value,
            .thread => .Thread,
        },
    }) catch |err| return failure(err);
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
