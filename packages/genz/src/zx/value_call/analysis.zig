const std = @import("std");
const ir = @import("zx").ir;

pub const Summary = struct { pure: []const bool, local: []const bool, values: []const bool, state: @import("../state_value/analysis.zig") };

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!Summary {
    return @import("../function_analysis/generated.zig").summarize(allocator, program);
}
