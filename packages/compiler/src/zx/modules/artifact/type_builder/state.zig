const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");

pub const EpochMap = struct {
    epoch: []u32 = &.{},
    map: []u32 = &.{},
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!EpochMap {
        const epoch = try allocator.alloc(u32, count);

        @memset(epoch, 0);

        return .{ .epoch = epoch, .map = try allocator.alloc(u32, count) };
    }
};

pub const Isolated = struct { analysis: Analysis.Result, record: Record };

pub fn validBounds(analysis: *const Analysis.Result, record: Record) bool {
    const prog = &analysis.value.ir;
    const scalars = std.enums.values(ir.Scalar).len;

    if (prog.types.count() < scalars or record.type_range.start < scalars) return false;
    if (record.type_range.start > record.type_range.end or record.type_range.end > prog.types.count()) return false;

    return analysis.nominal_types.hasValidShape();
}
