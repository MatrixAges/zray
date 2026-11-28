const std = @import("std");
const zx = @import("zx");
pub const Comparison = enum { Missing, Different, Equal };

pub const Request = struct {
    previous: []const zx.ir.Constant,
    current: []const zx.ir.Constant,
    mapping: []const zx.ir.TypeId,
    current_mapping: ?[]const zx.ir.TypeId = null,
    name: ?[]const u8 = null,
};

pub const Prepared = struct {
    request: Request,
    pub fn deinit(self: *Prepared) void {
        self.* = undefined;
    }
    pub fn compare(self: *Prepared, name: ?[]const u8) std.mem.Allocator.Error!Comparison {
        var request = self.request;

        request.name = name;

        return @import("bindings/seed.zig").compare(request);
    }
};

// The seed linker shares this request across the names it checks.
pub fn prepare(_: std.mem.Allocator, request: Request) std.mem.Allocator.Error!Prepared {
    return .{ .request = request };
}

pub fn compare(_: std.mem.Allocator, request: Request) std.mem.Allocator.Error!Comparison {
    return @import("bindings/seed.zig").compare(request);
}
