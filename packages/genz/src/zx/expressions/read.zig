const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
const evaluate = @import("evaluate.zig");
const borrow = evaluate.borrow;
const list = @import("../state_value/list.zig");
const Error = Lower.Error;

pub fn readReference(frame: *anyopaque, symbol: u32, result_type: u32, iteration: bool) Error!u32 {
    return @backingInt(try @import("../access/reference.zig").lowerMode(borrow(frame), @fromBackingInt(symbol), @fromBackingInt(result_type), iteration));
}

pub fn readList(frame: *anyopaque, operand: u32, value: ?u32) Error!u32 {
    const self = borrow(frame);
    const id: ir.ExprId = @fromBackingInt(operand);

    if (value) |root| {
        return @backingInt(try list.items(self, self.program.expression(id).type_id, @fromBackingInt(root)));
    }

    return @backingInt(try list.expression(self, id));
}
