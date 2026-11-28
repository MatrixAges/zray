const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
const evaluate = @import("evaluate.zig");
const borrow = evaluate.borrow;
const list = @import("../state_value/list.zig");
const Error = Lower.Error;

pub fn readReference(frame: *anyopaque, symbol: u32, result_type: u32, iteration: bool) Error!u32 {
    return @backingInt(try @import("../access/reference.zig").lowerMode(borrow(frame), @fromBackingInt(symbol), @fromBackingInt(result_type), iteration));
}

pub fn readTupleResult(frame: *anyopaque, operand: u32, index: u32) Error!?u32 {
    const value = try @import("../collections.zig").projection(borrow(frame), @fromBackingInt(operand), index);

    return if (value) |id| @backingInt(id) else null;
}

pub fn readList(frame: *anyopaque, operand: u32) Error!u32 {
    return @backingInt(try list.expression(borrow(frame), @fromBackingInt(operand)));
}
