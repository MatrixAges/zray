const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const FunctionImport = @import("../../../function_import.zig");

pub fn Stage(comptime Input: type) type {
    const Destination = std.meta.Child(@FieldType(Input, "destination"));
    const MemberTarget = std.meta.Child(@FieldType(Input, "members"));

    return struct {
        const Self = @This();
        functions: Destination,
        output: FunctionImport.Output(MemberTarget),
        pub fn init(self: *Self, functions: *ir.FunctionStorage) void {
            self.functions = .{ .current = functions.count() };

            self.output.init();
        }
        pub fn members(self: *const Self) []const FunctionImport {
            return self.output.rows();
        }
    };
}
