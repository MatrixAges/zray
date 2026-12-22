pub const native = @import("genz/zx/native_value.zig");

pub const summary = struct {
    pub const analyze = @import("genz/zx/function_analysis/generated.zig").summarize;
};
