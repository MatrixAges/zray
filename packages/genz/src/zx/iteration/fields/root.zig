const ir = @import("zx").ir;
const node = @import("../../../node.zig");
const Self = @This();

states: []const bool,
symbols: []const bool,
borrowed: []const bool,
type_id: ir.TypeId,
layout: node.ExpressionId,
seed: node.ExpressionId,
capacity: ?struct { operation: ir.ExprId, source: u32 } = null,
pub fn expression(self: *const Self, id: ir.ExprId) bool {
    return self.states[@backingInt(id)];
}

pub fn symbol(self: *const Self, id: ir.SymbolId) bool {
    return self.symbols[@backingInt(id)];
}

pub const minimum = @import("projection_seed.zig").minimum;
pub const initial = @import("projection_seed.zig").initial;
pub const restore = @import("projection_seed.zig").restore;
pub const maskBorrowed = @import("projection_seed.zig").maskBorrowed;
pub const qualify = @import("projection_seed.zig").qualify;
pub const Preparation = @import("prepare_seed.zig");
